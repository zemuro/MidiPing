// SPDX-License-Identifier: MIT
// Feribot diagnostic v1 proposal. Not SHRUB capabilities and not implemented by
// existing loaders. The device implementation must adopt this exact contract.
const std = @import("std");
const w = @import("wire.zig");
pub const command: u8 = 0x70;
pub const query_attempt_limit: u8 = 8;
pub const query_retry_ms: u64 = 1000;
pub const Reply = struct { status: u16, words: [8]u32 };
/// Clean loader responses carry immutable launch data, not transport counters.
pub fn sameResponse(a: Reply, b: Reply, _: [16]u8) bool {
    return std.meta.eql(a, b);
}
pub fn parseExitAck(frame: []const u8, nonce: [16]u8, build_id: [16]u8) !void {
    const decoded = try w.decode(frame);
    if (decoded.command != command or decoded.len != 38) return error.DiagnosticShape;
    if (!std.mem.eql(u8, decoded.payload[0..22], &prefix(4, nonce))) return error.DiagnosticSession;
    if (!std.mem.eql(u8, decoded.payload[22..38], &build_id)) return error.DiagnosticBuild;
}
fn prefix(op: u8, nonce: [16]u8) [22]u8 {
    var b: [22]u8 = undefined;
    @memcpy(b[0..4], "FBD1");
    b[4] = 1;
    b[5] = op;
    @memcpy(b[6..22], &nonce);
    return b;
}
pub fn query(nonce: [16]u8) w.Frame {
    return w.encode(command, &prefix(1, nonce)) catch unreachable;
}
pub fn exit(nonce: [16]u8, build_id: [16]u8) w.Frame {
    var b: [38]u8 = undefined;
    @memcpy(b[0..22], &prefix(3, nonce));
    @memcpy(b[22..38], &build_id);
    return w.encode(command, &b) catch unreachable;
}
pub fn parse(frame: []const u8, nonce: [16]u8, build_id: [16]u8) !Reply {
    const d = try w.decode(frame);
    if (d.command != command or d.len != 72) return error.DiagnosticShape;
    if (!std.mem.eql(u8, d.payload[0..22], &prefix(2, nonce))) return error.DiagnosticSession;
    if (!std.mem.eql(u8, d.payload[22..38], &build_id)) return error.DiagnosticBuild;
    var reply: Reply = .{ .status = std.mem.readInt(u16, d.payload[38..40], .little), .words = undefined };
    for (&reply.words, 0..) |*v, i| v.* = std.mem.readInt(u32, d.payload[40 + i * 4 ..][0..4], .little);
    return reply;
}
