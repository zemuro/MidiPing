// SPDX-License-Identifier: MIT
// FM-1 ROM contract for the reviewed MFLRRO1 probe, slot A only.
const std = @import("std");
const Crc = std.hash.crc.Crc16Xmodem;
const base: u32 = 0x01c20000;
const size = 3444;
const block = 512;
const hash = "43cd513e0f52f893eeea295b7f1fc01f3ff262e82dfa3f91c8825915ff0344e3";

pub const Probe = enum {
    dump,
    adc2,
    adc2_precharge,
    adc2_inline_status,

    pub fn sha256(self: Probe) []const u8 {
        return switch (self) {
            .dump => hash,
            .adc2 => "0828eb0953b9605fcbd15240a67608d850a820e748ff6bf3af25524c42b4abdd",
            .adc2_precharge => "28a37b66da0a0c1c0d07b6ed58dbc800f591c9a02922ef25c2833eb30693e981",
            .adc2_inline_status => "f6244c7c733b1da388ae4ea5e57cab972e27652266aa44395c08d2de6ee918bf",
        };
    }
};
pub fn validateProbe(image: []const u8, probe: Probe) !void {
    const length: usize = switch (probe) {
        .dump => size,
        .adc2 => 3724,
        .adc2_precharge => 3836,
        .adc2_inline_status => 3912,
    };
    const expected_hash = probe.sha256();
    if (image.len != length) return error.ProbeSize;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(image, &digest, .{});
    if (!std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), expected_hash)) return error.ProbeHash;
}
pub fn validate(image: []const u8) !void {
    return validateProbe(image, .dump);
}

fn transform(bytes: []u8) void {
    // Each USB block restarts the documented GB2312 CRC stream from zero.
    const seed = [_]u8{ 0xc3, 0xcf, 0xc0, 0xe8, 0xce, 0xd2, 0xb0, 0xae, 0xc4, 0xe3, 0xa3, 0xac, 0xd3, 0xf1, 0xc1, 0xd6 };
    var stream = Crc.init();
    for (bytes, 0..) |*b, i| {
        const n = i % seed.len;
        stream.update(seed[n..][0..1]);
        b.* ^= @truncate(stream.final());
    }
}
fn rom(op: u16, address: u32, arg: u16) [16]u8 {
    var cmd: [16]u8 = @splat(0xff);
    std.mem.writeInt(u16, cmd[0..2], op, .big);
    std.mem.writeInt(u32, cmd[2..6], address, .big);
    std.mem.writeInt(u16, cmd[6..8], arg, .big);
    return cmd;
}
pub fn launch(session: anytype, scratch: []u8, image: []const u8) !void {
    return launchProbe(session, scratch, image, .dump);
}
pub fn launchProbe(session: anytype, scratch: []u8, image: []const u8, probe: Probe) !void {
    try validateProbe(image, probe);
    try transferVerified(session, scratch, image);
}
fn transferVerified(session: anytype, scratch: []u8, image: []const u8) !void {
    if (scratch.len < block) return error.ScratchSize;
    var inquiry: [16]u8 = @splat(0);
    inquiry[0] = 0x12;
    inquiry[4] = 36;
    try session.execute(inquiry, .in, scratch[0..36], 5);
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, scratch[8..16], " "), "WL82") or
        !std.mem.eql(u8, std.mem.trimEnd(u8, scratch[16..32], " "), "UBOOT1.00")) return error.UnexpectedRom;
    var storage: [4096]u8 = @splat(0);
    const expected = storage[0..std.mem.alignForward(usize, image.len, block)];
    @memcpy(expected[0..image.len], image);
    const buf = scratch[0..block];
    for (0..expected.len / block) |i| {
        const off = i * block;
        @memcpy(buf, expected[off..][0..block]);
        transform(buf);
        var cmd = rom(0xfb06, base + @as(u32, @intCast(off)), block);
        cmd[8] = 0;
        std.mem.writeInt(u16, cmd[9..11], Crc.hash(buf), .little);
        try session.execute(cmd, .out, buf, 5);
    }
    for (0..expected.len / block) |i| {
        const off = i * block;
        try session.execute(rom(0xfd07, base + @as(u32, @intCast(off)), block), .in, buf, 5);
        transform(buf);
        if (!std.mem.eql(u8, buf, expected[off..][0..block])) return error.RamReadback;
    }
    try session.execute(rom(0xfb08, base, 1), .in, scratch[0..16], 5);
    if (!std.mem.eql(u8, scratch[0..2], &.{ 0xfb, 0x08 })) return error.JumpReply;
}

test "ROM block stream matches independent CRC vector" {
    var bytes: [block]u8 = @splat(0);
    transform(&bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&bytes, &digest, .{});
    try std.testing.expectEqualStrings("40a6686839ae71bed8120b543998bde8fa7019a93a02332b9b183c2d50ebe194", &std.fmt.bytesToHex(digest, .lower));
    try std.testing.expectEqual(@as(u16, 0x8b01), Crc.hash(&bytes));
}
test "exact ROM sequence and mismatch in final padding prevents jump" {
    const Fake = struct {
        writes: usize = 0,
        reads: usize = 0,
        jumps: usize = 0,
        corrupt: bool,
        blocks: usize,
        ram: [4096]u8 = undefined,
        pub fn execute(self: *@This(), cmd: [16]u8, dir: @import("recovery_scsi.zig").Direction, data: []u8, _: u32) !void {
            const t = std.testing;
            switch (std.mem.readInt(u16, cmd[0..2], .big)) {
                0x1200 => {
                    try t.expect(dir == .in and data.len == 36);
                    @memset(data, ' ');
                    @memcpy(data[8..12], "WL82");
                    @memcpy(data[16..25], "UBOOT1.00");
                },
                0xfb06 => {
                    const off = self.writes * block;
                    try t.expect(dir == .out and self.reads == 0 and data.len == block and cmd[8] == 0);
                    try t.expectEqual(base + off, std.mem.readInt(u32, cmd[2..6], .big));
                    try t.expectEqual(block, std.mem.readInt(u16, cmd[6..8], .big));
                    try t.expectEqual(Crc.hash(data), std.mem.readInt(u16, cmd[9..11], .little));
                    @memcpy(self.ram[off..][0..block], data);
                    self.writes += 1;
                },
                0xfd07 => {
                    const off = self.reads * block;
                    try t.expect(dir == .in and self.writes == self.blocks and data.len == block);
                    try t.expectEqual(base + off, std.mem.readInt(u32, cmd[2..6], .big));
                    @memcpy(data, self.ram[off..][0..block]);
                    self.reads += 1;
                    if (self.corrupt and self.reads == self.blocks) data[block - 1] ^= 1;
                },
                0xfb08 => {
                    try t.expect(dir == .in and self.reads == self.blocks and data.len == 16);
                    try t.expectEqual(base, std.mem.readInt(u32, cmd[2..6], .big));
                    try t.expectEqual(1, std.mem.readInt(u16, cmd[6..8], .big));
                    @memcpy(data[0..2], cmd[0..2]);
                    self.jumps += 1;
                },
                else => return error.UnexpectedCommand,
            }
        }
    };
    var probe: [3724]u8 = undefined;
    for (&probe, 0..) |*v, i| v.* = @truncate(i ^ (i >> 8));
    var scratch: [block]u8 = undefined;
    for ([_]Probe{ .dump, .adc2 }) |mode| {
        const length: usize = if (mode == .dump) size else 3724;
        for ([_]bool{ false, true }) |corrupt| {
            var fake: Fake = .{ .corrupt = corrupt, .blocks = std.mem.alignForward(usize, length, block) / block };
            try std.testing.expectError(error.ProbeHash, launchProbe(&fake, &scratch, probe[0..length], mode));
            try std.testing.expectEqual(0, fake.writes);
            const result = transferVerified(&fake, &scratch, probe[0..length]);
            if (corrupt) try std.testing.expectError(error.RamReadback, result) else try result;
            try std.testing.expectEqual(@intFromBool(!corrupt), fake.jumps);
        }
    }
}
