// SPDX-License-Identifier: MIT
// Fixed FM-1 cold-entry experiment: one header sector, no mutation retries.
const std = @import("std");
const p = @import("package.zig");
const fr = @import("flash_read.zig");
const sw = @import("sector_write.zig");
const w = @import("wire.zig");
pub const build_id = "FBDIAG0000000020".*;
pub const slot = 0xe4f00;
pub const slot_end = slot + 80;
pub const end = 0x5000;
pub const Mode = enum { prepare, restore };
pub fn validateStaging(bytes: []const u8) !void {
    if (bytes.len != fr.capacity) return error.BackupSize;
    const r = bytes[slot..slot_end];
    if (!std.mem.allEqual(u8, r, 255)) try validateRecord(r);
    var address: usize = 0xfef00;
    while (address >= 0x1f00) : (address -= 4096) {
        const other = bytes[address..][0..80];
        if (address != slot and p.read16(other[6..]) == 0x5441 and p.read16(other) == p.crc16(other[2..])) return error.PersistentConflict;
    }
    const h = bytes[0xe0000..0xe0020];
    const size = p.read32(h[8..]);
    if (p.crc16(h[2..]) != p.read16(h) or p.read32(h[4..]) != 0xe0000 or
        size < 64 or size > 0x4f00 or !std.mem.eql(u8, h[16..27], "LOADER.BIN" ++ "\x00")) return error.StagedLoader;
}
pub fn validateRecord(r: []const u8) !void {
    if (r.len != 80) return error.PersistentRequest;
    if (p.crc16(r[2..]) == 0 or p.crc16(r[2..]) != p.read16(r) or
        p.read16(r[2..]) != 0x5a0d or p.read16(r[4..]) != 0x5a01 or
        p.read16(r[6..]) != 0x5441 or p.read32(r[72..]) != 0xe0000 or
        p.read32(r[40..]) != 0 or p.read32(r[44..]) != 0) return error.PersistentRequest;
}
pub fn acceptPersistentPage(page: []const u8, before: []const u8, expected: []u8) !void {
    if (page.len != 256 or before.len != fr.capacity or expected.len != fr.capacity) return error.BackupSize;
    try validateRecord(page[0..80]);
    if (!std.mem.eql(u8, page[80..], before[slot_end .. slot + 256])) return error.OutsideHeaderChanged;
    const prior = before[slot..slot_end];
    if (!std.mem.allEqual(u8, prior, 255) and !std.mem.eql(u8, prior, page[0..80])) return error.PersistentRequest;
    @memcpy(expected[slot..slot_end], page[0..80]);
}
pub fn predictAfterExit(expected: []const u8, dst: []u8) !void {
    if (dst.len != fr.capacity or expected.len != fr.capacity) return error.BackupSize;
    @memcpy(dst, expected);
    @memset(dst[slot + 6 .. slot + 8], 0);
}
pub const limit = 11000; // Shared retention budget; 8192 reads + at most 17 mutations.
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
    mode: Mode,
    original: ?[]const u8,
    before: []u8,
    after: []u8,
    expected: []u8,
    phase: enum { backup, erase_head, persistent, header, verify, done } = .backup,
    at: u32 = 0,
    id: u32 = 1,
    failure: ?anyerror = null,
    device_status: ?u16 = null,
    context: *anyopaque,
    save: *const fn (*anyopaque, bool, []const u8) anyerror!void,
    pub fn init(a: std.mem.Allocator, mode: Mode, original: ?[]const u8, context: *anyopaque, save: *const fn (*anyopaque, bool, []const u8) anyerror!void) !Writer {
        if (mode == .restore and (original == null or original.?.len != fr.capacity)) return error.BackupSize;
        if (mode == .restore) try @import("install_plan.zig").validateImage(a, original.?);
        const before = try a.alloc(u8, fr.capacity);
        errdefer a.free(before);
        const after = try a.alloc(u8, fr.capacity);
        errdefer a.free(after);
        return .{ .allocator = a, .mode = mode, .original = original, .context = context, .save = save, .before = before, .after = after, .expected = try a.alloc(u8, fr.capacity) };
    }
    pub fn deinit(self: *Writer) void {
        self.allocator.free(self.expected);
        self.allocator.free(self.before);
        self.allocator.free(self.after);
    }
    pub fn complete(self: *const Writer) bool {
        return self.phase == .done and self.failure == null;
    }
    // Predicted post-EXIT bytes, never a physical readback claim.
    pub fn expectedAfterExit(self: *const Writer, dst: []u8) !void {
        if (!self.complete() or self.mode != .restore) return error.ExitNotReady;
        try predictAfterExit(self.expected, dst);
    }
    pub fn address(self: *const Writer) u32 {
        return switch (self.phase) {
            .backup, .verify => self.at,
            .erase_head => 0x4000,
            .persistent => slot,
            .header => 0x4000 + self.at,
            .done => 0,
        };
    }
    pub fn next(self: *const Writer, nonce: [16]u8) !w.Frame {
        if (self.failure != null or self.complete()) return error.WriterStopped;
        return switch (self.phase) {
            .backup, .verify, .persistent => fr.request(nonce, self.id, self.address(), 256),
            .erase_head => request(nonce, self.id, self.address(), null),
            .header => request(nonce, self.id, self.address(), self.expected[self.address()..][0..256]),
            .done => unreachable,
        };
    }
    pub fn accept(self: *Writer, bytes: []const u8, nonce: [16]u8) !void {
        self.acceptInner(bytes, nonce) catch |err| {
            self.failure = err;
            return err;
        };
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
                if (self.at == fr.capacity) {
                    try self.save(self.context, self.phase == .verify, dst);
                    if (self.phase == .backup) {
                        try validateStaging(self.before);
                        @memcpy(self.expected, self.before);
                        if (self.mode == .prepare) {
                            try @import("install_plan.zig").validateImage(self.allocator, self.before);
                            if (std.mem.allEqual(u8, self.before[0x4000..0x5000], 255)) return error.HeaderAlreadyErased;
                            @memset(self.expected[0x4000..0x5000], 255);
                        } else {
                            const original = self.original.?;
                            if (!std.mem.eql(u8, original[0..0x4000], self.before[0..0x4000]) or
                                !std.mem.eql(u8, original[0x5000..slot], self.before[0x5000..slot]) or
                                !std.mem.eql(u8, original[slot_end..], self.before[slot_end..])) return error.OutsideHeaderChanged;
                            if (!std.mem.eql(u8, original[slot..slot_end], self.before[slot..slot_end])) {
                                if (!std.mem.allEqual(u8, original[slot..slot_end], 255)) return error.PersistentRequest;
                                try validateRecord(self.before[slot..slot_end]);
                            }
                            if (std.mem.allEqual(u8, original[0x4000..0x5000], 255)) return error.InvalidBackup;
                            @memcpy(self.expected[0x4000..0x5000], original[0x4000..0x5000]);
                        }
                        self.phase = .erase_head;
                        self.at = 0;
                    } else {
                        if (!std.mem.eql(u8, self.after, self.expected)) return error.ReadbackMismatch;
                        self.phase = .done;
                    }
                }
            },
            .erase_head => {
                self.phase = .persistent;
            },
            .persistent => {
                try acceptPersistentPage(b[38..294], self.before, self.expected);
                self.phase = if (self.mode == .prepare) .verify else .header;
                self.at = if (self.mode == .prepare) 0 else 256;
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
