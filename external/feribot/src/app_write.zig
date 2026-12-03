// SPDX-License-Identifier: MIT
// Fixed FM-1 application experiment. No persistent recovery or mutation retries.
const std = @import("std");
const p = @import("package.zig");
const plan = @import("install_plan.zig");
const fr = @import("flash_read.zig");
const sw = @import("sector_write.zig");
const hw = @import("header_write.zig");
const w = @import("wire.zig");
pub const build_id = hw.build_id;
pub const end = 0x93000;
pub const limit = 11000; // 8192 reads + 143*17 mutations + persistent read + QUERY/EXIT headroom.
pub fn request(nonce: [16]u8, id: u32, offset: u32, data: ?*const [256]u8) !w.Frame {
    return sw.requestWithin(nonce, id, offset, data, 0x4000, end);
}
pub fn validateRequest(bytes: []const u8, nonce: [16]u8) bool {
    const d = w.decode(bytes) catch return false;
    if (d.command != 0x70 or (d.len != 32 and d.len != 292)) return false;
    const expected = request(nonce, std.mem.readInt(u32, d.payload[22..26], .little), std.mem.readInt(u32, d.payload[26..30], .little), if (d.len == 292) d.payload[32..288] else null) catch return false;
    return std.mem.eql(u8, bytes, expected.slice());
}
pub const Writer = struct {
    allocator: std.mem.Allocator,
    target: *const p.Snapshot,
    original: ?[]const u8 = null,
    before: []u8,
    after: []u8,
    planned: ?plan.Plan = null,
    mutated: bool = false,
    phase: enum { backup, erase_head, persistent, erase, program, header, verify, done } = .backup,
    at: u32 = 0,
    sector_index: usize = 0,
    id: u32 = 1,
    failure: ?anyerror = null,
    device_status: ?u16 = null,
    context: *anyopaque,
    save: *const fn (*anyopaque, bool, []const u8) anyerror!void,
    save_plan: *const fn (*anyopaque, *const plan.Plan) anyerror!void,
    save_expected: *const fn (*anyopaque, []const u8) anyerror!void,
    pub fn init(a: std.mem.Allocator, target: *const p.Snapshot, original: ?[]const u8, context: *anyopaque, save: *const fn (*anyopaque, bool, []const u8) anyerror!void, save_plan: *const fn (*anyopaque, *const plan.Plan) anyerror!void, save_expected: *const fn (*anyopaque, []const u8) anyerror!void) !Writer {
        if (original) |orig| {
            if (orig.len != plan.flash_size) return error.BackupSize;
            var check = try plan.fromPackage(a, target, orig);
            defer check.deinit(a);
            if (check.usr_count != 0) return error.UnsupportedPackage;
        }
        const before = try a.alloc(u8, plan.flash_size);
        errdefer a.free(before);
        return .{ .allocator = a, .target = target, .original = original, .context = context, .save = save, .save_plan = save_plan, .save_expected = save_expected, .before = before, .after = try a.alloc(u8, plan.flash_size) };
    }
    pub fn deinit(self: *Writer) void {
        if (self.planned) |v| v.deinit(self.allocator);
        self.allocator.free(self.before);
        self.allocator.free(self.after);
    }
    pub fn complete(self: *const Writer) bool {
        return self.phase == .done and self.failure == null;
    }
    // Predicted post-EXIT bytes, never a physical readback claim.
    pub fn expectedAfterExit(self: *const Writer, dst: []u8) !void {
        if (!self.complete() or !self.mutated) return error.ExitNotReady;
        try hw.predictAfterExit(self.planned.?.expected, dst);
    }
    pub fn address(self: *const Writer) u32 {
        return switch (self.phase) {
            .backup, .verify => self.at,
            .erase_head => 0x4000,
            .persistent => hw.slot,
            .erase => @intCast(self.planned.?.sectors[self.sector_index].address),
            .program => @as(u32, @intCast(self.planned.?.sectors[self.sector_index].address)) + self.at,
            .header => 0x4000 + self.at,
            .done => 0,
        };
    }
    pub fn next(self: *const Writer, nonce: [16]u8) !w.Frame {
        if (self.failure != null or self.complete()) return error.WriterStopped;
        return switch (self.phase) {
            .backup, .verify, .persistent => fr.request(nonce, self.id, self.address(), 256),
            .erase_head, .erase => request(nonce, self.id, self.address(), null),
            .program, .header => request(nonce, self.id, self.address(), self.planned.?.expected[self.address()..][0..256]),
            .done => unreachable,
        };
    }
    fn advanceSector(self: *Writer) void {
        while (self.sector_index > 1) {
            self.sector_index -= 1;
            if (self.planned.?.sectors[self.sector_index].changed) {
                self.phase = .erase;
                self.at = 0;
                return;
            }
        }
        self.phase = .header;
        self.at = 256;
    }
    pub fn accept(self: *Writer, bytes: []const u8, nonce: [16]u8) !void {
        self.acceptInner(bytes, nonce) catch |err| {
            self.failure = err;
            return err;
        };
    }
    fn planBackup(self: *Writer) !bool {
        try hw.validateStaging(self.before);
        var planned = if (self.original) |orig| blk: {
            var p_orig = try plan.fromPackage(self.allocator, self.target, orig);
            errdefer p_orig.deinit(self.allocator);
            const sector_end = plan.app_base + p_orig.count * 4096;
            if (p_orig.end > end or sector_end > end) return error.WriteRange;
            if (!std.mem.eql(u8, orig[0..plan.app_base], self.before[0..plan.app_base]) or
                !std.mem.eql(u8, orig[sector_end..hw.slot], self.before[sector_end..hw.slot]) or
                !std.mem.eql(u8, orig[hw.slot_end..], self.before[hw.slot_end..])) return error.ProtectedAreaChanged;
            @memcpy(p_orig.expected[hw.slot..hw.slot_end], self.before[hw.slot..hw.slot_end]);
            p_orig.changed = 0;
            for (p_orig.sectors[0..p_orig.count]) |*s| {
                s.changed = !std.mem.eql(u8, self.before[s.address..][0..4096], p_orig.expected[s.address..][0..4096]);
                p_orig.changed += @intFromBool(s.changed);
            }
            break :blk p_orig;
        } else blk: {
            var p_cur = try plan.fromPackage(self.allocator, self.target, self.before);
            errdefer p_cur.deinit(self.allocator);
            if (p_cur.end > end) return error.WriteRange;
            if (p_cur.usr_count != 0) return error.UnsupportedPackage;
            break :blk p_cur;
        };
        if (planned.changed != 0 and !planned.sectors[0].changed) {
            planned.sectors[0].changed = true;
            planned.changed += 1;
        }
        self.planned = planned;
        self.sector_index = planned.count;
        try self.save_plan(self.context, &self.planned.?);
        return planned.changed != 0;
    }
    fn acceptInner(self: *Writer, bytes: []const u8, nonce: [16]u8) !void {
        if (self.failure != null or self.complete()) return error.WriterStopped;
        const d = try w.decode(bytes);
        const reading = self.phase == .backup or self.phase == .verify or self.phase == .persistent;
        var prefix: [22]u8 = undefined;
        fr.prefix(if (reading) 6 else 9, nonce, &prefix);
        if (d.command != 0x70 or d.len < 38 or !std.mem.eql(u8, d.payload[0..22], &prefix)) return error.WriteSession;
        const b = &d.payload;
        if (std.mem.readInt(u32, b[22..26], .little) != self.id or std.mem.readInt(u32, b[26..30], .little) != self.address()) return error.WriteSequence;
        const len = std.mem.readInt(u16, b[30..32], .little);
        self.device_status = std.mem.readInt(u16, b[32..34], .little);
        if (d.len != 38 + @as(usize, len)) return error.WriteShape;
        if (self.device_status.? != 0) return error.WriteDeviceError;
        if (len != (if (reading) @as(u16, 256) else 0)) return error.WriteShape;
        if (std.mem.readInt(u32, b[34..38], .little) != (if (reading) std.hash.Crc32.hash(b[38..294]) else 0)) return error.WriteCrc;
        switch (self.phase) {
            .backup, .verify => {
                const dst = if (self.phase == .backup) self.before else self.after;
                @memcpy(dst[self.at..][0..256], b[38..294]);
                self.at += 256;
                if (self.at == plan.flash_size) {
                    try self.save(self.context, self.phase == .verify, dst);
                    if (self.phase == .backup) {
                        self.mutated = try self.planBackup();
                        self.phase = if (!self.mutated) .done else .erase_head;
                        self.at = 0;
                    } else {
                        if (!std.mem.eql(u8, self.after, self.planned.?.expected)) return error.ReadbackMismatch;
                        self.phase = .done;
                    }
                }
            },
            .erase_head => self.phase = .persistent,
            .persistent => {
                try hw.acceptPersistentPage(b[38..294], self.before, self.planned.?.expected);
                try self.save_expected(self.context, self.planned.?.expected);
                self.advanceSector();
            },
            .erase => {
                self.phase = .program;
                self.at = 0;
            },
            .program => {
                self.at += 256;
                if (self.at == 4096) self.advanceSector();
            },
            .header => {
                if (self.at == 0) {
                    self.phase = .verify;
                    self.at = 0;
                } else self.at = if (self.at == 3840) 0 else self.at + 256;
            },
            .done => unreachable,
        }
        self.id += 1;
    }
};
