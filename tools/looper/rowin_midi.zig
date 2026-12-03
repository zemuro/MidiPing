const std = @import("std");
const w = @cImport({
    @cInclude("windows.h");
    @cInclude("mmsystem.h");
});

pub const Command = enum(u8) { identity = 0x11, erase = 0x21, program = 0x22, read = 0x23, sum = 0x24, reboot = 0x25 };

test "synthetic model read response" {
    var request_bytes: [20]u8 = undefined;
    const model_header = header(0x2180, 16);
    const expected = try std.fmt.hexToBytes(&request_bytes, "f000320d410000000000430000000200004e00f7");
    try std.testing.expectEqualSlices(u8, expected, encode(.read, &model_header));
    var wire: [64]u8 = undefined;
    const raw = try std.fmt.hexToBytes(&wire, "f000320d4101000000004300000002000001040c2050620900000a1838002102050b181006f7");
    var buf: [64]u8 = undefined;
    const data = try decode(raw, .read, &buf);
    try std.testing.expectEqualSlices(u8, &model_header, data[0..8]);
    try std.testing.expectEqual(@as(u32, 0x2715), std.mem.readInt(u32, data[12..16], .little));
    raw[19] ^= 1;
    try std.testing.expectError(error.Checksum, decode(raw, .read, &buf));
}
var input: w.HMIDIIN = null;
test "program payload length uses three bytes; only successful stock ACK is accepted" {
    const payload = [_]u8{0x81} ** 520;
    var data: [1024]u8 = undefined;
    const program = encode(.program, &payload);
    try std.testing.expectEqual(@as(usize, 2 + (527 * 8 + 6) / 7), program.len);
    var unpacked: [527]u8 = @splat(0);
    for (0..unpacked.len * 8) |k| {
        unpacked[k / 8] |= ((program[1 + k / 7] >> @as(u3, @intCast(k % 7))) & 1) << @as(u3, @intCast(k % 8));
    }
    try std.testing.expectEqual(@as(u24, 520), std.mem.readInt(u24, unpacked[3..6], .little));
    try std.testing.expectEqualSlices(u8, &payload, unpacked[6..526]);
    var frame: [64]u8 = undefined;
    for ([_]u8{ 0, 1 }) |status| {
        // Stock replies use command zero, one status byte and its complement.
        const bytes = [_]u8{ 0, 0x59, 0, 1, 0, 0, status, ~status };
        @memset(&frame, 0);
        frame[0] = 0xf0;
        for (bytes, 0..) |b, i| for (0..8) |bit| {
            const k = i * 8 + bit;
            frame[1 + k / 7] |= ((b >> @as(u3, @intCast(bit))) & 1) << @as(u3, @intCast(k % 7));
        };
        frame[11] = 0xf7;
        if (status == 0) {
            try std.testing.expectEqualSlices(u8, &.{0}, try decode(frame[0..12], .program, &data));
        } else try std.testing.expectError(error.WriteRejected, decode(frame[0..12], .program, &data));
    }
}
var output: w.HMIDIOUT = null;
var rx: [2048]u8 = undefined;
var tx: [640]u8 = undefined;
var ih: w.MIDIHDR = std.mem.zeroes(w.MIDIHDR);
var oh: w.MIDIHDR = std.mem.zeroes(w.MIDIHDR);
pub var record: ?*const fn (u8, []const u8) anyerror!void = null;

fn check(code: w.MMRESULT) !void {
    if (code != 0) {
        std.debug.print("WinMM error {d}\n", .{code});
        return error.Midi;
    }
}
pub fn open() !void {
    var in_id: ?u32 = null;
    var out_id: ?u32 = null;
    for (0..w.midiInGetNumDevs()) |n| {
        var caps: w.MIDIINCAPSA = undefined;
        try check(w.midiInGetDevCapsA(n, &caps, @sizeOf(w.MIDIINCAPSA)));
        if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(&caps.szPname, 0), "DFU-Midi")) {
            if (in_id != null) return error.AmbiguousInput;
            in_id = @intCast(n);
        }
    }
    for (0..w.midiOutGetNumDevs()) |n| {
        var caps: w.MIDIOUTCAPSA = undefined;
        try check(w.midiOutGetDevCapsA(n, &caps, @sizeOf(w.MIDIOUTCAPSA)));
        if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(&caps.szPname, 0), "DFU-Midi")) {
            if (out_id != null) return error.AmbiguousOutput;
            out_id = @intCast(n);
        }
    }
    const i = in_id orelse return error.NoDfuMidiInput;
    const o = out_id orelse return error.NoDfuMidiOutput;
    return openPorts(i, o);
}

pub fn openPorts(i: u32, o: u32) !void {
    errdefer closePorts(false);
    ih = std.mem.zeroes(w.MIDIHDR);
    oh = std.mem.zeroes(w.MIDIHDR);
    try check(w.midiInOpen(&input, i, 0, 0, 0));
    try check(w.midiOutOpen(&output, o, 0, 0, 0));
    ih.lpData = @ptrCast(&rx);
    ih.dwBufferLength = rx.len;
    oh.lpData = @ptrCast(&tx);
    oh.dwBufferLength = tx.len;
    try check(w.midiInPrepareHeader(input, &ih, @sizeOf(w.MIDIHDR)));
    try check(w.midiOutPrepareHeader(output, &oh, @sizeOf(w.MIDIHDR)));
    try check(w.midiInStart(input));
    w.Sleep(100);
}
fn checksum(data: []const u8) u8 {
    var s: u8 = 0;
    for (data) |v| s +%= v;
    return ~s;
}
fn encode(cmd: Command, args: []const u8) []const u8 {
    var pkt = [_]u8{0} ** (7 + 8 + 512);
    pkt[1] = 0x59;
    pkt[2] = @intFromEnum(cmd);
    std.mem.writeInt(u24, pkt[3..6], @intCast(args.len), .little);
    @memcpy(pkt[6..][0..args.len], args);
    pkt[6 + args.len] = checksum(args);
    var acc: u16 = 0;
    var bits: u4 = 0;
    var n: usize = 1;
    tx[0] = 0xf0;
    for (pkt[0 .. 7 + args.len]) |v| {
        acc |= @as(u16, v) << bits;
        bits += 8;
        while (bits >= 7) {
            tx[n] = @truncate(acc & 127);
            n += 1;
            acc >>= 7;
            bits -= 7;
        }
    }
    if (bits != 0) {
        tx[n] = @truncate(acc);
        n += 1;
    }
    tx[n] = 0xf7;
    return tx[0 .. n + 1];
}
pub fn decode(raw: []const u8, cmd: Command, dst: []u8) ![]const u8 {
    if (raw.len < 10 or raw[0] != 0xf0 or raw[raw.len - 1] != 0xf7) return error.Frame;
    var bits: u4 = 0;
    var acc: u16 = 0;
    var n: usize = 0;
    for (raw[1 .. raw.len - 1]) |v| {
        if (v > 127) return error.Frame;
        acc |= @as(u16, v) << bits;
        bits += 7;
        if (bits >= 8) {
            if (n == dst.len) return error.Length;
            dst[n] = @truncate(acc);
            n += 1;
            acc >>= 8;
            bits -= 8;
        }
    }
    if (n < 7 or dst[0] != 0 or dst[1] != 0x59) return error.Frame;
    const writing = cmd == .erase or cmd == .program;
    if (if (writing) (dst[2] != 0 and dst[2] != @intFromEnum(cmd)) else dst[2] != @intFromEnum(cmd)) return error.Frame;
    const len: usize = std.mem.readInt(u24, dst[3..6], .little);
    if (n != 7 + len or acc != 0 or raw.len != 2 + (n * 8 + 6) / 7) return error.Length;
    const data = dst[6 .. 6 + len];
    if (dst[6 + len] != checksum(data)) return error.Checksum;
    if (writing and dst[2] == 0 and !std.mem.eql(u8, data, &.{0})) return error.WriteRejected;
    return data;
}
pub fn request(cmd: Command, args: []const u8, dst: []u8) ![]const u8 {
    if (args.len > 520) return error.Length;
    const bytes = encode(cmd, args);
    ih.dwBytesRecorded = 0;
    try check(w.midiInAddBuffer(input, &ih, @sizeOf(w.MIDIHDR)));
    oh.dwBufferLength = @intCast(bytes.len);
    if (record) |log| try log('>', bytes);
    try check(w.midiOutLongMsg(output, &oh, @sizeOf(w.MIDIHDR)));
    const fi: *volatile u32 = &ih.dwFlags;
    const fo: *volatile u32 = &oh.dwFlags;
    const start = w.GetTickCount64();
    while (fi.* & w.MHDR_DONE == 0 or fo.* & w.MHDR_DONE == 0) {
        if (w.GetTickCount64() - start > 3000) {
            std.debug.print("Timeout: ih.flags=0x{x} ih.bytes={d} oh.flags=0x{x}\n", .{ fi.*, ih.dwBytesRecorded, fo.* });
            return error.Timeout;
        }
        w.Sleep(1);
    }
    if (ih.dwBytesRecorded > rx.len) return error.Length;
    const raw = rx[0..ih.dwBytesRecorded];
    if (record) |log| try log('<', raw);
    return decode(raw, cmd, dst);
}
pub fn header(offset: u32, size: u24) [8]u8 {
    var h: [8]u8 = undefined;
    h[0] = 0; // Internal flash.
    std.mem.writeInt(u32, h[1..5], offset, .little);
    std.mem.writeInt(u24, h[5..8], size, .little);
    return h;
}
pub fn resetInput() !void {
    _ = w.midiInReset(input);
    try check(w.midiInStart(input));
    w.Sleep(50);
}
pub fn close() void {
    closePorts(true);
}
pub fn closePorts(reset_output: bool) void {
    if (input != null) {
        _ = w.midiInReset(input);
        _ = w.midiInUnprepareHeader(input, &ih, @sizeOf(w.MIDIHDR));
        _ = w.midiInClose(input);
        input = null;
    }
    if (output != null) {
        const flags: *volatile u32 = &oh.dwFlags;
        if (reset_output or flags.* & w.MHDR_INQUEUE != 0) _ = w.midiOutReset(output);
        _ = w.midiOutUnprepareHeader(output, &oh, @sizeOf(w.MIDIHDR));
        _ = w.midiOutClose(output);
        output = null;
    }
}
