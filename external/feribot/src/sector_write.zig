// SPDX-License-Identifier: MIT
// Fixed-sector experiment, independent of OS and filesystem.
const std = @import("std");
const w = @import("wire.zig");
const fr = @import("flash_read.zig");
pub const sector: u32 = 0xdf000;
pub const build_id = "FBDIAG0000000015".*;
pub fn request(nonce: [16]u8, id: u32, offset: u32, data: ?*const [256]u8) !w.Frame {
    return requestWithin(nonce, id, offset, data, sector, sector + 4096);
}
pub fn requestWithin(nonce: [16]u8, id: u32, offset: u32, data: ?*const [256]u8, base: u32, end: u32) !w.Frame {
    if (id == 0 or offset < base or offset >= end or offset % 256 != 0 or (data == null and offset % 4096 != 0)) return error.WriteRange;
    var b: [292]u8 = undefined;
    fr.prefix(if (data == null) 7 else 8, nonce, &b);
    std.mem.writeInt(u32, b[22..26], id, .little);
    std.mem.writeInt(u32, b[26..30], offset, .little);
    std.mem.writeInt(u16, b[30..32], if (data == null) 0 else 256, .little);
    if (data) |p| {
        @memcpy(b[32..288], p);
        std.mem.writeInt(u32, b[288..292], std.hash.Crc32.hash(p), .little);
    }
    return w.encode(0x70, b[0..if (data == null) @as(usize, 32) else 292]);
}
pub fn validateRequest(frame: []const u8, nonce: [16]u8) bool {
    const d = w.decode(frame) catch return false;
    if (d.command != 0x70 or (d.len != 32 and d.len != 292)) return false;
    const expected = request(nonce, std.mem.readInt(u32, d.payload[22..26], .little), std.mem.readInt(u32, d.payload[26..30], .little), if (d.len == 292) d.payload[32..288] else null) catch return false;
    return std.mem.eql(u8, expected.slice(), frame);
}
pub const Writer = struct {
    image: [4096]u8,
    before: [12288]u8 = undefined,
    after: [12288]u8 = undefined,
    phase: enum { backup, erase, program, verify, done } = .backup,
    at: u32 = 0,
    id: u32 = 1,
    device_status: ?u16 = null,
    failure: ?anyerror = null,
    context: *anyopaque,
    // Persist entire before image before erase, and final raw readback before comparison.
    save: *const fn (*anyopaque, bool, []const u8) anyerror!void,
    pub fn complete(self: *const Writer) bool {
        return self.phase == .done and self.failure == null;
    }
    pub fn address(self: *const Writer) u32 {
        return if (self.phase == .backup or self.phase == .verify) sector - 4096 + self.at else sector + self.at;
    }
    pub fn next(self: *const Writer, nonce: [16]u8) !w.Frame {
        if (self.failure != null or self.phase == .done) return error.WriterStopped;
        return switch (self.phase) {
            .backup, .verify => fr.request(nonce, self.id, self.address(), 256),
            .erase => request(nonce, self.id, sector, null),
            .program => request(nonce, self.id, self.address(), self.image[self.at..][0..256]),
            .done => unreachable,
        };
    }
    pub fn accept(self: *Writer, frame: []const u8, nonce: [16]u8) !void {
        self.acceptInner(frame, nonce) catch |err| {
            self.failure = err;
            return err;
        };
    }
    fn acceptInner(self: *Writer, frame: []const u8, nonce: [16]u8) !void {
        if (self.failure != null or self.phase == .done) return error.WriterStopped;
        const d = try w.decode(frame);
        const reading = self.phase == .backup or self.phase == .verify;
        var prefix: [22]u8 = undefined;
        fr.prefix(if (reading) 6 else 9, nonce, &prefix);
        if (d.command != 0x70 or d.len < 38 or !std.mem.eql(u8, d.payload[0..22], &prefix)) return error.WriteSession;
        const b = &d.payload;
        if (std.mem.readInt(u32, b[22..26], .little) != self.id or std.mem.readInt(u32, b[26..30], .little) != self.address()) return error.WriteSequence;
        const len = std.mem.readInt(u16, b[30..32], .little);
        self.device_status = std.mem.readInt(u16, b[32..34], .little);
        const crc = std.mem.readInt(u32, b[34..38], .little);
        if (d.len != 38 + @as(usize, len)) return error.WriteShape;
        if (self.device_status.? != 0) return error.WriteDeviceError;
        if (len != (if (reading) @as(u16, 256) else 0)) return error.WriteShape;
        if (crc != (if (reading) std.hash.Crc32.hash(b[38..294]) else 0)) return error.WriteCrc;
        if (reading) {
            const dst = if (self.phase == .backup) &self.before else &self.after;
            @memcpy(dst[self.at..][0..256], b[38..294]);
            self.at += 256;
            if (self.at == 12288) {
                try self.save(self.context, self.phase == .verify, dst);
                if (self.phase == .backup) {
                    self.phase = .erase;
                    self.at = 0;
                } else {
                    if (!std.mem.eql(u8, self.after[0..4096], self.before[0..4096]) or
                        !std.mem.eql(u8, self.after[8192..12288], self.before[8192..12288])) return error.NeighborChanged;
                    if (!std.mem.eql(u8, self.after[4096..8192], &self.image)) return error.ReadbackMismatch;
                    self.phase = .done;
                }
            }
        } else if (self.phase == .erase) {
            self.phase = .program;
            self.at = 0;
        } else {
            self.at += 256;
            if (self.at == 4096) {
                self.phase = .verify;
                self.at = 0;
            }
        }
        self.id += 1;
    }
};
