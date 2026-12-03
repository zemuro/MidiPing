// SPDX-License-Identifier: MIT
// Independently implemented from the MFLRRO1 wire contract. No firmware included.
const std = @import("std");
pub const Command = enum(u16) { identity = 0xfc40, jedec = 0xfc0a, key = 0xfc09, uid = 0xfc42, buffer = 0xfc14, status = 0xfc46, adc2 = 0xfc49, crc32 = 0xfc41, crc16 = 0xfc0e, read = 0xfd05, run_app = 0xfc0c };
pub fn command(op: Command) [16]u8 {
    var c: [16]u8 = @splat(0xff);
    std.mem.writeInt(u16, c[0..2], @intFromEnum(op), .big);
    if (op == .key) std.mem.writeInt(u32, c[2..6], 0x00ac6900, .big);
    return c;
}
pub fn range(op: Command, address: u32, length: u32, capacity: u32) ![16]u8 {
    if (op != .read and op != .crc32 and op != .crc16) return error.InvalidCommand;
    if (length == 0 or address > capacity or length > capacity - address) return error.Bounds;
    if (op != .crc32 and length > 65535) return error.Bounds;
    var c = command(op);
    std.mem.writeInt(u32, c[2..6], address, .big);
    if (op == .crc32) std.mem.writeInt(u32, c[6..10], length, .big) else std.mem.writeInt(u16, c[6..8], @intCast(length), .big);
    return c;
}
pub fn reply(op: Command, bytes: []const u8) !void {
    if (bytes.len != 16) return error.ReplyLength;
    if (std.mem.readInt(u16, bytes[0..2], .big) != @intFromEnum(op)) return error.ReplyOpcode;
}
pub fn identity(bytes: []const u8) !u32 {
    return probeEntry(bytes, "MFLRRO1");
}
pub fn probeEntry(bytes: []const u8, expected: *const [7]u8) !u32 {
    try reply(.identity, bytes);
    if (!std.mem.eql(u8, bytes[2..9], expected)) return error.ProbeIdentity;
    return std.mem.readInt(u32, bytes[10..14], .big);
}
pub fn jedec(bytes: []const u8) !u32 {
    try reply(.jedec, bytes);
    return std.mem.readInt(u32, bytes[4..8], .little);
}
pub fn uid(bytes: []const u8) ![8]u8 {
    try reply(.uid, bytes);
    return bytes[2..10].*;
}
pub fn crc32(bytes: []const u8) !u32 {
    try reply(.crc32, bytes);
    return std.mem.readInt(u32, bytes[2..6], .big);
}
pub fn crc16(bytes: []const u8) !u16 {
    try reply(.crc16, bytes);
    return std.mem.readInt(u16, bytes[2..4], .big);
}
