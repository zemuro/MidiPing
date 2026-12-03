// SPDX-License-Identifier: MIT
const std = @import("std");
const Dir = std.Io.Dir;
const block_size = 512;

fn transform(block: []u8) void {
    const salt = [_]u8{ 0xc3, 0xcf, 0xc0, 0xe8, 0xce, 0xd2, 0xb0, 0xae, 0xc4, 0xe3, 0xa3, 0xac, 0xd3, 0xf1, 0xc1, 0xd6 };
    var crc = std.hash.crc.Crc16Ibm3740.init();
    crc.update(&.{ 0xff, 0xff });
    for (block, 0..) |*byte, i| {
        crc.update(salt[i % salt.len ..][0..1]);
        byte.* ^= @truncate(crc.final());
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = Dir.cwd();
    if (args.len >= 4 and std.mem.eql(u8, args[1], "verify")) {
        const exe = try cwd.readFileAlloc(init.io, args[2], arena, .limited(64 << 20));
        for (args[3..]) |path| {
            const payload = try cwd.readFileAlloc(init.io, path, arena, .limited(1 << 20));
            if (payload.len == 0 or std.mem.indexOf(u8, exe, payload) == null) return error.MissingPayload;
        }
        return;
    }
    const nand = args.len == 5 and std.mem.eql(u8, args[1], "nand");
    if (!nand and !(args.len == 4 and std.mem.eql(u8, args[1], "loader"))) return error.InvalidArguments;
    const limit: usize = if (nand) 0x180 else 0x8000;
    const raw = try cwd.readFileAlloc(init.io, args[2], arena, .limited(limit + 1));
    if (raw.len == 0 or raw.len > limit) return error.InvalidImageSize;
    const data = try arena.alloc(u8, std.mem.alignForward(usize, raw.len, block_size));
    @memcpy(data[0..raw.len], raw);
    @memset(data[raw.len..], 0);
    var offset: usize = 0;
    while (offset < data.len) : (offset += block_size) transform(data[offset..][0..block_size]);
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = data });
    if (nand) {
        var mask = [_]u8{0} ** 12;
        transform(&mask);
        try cwd.writeFile(init.io, .{ .sub_path = args[4], .data = &mask });
    }
}
