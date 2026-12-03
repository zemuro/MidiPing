// SPDX-License-Identifier: MIT
// Offline FM-1 application overlay. No transport, erase or program operations.
const std = @import("std");
const p = @import("package.zig");
pub const flash_size = 0x100000;
pub const app_base = 0x4000;
pub const Sector = struct { address: usize, changed: bool };
pub const Plan = struct {
    expected: []u8,
    end: usize,
    app_area_end: usize,
    cfg_end: usize,
    overlay_end: usize,
    sector_end: usize,
    source_key: u16,
    installed_key: u16,
    sectors: [256]Sector = undefined,
    count: usize = 0,
    changed: usize = 0,
    usr_base: usize = 0,
    usr_overlay_end: usize = 0,
    usr_sector_end: usize = 0,
    usr_sectors: [32]Sector = undefined,
    usr_count: usize = 0,
    usr_changed: usize = 0,
    usr_data_replaced: bool = false,
    pub fn deinit(self: Plan, allocator: std.mem.Allocator) void {
        allocator.free(self.expected);
    }
    pub fn preservedTail(self: Plan) [2]usize {
        return .{ self.overlay_end, if (self.usr_count != 0) self.usr_base else flash_size };
    }
    pub fn preservedPostUsr(self: Plan) ?[2]usize {
        return if (self.usr_count != 0) .{ self.usr_sector_end, flash_size } else null;
    }
    pub fn verifyPreserved(self: Plan, installed: []const u8) !void {
        if (installed.len != flash_size or self.expected.len != flash_size) return error.ImageBounds;
        if (!std.mem.eql(u8, installed[0..app_base], self.expected[0..app_base])) return error.PreservedMismatch;
        const tail = self.preservedTail();
        if (tail[0] > tail[1] or tail[1] > flash_size) return error.ImageBounds;
        if (!std.mem.eql(u8, installed[tail[0]..tail[1]], self.expected[tail[0]..tail[1]])) return error.PreservedMismatch;
        if (self.preservedPostUsr()) |post| {
            if (post[0] > post[1] or post[1] > flash_size) return error.ImageBounds;
            if (!std.mem.eql(u8, installed[post[0]..post[1]], self.expected[post[0]..post[1]])) return error.PreservedMismatch;
        }
    }
};
pub fn named(r: []const u8, name: []const u8) bool {
    const end = std.mem.indexOfScalar(u8, r[16..32], 0) orelse 16;
    return std.mem.eql(u8, r[16..][0..end], name);
}
pub fn record(r: []const u8) !void {
    if (r.len != 32 or p.crc16(r[2..]) != p.read16(r)) return error.RecordCrc;
}
fn span(data: []const u8, offset: usize, size: usize) ![]const u8 {
    if (offset > data.len or size > data.len - offset) return error.ImageBounds;
    return data[offset..][0..size];
}
pub fn key(image: []const u8) !u16 {
    _ = try span(image, 0, app_base);
    var cfg = image[0x40..0x60].*;
    var app = image[0x60..0x80].*;
    p.scramble(&cfg, 0xffff);
    p.scramble(&app, 0xffff);
    try record(&cfg);
    try record(&app);
    if (!named(&cfg, "isd_config.ini") or !named(&app, "app_dir_head") or p.read32(app[4..]) != app_base) return error.UnsupportedLayout;
    const off = p.read32(cfg[4..]);
    const size = p.read32(cfg[8..]);
    if (size < 34 or off >= app_base or size > app_base - off) return error.ImageBounds;
    const bytes = try span(image, off, size);
    if (p.crc16(bytes[0..32]) != p.read16(bytes[32..])) return error.KeyCrc;
    var sum: u8 = 0;
    for (bytes[0..16]) |b| sum +%= b;
    const threshold: u8 = if (sum >= 0xe0) 0xaa else if (sum <= 0x10) 0x55 else sum;
    var result: u16 = 0;
    for (0..16) |i| if ((bytes[16 + i] ^ bytes[15 - i]) < threshold) {
        result |= @as(u16, 1) << @intCast(i);
    };
    return result;
}
/// Address term is relative to app_dir_head, NOT UFW/component/physical offset.
pub fn cipher(bytes: []u8, chip_key: u16) void {
    var at: usize = 0;
    while (at < bytes.len) : (at += 32) p.scramble(bytes[at..@min(at + 32, bytes.len)], chip_key ^ @as(u16, @truncate(at >> 2)));
}
pub fn validateImage(a: std.mem.Allocator, image: []const u8) !void {
    if (image.len != flash_size) return error.ImageBounds;
    const chip_key = try key(image);
    const area = try a.dupe(u8, image[app_base..]);
    defer a.free(area);
    cipher(area, chip_key);
    _ = try validateArea(area);
}
fn validateArea(area: []const u8) !usize {
    const head = try span(area, 0, 32);
    try record(head);
    if (!named(head, "app_area_head") or p.read32(head[4..]) != 0x02000120) return error.UnsupportedLayout;
    const end: usize = p.read32(head[8..]);
    if (end < 0x120 or end > area.len) return error.ImageBounds;
    if (p.crc16(area[32..end]) != p.read16(head[2..])) return error.AreaCrc;
    for ([_][]const u8{ "app.bin", "cfg_tool.bin" }, 1..) |name, i| {
        const r = area[i * 32 ..][0..32];
        try record(r);
        if (!named(r, name) or p.read32(r[4..]) < 0x120) return error.UnsupportedLayout;
        const data = try span(area[0..end], p.read32(r[4..]), p.read32(r[8..]));
        if (p.crc16(data) != p.read16(r[2..])) return error.ContentCrc;
    }
    for ([_][]const u8{ "VM", "PRCT", "BTIF", "USR" }, 3..) |name, i| {
        const r = area[i * 32 ..][0..32];
        try record(r);
        if (!named(r, name) or r[12] & 0x10 == 0) return error.UnsupportedLayout;
        const off: usize = p.read32(r[4..]);
        const n: usize = p.read32(r[8..]);
        if (off > flash_size or n > flash_size - off) return error.ImageBounds;
    }
    return end;
}
fn validateCfg(tail: []const u8, phys_tail: []const u8) !usize {
    if (std.mem.allEqual(u8, tail, 0xff) or std.mem.allEqual(u8, phys_tail, 0xff)) return 0;
    if (tail.len < 32) return error.ImageBounds;
    try record(tail[0..32]);
    if (!named(tail[0..32], "cfg") or (tail[12] & 0x03) != 3 or p.read32(tail[4..]) != 32) return error.UnsupportedLayout;
    const cfg_size: usize = p.read32(tail[8..]);
    if (cfg_size < 64 or cfg_size > tail.len) return error.ImageBounds;
    if (p.crc16(tail[32..cfg_size]) != p.read16(tail[2..])) return error.AreaCrc;
    const frec = tail[32..64];
    try record(frec);
    if (!named(frec, "eq_cfg_hw.bin") or (frec[12] & 0x03) != 2) return error.UnsupportedLayout;
    const f_off: usize = p.read32(frec[4..]);
    const f_size: usize = p.read32(frec[8..]);
    if (f_off < 64 or f_off > cfg_size or f_size > cfg_size - f_off) return error.ImageBounds;
    if (p.crc16(tail[f_off..][0..f_size]) != p.read16(frec[2..])) return error.ContentCrc;
    if (!std.mem.allEqual(u8, phys_tail[cfg_size..], 0xff)) return error.UnsupportedLayout;
    return cfg_size;
}
fn validateBt(app_bin: []const u8, bt_bin: ?[]const u8, usr_size: usize) !void {
    var count: usize = 0;
    var desc_len: usize = 0;
    var desc_crc: u32 = 0;
    var i: usize = 0;
    while (i + 12 <= app_bin.len) : (i += 1) {
        if (std.mem.eql(u8, app_bin[i..][0..4], "BWNT")) {
            const len: usize = p.read32(app_bin[i + 4 ..]);
            const crc = p.read32(app_bin[i + 8 ..]);
            if (len > 0 and usr_size > 32 and len < usr_size - 32 and crc != 0) {
                count += 1;
                desc_len = len;
                desc_crc = crc;
            }
        }
    }
    if (bt_bin == null) {
        if (count != 0) return error.MissingBtComponent;
        return;
    }
    if (count == 0) return error.BtDescriptorMissing;
    if (count > 1) return error.AmbiguousBtDescriptor;
    const bt = bt_bin.?;
    if (bt.len < 32 or !std.mem.eql(u8, bt[0..4], "JBT1") or !std.mem.allEqual(u8, bt[12..32], 0)) return error.BtHeader;
    const body_len: usize = p.read32(bt[4..8]);
    const body_crc = p.read32(bt[8..12]);
    if (body_len > bt.len - 32 or 32 + body_len != bt.len) return error.BtLength;
    if (std.hash.Crc32.hash(bt[32..]) != body_crc) return error.BtCrc;
    if (body_len != desc_len or body_crc != desc_crc) return error.BtMismatch;
}
pub fn fromPackage(allocator: std.mem.Allocator, snapshot: *const p.Snapshot, installed: []const u8) !Plan {
    const info = snapshot.info();
    if (info.profile != .community2 and info.profile != .community3_bt) return error.UnsupportedPackage;
    var flash_bin: ?[]const u8 = null;
    var bt_bin: ?[]const u8 = null;
    for (info.components[0..info.count]) |c| {
        const name = std.mem.sliceTo(&c.name, 0);
        if (c.kind == 0) {
            if (!std.mem.eql(u8, name, "flash.bin")) return error.UnsupportedPackage;
            flash_bin = snapshot.logical()[c.offset..][0..c.size];
        } else if (c.kind == 200) {
            if (!std.mem.eql(u8, name, "bt.bin")) return error.UnsupportedPackage;
            bt_bin = snapshot.logical()[c.offset..][0..c.size];
        }
    }
    if (flash_bin == null or (info.profile == .community3_bt and bt_bin == null)) return error.UnsupportedPackage;
    return buildWithBt(allocator, flash_bin.?, bt_bin, installed);
}
pub fn build(allocator: std.mem.Allocator, target: []const u8, installed: []const u8) !Plan {
    return buildWithBt(allocator, target, null, installed);
}
pub fn buildWithBt(allocator: std.mem.Allocator, target: []const u8, bt_bin: ?[]const u8, installed: []const u8) !Plan {
    if (installed.len != flash_size or target.len <= app_base or target.len > flash_size) return error.ImageBounds;
    const sk = try key(target);
    const ik = try key(installed);
    const source = try allocator.dupe(u8, target[app_base..]);
    defer allocator.free(source);
    const current = try allocator.dupe(u8, installed[app_base..]);
    defer allocator.free(current);
    cipher(source, sk);
    cipher(current, ik);
    const size = try validateArea(source);
    _ = try validateArea(current);
    // Initial scope: unchanged reserved-area layout, no data migration.
    if (!std.mem.eql(u8, source[0x60..0xe0], current[0x60..0xe0])) return error.LayoutChange;
    const vm_start: usize = p.read32(source[0x64..]);
    if (target.len > vm_start or vm_start > 0xe0000) return error.ProtectedOverlap;
    const cfg_size = try validateCfg(source[size..], target[app_base + size ..]);
    const usr_base: usize = p.read32(source[0xc4..]);
    const usr_size: usize = p.read32(source[0xc8..]);
    const app_bin = source[p.read32(source[0x24..])..][0..p.read32(source[0x28..])];
    try validateBt(app_bin, bt_bin, usr_size);
    const app_area_end = app_base + size;
    const cfg_end = app_area_end + cfg_size;
    const overlay_end = if (cfg_size != 0) target.len else app_area_end;
    const sector_end = (overlay_end + 4095) & ~@as(usize, 4095);
    if (sector_end > vm_start) return error.ProtectedOverlap;
    if (p.read32(source[0x84..]) != 0 or p.read32(source[0x88..]) != vm_start) return error.UnsupportedLayout;
    for ([_]usize{ 0x60, 0xa0, 0xc0 }) |offset| {
        const lo: usize = p.read32(source[offset + 4 ..]);
        const n: usize = p.read32(source[offset + 8 ..]);
        if (n != 0 and lo < sector_end and lo + n > app_base) return error.ProtectedOverlap;
    }
    if (bt_bin) |bt| {
        if (usr_base != 0xea000 or usr_size != 0x12000 or bt.len >= usr_size or
            vm_start > usr_base or sector_end > usr_base) return error.ProtectedOverlap;
        for ([_]usize{ 0x60, 0xa0 }) |offset| {
            const lo: usize = p.read32(source[offset + 4 ..]);
            const n: usize = p.read32(source[offset + 8 ..]);
            if (n != 0 and lo < usr_base + usr_size and lo + n > usr_base) return error.ProtectedOverlap;
        }
    }
    // Preserve installed boot, calibration/config, VM, staging, tail, and any post-component sector bytes.
    const expected = try allocator.dupe(u8, installed);
    errdefer allocator.free(expected);
    cipher(source[0 .. size + cfg_size], ik);
    @memcpy(expected[app_base..][0 .. size + cfg_size], source[0 .. size + cfg_size]);
    if (cfg_size != 0) @memset(expected[cfg_end..overlay_end], 0xff);
    var result: Plan = .{ .expected = expected, .end = overlay_end, .app_area_end = app_area_end, .cfg_end = cfg_end, .overlay_end = overlay_end, .sector_end = sector_end, .source_key = sk, .installed_key = ik };
    var at: usize = app_base;
    while (at < sector_end) : (at += 4096) {
        const changed = !std.mem.eql(u8, installed[at..][0..4096], expected[at..][0..4096]);
        result.sectors[result.count] = .{ .address = at, .changed = changed };
        result.count += 1;
        result.changed += @intFromBool(changed);
    }
    if (bt_bin) |bt| {
        const usr_overlay_end = usr_base + bt.len;
        const usr_sector_end = (usr_overlay_end + 4095) & ~@as(usize, 4095);
        @memcpy(expected[usr_base..][0..bt.len], bt);
        @memset(expected[usr_overlay_end..usr_sector_end], 0xff);
        result.usr_base = usr_base;
        result.usr_overlay_end = usr_overlay_end;
        result.usr_sector_end = usr_sector_end;
        var u_at: usize = usr_base;
        while (u_at < usr_sector_end) : (u_at += 4096) {
            const changed = !std.mem.eql(u8, installed[u_at..][0..4096], expected[u_at..][0..4096]);
            result.usr_sectors[result.usr_count] = .{ .address = u_at, .changed = changed };
            result.usr_count += 1;
            result.usr_changed += @intFromBool(changed);
        }
        result.usr_data_replaced = result.usr_changed != 0;
    }
    return result;
}
