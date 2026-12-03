// SPDX-License-Identifier: MIT
const std = @import("std");
const p = @import("recovery_protocol.zig");

pub const capacity = 1 << 20;
pub const block = 4096;
pub const Result = struct {
    jedec: u32,
    encoded_key: [2]u8,
    uid: [8]u8,
    crc32: u32,
    sha256: [32]u8,
    // null means that the command reply was received. Return of the application
    // requires a separate observation, including when transport detaches.
    run_app_error: ?anyerror,
};

fn request(session: anytype, cdb: [16]u8, buf: []u8) !void {
    try session.execute(cdb, .in, buf, 5);
    if (cdb[0] == 0xfc) try p.reply(@enumFromInt(std.mem.readInt(u16, cdb[0..2], .big)), buf);
}

// Caller owns the open session and supplies scratch aligned for its adapter.
// save() must persist the entire verified image before returning success.
pub fn run(a: std.mem.Allocator, session: anytype, scratch: *[block]u8, destination: anytype) !Result {
    var result = try readVerified(a, session, scratch, destination, "MFLRRO1");
    request(session, p.command(.run_app), scratch[0..16]) catch |err| {
        result.run_app_error = err;
    };
    return result;
}

pub fn readVerified(a: std.mem.Allocator, session: anytype, scratch: *[block]u8, destination: anytype, comptime expected: *const [7]u8) !Result {
    const r = scratch[0..16];
    try request(session, p.command(.identity), r);
    if (try p.probeEntry(r, expected) != 0x01c20000) return error.ProbeEntry;
    try request(session, p.command(.jedec), r);
    const jedec = try p.jedec(r);
    if (r[2] != 3 or jedec & 0xff != 20) return error.UnsupportedCapacity;
    try request(session, p.command(.key), r);
    const encoded_key = r[6..8].*;
    try request(session, p.command(.uid), r);
    const uid = try p.uid(r);
    try request(session, p.command(.buffer), r);
    if (std.mem.readInt(u32, r[2..6], .big) != block) return error.ProbeBuffer;
    try request(session, p.command(.status), r);
    if (r[2] != 0) return error.ProbeStatus;
    try request(session, try p.range(.crc32, 0, capacity, capacity), r);
    const expected_crc = try p.crc32(r);
    const image = try a.alloc(u8, capacity);
    defer a.free(image);
    var at: u32 = 0;
    while (at < capacity) : (at += block) {
        try request(session, try p.range(.read, at, block, capacity), scratch);
        @memcpy(image[at..][0..block], scratch);
    }
    try request(session, p.command(.status), r);
    if (r[2] != 0) return error.ProbeStatus;
    const crc = std.hash.Crc32.hash(image);
    if (crc != expected_crc) return error.DumpCrc;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(image, &digest, .{});
    try destination.save(image);
    return .{ .jedec = jedec, .encoded_key = encoded_key, .uid = uid, .crc32 = crc, .sha256 = digest, .run_app_error = null };
}

pub const NewFile = struct {
    path: []const u8,
    pub fn save(self: NewFile, image: []const u8) !void {
        const f = try @import("research_io.zig").File.createNew(self.path);
        defer f.close();
        try f.write(image);
        try f.flush();
    }
};
