// SPDX-License-Identifier: MIT
const std = @import("std");
pub const max_file = 16 * 1024 * 1024;
pub const Format = enum { raw_ufw, fwsc20 };
pub const Profile = enum { community2, community3_bt, vendor8 };
pub const Component = struct {
    kind: u16,
    index: u16,
    crc: u16,
    offset: usize,
    size: usize,
    allocated: usize,
    name: [16]u8,
    decoded_entry: [80]u8,
    stored_hash: [32]u8,
};
pub const Info = struct {
    format: Format = .raw_ufw,
    profile: Profile,
    raw_hash: [32]u8 = undefined,
    logical_hash: [32]u8 = undefined,
    raw_size: usize = 0,
    logical_size: usize = 0,
    product: [20]u8 = .{0} ** 20,
    product_len: usize = 0,
    markers: [20]u8 = .{0} ** 20,
    header: [64]u8,
    components: [32]Component = std.mem.zeroes([32]Component),
    count: usize,
};
const Owned = struct { allocator: std.mem.Allocator, raw: []u8, logical: []u8, info: Info };

/// Opaque owner: callers receive only const slices and metadata copies.
/// Lifetime must outlive the core; destroy once, after all borrowed slices.
pub const Snapshot = opaque {
    fn owned(self: *const Snapshot) *const Owned {
        return @ptrCast(@alignCast(self));
    }
    pub fn info(self: *const Snapshot) Info {
        return self.owned().info;
    }
    pub fn logical(self: *const Snapshot) []const u8 {
        return self.owned().logical;
    }
    pub fn raw(self: *const Snapshot) []const u8 {
        return self.owned().raw;
    }
    pub fn destroy(self: *Snapshot) void {
        const o: *Owned = @ptrCast(@alignCast(self));
        const allocator = o.allocator;
        allocator.free(o.raw);
        allocator.free(o.logical);
        allocator.destroy(o);
    }
};
pub fn crc16(bytes: []const u8) u16 {
    var crc: u16 = 0;
    for (bytes) |b| {
        crc ^= @as(u16, b) << 8;
        for (0..8) |_| crc = (crc << 1) ^ (if (crc & 0x8000 != 0) @as(u16, 0x1021) else 0);
    }
    return crc;
}
pub fn scramble(bytes: []u8, initial: u16) void {
    var key = initial;
    for (bytes) |*b| {
        b.* ^= @truncate(key);
        key = (key << 1) ^ (if (key & 0x8000 != 0) @as(u16, 0x1021) else 0);
    }
}
pub fn read16(b: []const u8) u16 {
    return std.mem.readInt(u16, b[0..2], .little);
}
pub fn read32(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .little);
}
pub fn put16(b: []u8, v: u16) void {
    std.mem.writeInt(u16, b[0..2], v, .little);
}
pub fn put32(b: []u8, v: u32) void {
    std.mem.writeInt(u32, b[0..4], v, .little);
}
fn hash(b: []const u8) [32]u8 {
    var h: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(b, &h, .{});
    return h;
}
fn boundedText(b: []const u8) ![]const u8 {
    const end = std.mem.indexOfScalar(u8, b, 0) orelse b.len;
    for (b[0..end]) |v| if (v < 0x20 or v > 0x7e) return error.BadText;
    for (b[end..]) |v| if (v != 0) return error.BadText;
    return b[0..end];
}

/// Validate only the directory envelope. It does not establish component integrity.
pub fn tableHeader(logical: []const u8) ![64]u8 {
    if (logical.len < 64) return error.Truncated;
    var header: [64]u8 = logical[0..64].*;
    scramble(&header, 0xffff);
    if (read16(&header) != crc16(header[2..])) return error.HeaderCrc;
    if (read32(header[4..]) != logical.len) return error.Length;
    const count: usize = read16(header[8..]);
    if (count == 0 or count > 32 or read16(header[10..]) != 4 or read32(header[12..]) != 0x200) return error.HeaderShape;
    const table_end = 64 + 80 * count;
    if (table_end > logical.len) return error.Truncated;
    if (read16(header[2..]) != crc16(logical[64..table_end])) return error.TableCrc;
    return header;
}
fn validate(logical: []const u8) !Info {
    const header = try tableHeader(logical);
    if (!std.mem.eql(u8, try boundedText(header[16..]), "AC791N")) return error.UnsupportedChip;
    const count: usize = read16(header[8..]);
    const table_end = 64 + 80 * count;
    var info: Info = .{ .header = header, .count = count, .profile = if (count == 2) .community2 else if (count == 3) .community3_bt else if (count == 8) .vendor8 else return error.UnsupportedProfile };
    for (0..count) |i| {
        var entry: [80]u8 = logical[64 + i * 80 ..][0..80].*;
        scramble(&entry, 0xffff);
        const size: usize = read32(entry[12..]);
        const allocated: usize = read32(entry[16..]);
        const offset: usize = read32(entry[8..]);
        if (offset < table_end or offset > logical.len or size > logical.len - offset) return error.Bounds;
        if (allocated != (size + 31) & ~@as(usize, 31)) return error.Allocation;
        const name = try boundedText(entry[64..]);
        if (name.len == 0) return error.BadText;
        const kind = read16(&entry);
        if (info.profile == .community2) {
            if (kind != 0 and kind != 100) return error.UnsupportedType;
        } else if (info.profile == .community3_bt) {
            if (kind != 0 and kind != 100 and kind != 200) return error.UnsupportedType;
        } else switch (kind) {
            0, 2, 50, 52, 100, 251, 161, 255 => {},
            else => return error.UnsupportedType,
        }
        // carrier.dat is the diagnostic common carrier, not an installable image.
        if (kind == 0 and !std.mem.eql(u8, name, "flash.bin") and !std.mem.eql(u8, name, "carrier.dat")) return error.ComponentName;
        if (kind == 100 and !std.mem.eql(u8, name, "ota.bin")) return error.ComponentName;
        if (kind == 200 and !std.mem.eql(u8, name, "bt.bin")) return error.ComponentName;
        if ((kind == 0 or kind == 100 or kind == 200) and size == 0) return error.EmptyRequiredComponent;
        if (kind == 2 and size != 0) return error.ComponentShape;
        for (info.components[0..i]) |prior| {
            if (prior.index == read16(entry[2..]) or prior.kind == kind or std.mem.eql(u8, &prior.name, entry[64..])) return error.DuplicateComponent;
            // Allocated extents, not just stored payload, must not overlap.
            if (allocated != 0 and prior.allocated != 0 and offset < prior.offset + prior.allocated and prior.offset < offset + allocated) return error.Overlap;
        }
        if (allocated > logical.len - offset) {
            if ((info.profile != .community2 and info.profile != .community3_bt) or offset + size != logical.len) return error.Padding;
        }
        const stored = logical[offset .. offset + size];
        var crc: u16 = 0;
        const encrypted = info.profile == .vendor8 and kind != 0 and kind != 2 and kind != 100 and kind != 255;
        if (encrypted) {
            // Validate in bounded stack blocks; wire bytes remain scrambled.
            var at: usize = 0;
            while (at < allocated) : (at += 32) {
                var block: [32]u8 = logical[offset + at ..][0..32].*;
                scramble(&block, 0x980f ^ @as(u16, @truncate((offset + at) >> 2)));
                for (block, 0..) |v, j| {
                    if (at + j < size) {
                        crc ^= @as(u16, v) << 8;
                        for (0..8) |_| crc = (crc << 1) ^ (if (crc & 0x8000 != 0) @as(u16, 0x1021) else 0);
                    } else if (v != 0xff) return error.Padding;
                }
            }
        } else crc = crc16(stored);
        if (crc != read16(entry[4..])) return error.ComponentCrc;
        info.components[i] = .{ .kind = kind, .index = read16(entry[2..]), .crc = crc, .offset = offset, .size = size, .allocated = allocated, .name = entry[64..80].*, .decoded_entry = entry, .stored_hash = hash(stored) };
    }
    return info;
}

pub const Wrapper = struct { logical: []u8, product: [20]u8, markers: [20]u8, used: usize };
pub fn unwrap(allocator: std.mem.Allocator, raw: []const u8) !?Wrapper {
    if (raw.len < 960) return null;
    var product = [_]u8{0} ** 20;
    var markers: [20]u8 = undefined;
    var used: usize = 0;
    var ended = false;
    for (0..20) |i| {
        const m = raw[i * 48 + 47];
        markers[i] = m;
        if (m == 0x7d) {
            ended = true;
            continue;
        }
        const ch = m -% @as(u8, @intCast(i + 1));
        if (ended or ch < 0x20 or ch > 0x7e) return null;
        product[used] = ch;
        used += 1;
    }
    const logical = try allocator.alloc(u8, raw.len - 20);
    for (0..20) |i| @memcpy(logical[i * 47 ..][0..47], raw[i * 48 ..][0..47]);
    @memcpy(logical[940..], raw[960..]);
    return .{ .logical = logical, .product = product, .markers = markers, .used = used };
}

/// Exactly one supported interpretation is required. Failures do not authorize
/// writing; unknown layouts return an inspection error, never a guessed layout.
pub fn parse(allocator: std.mem.Allocator, source: []const u8) !*Snapshot {
    if (source.len > max_file) return error.FileTooLarge;
    const raw = try allocator.dupe(u8, source);
    errdefer allocator.free(raw);
    const raw_info: ?Info = validate(raw) catch null;
    var wrapped = try unwrap(allocator, raw);
    defer if (wrapped) |w| allocator.free(w.logical);
    var wrapper_info: ?Info = null;
    if (wrapped) |w| {
        wrapper_info = validate(w.logical) catch null;
        if (wrapper_info) |*info| {
            info.format = .fwsc20;
            info.product = w.product;
            info.product_len = w.used;
            info.markers = w.markers;
        }
    }
    _ = try chooseFormat(raw_info != null, wrapper_info != null);
    const logical = if (wrapper_info != null) blk: {
        const b = wrapped.?.logical;
        wrapped = null;
        break :blk b;
    } else try allocator.dupe(u8, raw);
    errdefer allocator.free(logical);
    var info = wrapper_info orelse raw_info.?;
    info.raw_hash = hash(raw);
    info.logical_hash = hash(logical);
    info.raw_size = raw.len;
    info.logical_size = logical.len;
    const owned = try allocator.create(Owned);
    owned.* = .{ .allocator = allocator, .raw = raw, .logical = logical, .info = info };
    return @ptrCast(owned);
}

fn chooseFormat(raw_valid: bool, wrapped_valid: bool) !Format {
    if (raw_valid and wrapped_valid) return error.AmbiguousFormat;
    if (!raw_valid and !wrapped_valid) return error.InvalidPackage;
    return if (raw_valid) .raw_ufw else .fwsc20;
}
test "candidate selection never prefers an ambiguous interpretation" {
    try std.testing.expectError(error.AmbiguousFormat, chooseFormat(true, true));
    try std.testing.expectError(error.InvalidPackage, chooseFormat(false, false));
    try std.testing.expectEqual(.raw_ufw, try chooseFormat(true, false));
    try std.testing.expectEqual(.fwsc20, try chooseFormat(false, true));
}
