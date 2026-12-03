// SPDX-License-Identifier: MIT
const std = @import("std");
const w = @import("wire.zig");
pub const capacity = 0x100000;
pub fn validRange(offset: u32, length: u32) bool {
    return length != 0 and offset < capacity and length <= capacity - offset;
}
pub fn prefix(op: u8, nonce: [16]u8, b: []u8) void {
    @memcpy(b[0..4], "FBD1");
    b[4] = 1;
    b[5] = op;
    @memcpy(b[6..22], &nonce);
}
pub fn request(nonce: [16]u8, id: u32, offset: u32, length: u16) !w.Frame {
    if (length > 256 or !validRange(offset, length)) return error.FlashRange;
    var b: [32]u8 = undefined;
    prefix(5, nonce, &b);
    std.mem.writeInt(u32, b[22..26], id, .little);
    std.mem.writeInt(u32, b[26..30], offset, .little);
    std.mem.writeInt(u16, b[30..32], length, .little);
    return w.encode(0x70, &b);
}
pub const Reader = struct {
    offset: u32,
    length: u32,
    received: u32 = 0,
    id: u32 = 1,
    device_status: ?u16 = null,
    failure: ?anyerror = null,
    hash: std.crypto.hash.sha2.Sha256 = .init(.{}),
    sink: *anyopaque,
    write: *const fn (*anyopaque, []const u8) anyerror!void,
    pub fn count(self: *const Reader) u16 {
        return @intCast(@min(256, self.length - self.received));
    }
    pub fn complete(self: *const Reader) bool {
        return self.received == self.length and self.failure == null;
    }
    pub fn next(self: *const Reader, nonce: [16]u8) !w.Frame {
        if (!validRange(self.offset, self.length)) return error.FlashRange;
        return request(nonce, self.id, self.offset + self.received, self.count());
    }
    pub fn digest(self: *const Reader) [32]u8 {
        var h = self.hash;
        var result: [32]u8 = undefined;
        h.final(&result);
        return result;
    }
    pub fn accept(self: *Reader, frame: []const u8, nonce: [16]u8) !void {
        const d = try w.decode(frame);
        var expected: [22]u8 = undefined;
        prefix(6, nonce, &expected);
        if (d.command != 0x70 or d.len < 38 or !std.mem.eql(u8, d.payload[0..22], &expected)) return error.FlashSession;
        const b = &d.payload;
        if (std.mem.readInt(u32, b[22..26], .little) != self.id or std.mem.readInt(u32, b[26..30], .little) != self.offset + self.received) return error.FlashSequence;
        const len = std.mem.readInt(u16, b[30..32], .little);
        const status = std.mem.readInt(u16, b[32..34], .little);
        const crc = std.mem.readInt(u32, b[34..38], .little);
        if (d.len != 38 + @as(usize, len)) return error.FlashShape;
        self.device_status = status;
        if (status != 0) {
            if (len != 0 or crc != 0) return error.FlashShape;
            return error.FlashDeviceError;
        }
        if (len != self.count() or len == 0) return error.FlashLength;
        const data = b[38..][0..len];
        if (std.hash.Crc32.hash(data) != crc) return error.FlashCrc;
        try self.write(self.sink, data);
        self.hash.update(data);
        self.received += len;
        self.id += 1;
    }
};
