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
    if (args.len == 8 and std.mem.eql(u8, args[1], "assembly")) {
        const reloc = try cwd.readFileAlloc(init.io, args[2], arena, .limited(1 << 20));
        if (std.mem.indexOf(u8, reloc, "RELOCATION RECORDS") != null) return error.ProbeNeedsLinking;
        // Emit literal bytes so changes invalidate the assembler cache.
        var out: std.Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        try w.writeAll(".section .rdata,\"dr\"\n.balign 16\n");
        const names = [_][]const u8{ "br25_nand_probe", "br25_nand_mask", "br25_mflr_loader", "wl82_ro1_loader" };
        for (args[3..7], names, 0..) |path, name, i| {
            const bytes = try cwd.readFileAlloc(init.io, path, arena, .limited(1 << 20));
            if (i == 3) {
                var hash: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
                if (!std.mem.eql(u8, &std.fmt.bytesToHex(hash, .upper), "43CD513E0F52F893EEEA295B7F1FC01F3FF262E82DFA3F91C8825915FF0344E3")) return error.UnreviewedWL82;
                try w.writeAll(".globl br25_mflr_loader_end\nbr25_mflr_loader_end:\n.balign 16\n");
            }
            try w.print(".globl {s}\n{s}:\n", .{ name, name });
            for (bytes) |byte| try w.print(".byte {d}\n", .{byte});
        }
        try cwd.writeFile(init.io, .{ .sub_path = args[7], .data = out.written() });
        return;
    }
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
