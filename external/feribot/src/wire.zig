// SPDX-License-Identifier: MIT
const std = @import("std");
pub const max_frame = 1024;
pub const Frame = struct {
    bytes: [1024]u8 = undefined,
    len: usize = 0,
    pub fn slice(self: *const Frame) []const u8 {
        return self.bytes[0..self.len];
    }
};
pub const Decoded = struct {
    command: u8,
    payload: [889]u8 = undefined,
    len: usize,
    pub fn slice(self: *const Decoded) []const u8 {
        return self.payload[0..self.len];
    }
};
pub const start = [_]u8{ 0xf0, 0x22, 0x24, 0x35, 0x7f, 0xf7 };
pub fn encode(command: u8, payload: []const u8) !Frame {
    if (payload.len > 887) return error.FrameTooLarge;
    var plain: [894]u8 = undefined;
    plain[0] = 0;
    plain[1] = 0x59;
    plain[2] = command;
    plain[3] = @truncate(payload.len);
    plain[4] = @truncate(payload.len >> 8);
    plain[5] = @truncate(payload.len >> 16);
    @memcpy(plain[6 .. 6 + payload.len], payload);
    var sum: u8 = 0;
    for (payload) |v| sum +%= v;
    plain[6 + payload.len] = ~sum;
    var out: Frame = .{};
    out.bytes[0] = 0xf0;
    out.len = 1;
    var bits: u32 = 0;
    var count: u5 = 0;
    for (plain[0 .. payload.len + 7]) |b| {
        bits |= @as(u32, b) << count;
        count += 8;
        while (count >= 7) {
            out.bytes[out.len] = @truncate(bits & 0x7f);
            out.len += 1;
            bits >>= 7;
            count -= 7;
        }
    }
    if (count != 0) {
        out.bytes[out.len] = @intCast(bits);
        out.len += 1;
    }
    out.bytes[out.len] = 0xf7;
    out.len += 1;
    return out;
}
pub fn decode(frame: []const u8) !Decoded {
    if (frame.len < 10 or frame.len > 1024 or frame[0] != 0xf0 or frame[frame.len - 1] != 0xf7) return error.Framing;
    var raw: [894]u8 = undefined;
    var len: usize = 0;
    var bits: u32 = 0;
    var count: u5 = 0;
    for (frame[1 .. frame.len - 1]) |b| {
        if (b >= 0x80) return error.Status;
        bits |= @as(u32, b) << count;
        count += 7;
        if (count >= 8) {
            if (len == raw.len) return error.FrameTooLarge;
            raw[len] = @truncate(bits);
            len += 1;
            bits >>= 8;
            count -= 8;
        }
    }
    if (bits != 0) return error.Padding;
    if (len < 7 or raw[0] != 0 or raw[1] != 0x59) return error.Header;
    const size = @as(usize, raw[3]) | (@as(usize, raw[4]) << 8) | (@as(usize, raw[5]) << 16);
    if (size != len - 7) return error.Length;
    var sum: u8 = 0;
    for (raw[6 .. len - 1]) |b| sum +%= b;
    if (raw[len - 1] != ~sum) return error.Checksum;
    var out: Decoded = .{ .command = raw[2], .len = size };
    @memcpy(out.payload[0..size], raw[6 .. len - 1]);
    const canonical = try encode(out.command, out.slice());
    if (!std.mem.eql(u8, frame, canonical.slice())) return error.Noncanonical;
    return out;
}
pub const Identity = struct {
    bytes: [27]u8,
    len: usize,
    pub fn slice(self: *const Identity) []const u8 {
        return self.bytes[0..self.len];
    }
};
pub fn identity(d: *const Decoded) !Identity {
    if (d.command != 0x11 or d.len != 27) return error.IdentityShape;
    const end = std.mem.indexOfScalar(u8, d.slice(), 0) orelse 27;
    if (end == 0) return error.IdentityShape;
    for (d.payload[0..end]) |b| if (b < 0x20 or b > 0x7e) return error.IdentityShape;
    for (d.payload[end..27]) |b| if (b != 0) return error.IdentityShape;
    return .{ .bytes = d.payload[0..27].*, .len = end };
}
pub const Phase = enum { application, loader };
pub const Request = struct { header: [8]u8, offset: u32, length: u32 };
pub fn request(d: *const Decoded) !Request {
    if (d.command != 0x30 or d.len != 8) return error.RequestShape;
    const p = d.slice();
    return .{ .header = p[0..8].*, .offset = std.mem.readInt(u32, p[1..5], .little), .length = @as(u32, p[5]) | (@as(u32, p[6]) << 8) | (@as(u32, p[7]) << 16) };
}
pub const Response = struct { frame: Frame, finish: bool, offset: usize, length: usize };
pub fn serve(logical: []const u8, phase: Phase, r: Request) !Response {
    if (r.header[0] != 0) return error.Flag;
    const special = r.offset == 0xe0000000 or r.offset == 0xf0000000;
    var bytes: []const u8 = undefined;
    if (special) {
        const expected: u32 = if (phase == .application) 0xe0000000 else 0xf0000000;
        if (r.offset != expected or r.length != 8) return error.FinishShape;
        bytes = "success\x00";
    } else {
        if (r.length == 0 or r.length > 512) return error.ReadSize;
        if (r.offset > logical.len or r.length > logical.len - r.offset) return error.Bounds;
        bytes = logical[r.offset .. @as(usize, r.offset) + r.length];
    }
    var payload: [520]u8 = undefined;
    @memcpy(payload[0..8], &r.header);
    @memcpy(payload[8 .. 8 + bytes.len], bytes);
    return .{ .frame = try encode(0x30, payload[0 .. bytes.len + 8]), .finish = special, .offset = r.offset, .length = bytes.len };
}
