// SPDX-License-Identifier: MIT
// Discover the recovery disk, then open its volume for SPTI.
const std = @import("std");
const io = @import("research_io.zig");
const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const disk = Guid{ .a = 0x53f56307, .b = 0xb6bf, .c = 0x11d0, .d = .{ 0x94, 0xf2, 0, 0xa0, 0xc9, 0x1e, 0xfb, 0x8b } };
const volume = Guid{ .a = 0x53f5630d, .b = disk.b, .c = disk.c, .d = disk.d };
const Key = extern struct { guid: Guid, pid: u32 };
const instance = Key{ .guid = .{ .a = 0x78c34fc8, .b = 0x104a, .c = 0x4aca, .d = .{ 0x9e, 0xa4, 0x52, 0x4d, 0x52, 0x99, 0x6e, 0x57 } }, .pid = 256 };
const pdo = Key{ .guid = .{ .a = 0xa45c254e, .b = 0xdf1c, .c = 0x4efd, .d = .{ 0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0 } }, .pid = 16 };
extern "cfgmgr32" fn CM_Get_DevNode_PropertyW(u32, *const Key, *u32, [*]u8, *u32, u32) callconv(.winapi) u32;
const Filter = extern struct {
    size: u32 = @sizeOf(Filter),
    flags: u32 = 0,
    kind: u32 = 0,
    reserved: u32 = 0,
    data: extern union { class: Guid, handle: usize, instance_id: [200]u16 } = .{ .class = disk },
};
extern "cfgmgr32" fn CM_Register_Notification(*const Filter, *anyopaque, *const fn (usize, *anyopaque, u32, *anyopaque, u32) callconv(.winapi) u32, *usize) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Unregister_Notification(usize) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Get_Device_Interface_List_SizeW(*u32, *const Guid, ?[*:0]const u16, u32) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Get_Device_Interface_ListW(*const Guid, ?[*:0]const u16, [*]u16, u32, u32) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Get_Device_Interface_PropertyW([*:0]const u16, *const Key, *u32, [*]u8, *u32, u32) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Locate_DevNodeW(*u32, [*:0]const u16, u32) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Get_Parent(*u32, u32, u32) callconv(.winapi) u32;
extern "cfgmgr32" fn CM_Get_Device_IDW(u32, [*]u16, u32, u32) callconv(.winapi) u32;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

fn instanceId(path: [:0]const u16, id: *[200]u16) ![:0]const u16 {
    var bytes: u32 = @sizeOf(@TypeOf(id.*));
    var prop: u32 = 0;
    if (CM_Get_Device_Interface_PropertyW(path.ptr, &instance, &prop, @ptrCast(id), &bytes, 0) != 0 or prop != 18 or bytes < 2 or bytes > 400 or bytes % 2 != 0 or id[bytes / 2 - 1] != 0) return error.DeviceInstance;
    return id[0 .. bytes / 2 - 1 :0];
}
fn diskNode(path: [:0]const u16) !u32 {
    var buf: [200]u16 = undefined;
    const id = try instanceId(path, &buf);
    var node: u32 = 0;
    if (CM_Locate_DevNodeW(&node, id.ptr, 0) != 0) return error.DeviceInstance;
    return node;
}

const RecoveryDisk = struct {
    pub fn matches(_: @This(), node: u32) !bool {
        return recoveryAncestor(node, NativeTree{});
    }
};
const NativeTree = struct {
    fn id(_: NativeTree, node: u32, buf: *[200]u16) ![]const u16 {
        if (CM_Get_Device_IDW(node, buf, buf.len, 0) != 0) return error.DeviceInstance;
        return std.mem.sliceTo(buf, 0);
    }
    fn parent(_: NativeTree, node: u32) !?u32 {
        var result: u32 = 0;
        const rc = CM_Get_Parent(&result, node, 0);
        if (rc == 0x0d) return null;
        if (rc != 0) return error.DeviceParent;
        return result;
    }
};
fn recoveryAncestor(start: u32, tree: anytype) !bool {
    var node = start;
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("USB\\VID_4C4A&PID_8057\\");
    var buf: [200]u16 = undefined;
    while (true) {
        const id = try tree.id(node, &buf);
        if (id.len >= prefix.len) {
            for (prefix, id[0..prefix.len]) |expected, actual| {
                if (actual > 127 or std.ascii.toUpper(@intCast(actual)) != expected) break;
            } else return true;
        }
        node = try tree.parent(node) orelse return false;
    }
}

test "disk ancestry checks complete recovery USB VID and PID" {
    const ids = std.unicode.utf8ToUtf16LeStringLiteral;
    const Tree = struct {
        usb: []const u16,
        fn id(self: @This(), node: u32, _: *[200]u16) ![]const u16 {
            return switch (node) {
                0 => ids("USBSTOR\\DISK"),
                1 => self.usb,
                else => ids("ROOT"),
            };
        }
        fn parent(_: @This(), node: u32) !?u32 {
            return if (node == 2) null else node + 1;
        }
    };
    try std.testing.expect(try recoveryAncestor(0, Tree{ .usb = ids("usb\\vid_4c4a&pid_8057\\instance") }));
    try std.testing.expect(!try recoveryAncestor(0, Tree{ .usb = ids("USB\\VID_4C4A&PID_80570\\other") }));
    try std.testing.expect(!try recoveryAncestor(0, Tree{ .usb = ids("USB\\VID_1209&PID_0001\\app") }));
}
fn belongs(disk_path: []const u8, volume_id: []const u8) bool {
    const prefix = "STORAGE\\VOLUME\\_??_";
    return std.mem.startsWith(u8, disk_path, "\\\\?\\") and
        std.ascii.startsWithIgnoreCase(volume_id, prefix) and
        std.ascii.eqlIgnoreCase(disk_path[4..], volume_id[prefix.len..]);
}
fn volumePath(a: std.mem.Allocator, device: []const u8) ![]u8 {
    const prefix = "\\Device\\HarddiskVolume";
    if (!std.ascii.startsWithIgnoreCase(device, prefix) or device.len == prefix.len) return error.VolumeName;
    for (device[prefix.len..]) |ch| if (!std.ascii.isDigit(ch)) return error.VolumeName;
    return std.fmt.allocPrint(a, "\\\\.\\{s}", .{device["\\Device\\".len..]});
}
test "whole WL82 disk instance matches only its own volume; SPTI opens volume PDO" {
    const path = "\\\\?\\USBSTOR#Disk&Ven_WL82&Prod_UBOOT1.00&Rev_1.00#6&2f8ddc63&0#{53f56307-b6bf-11d0-94f2-00a0c91efb8b}";
    const owner = "STORAGE\\VOLUME\\_??_USBSTOR#DISK&VEN_WL82&PROD_UBOOT1.00&REV_1.00#6&2F8DDC63&0#{53F56307-B6BF-11D0-94F2-00A0C91EFB8B}";
    try std.testing.expect(belongs(path, owner));
    try std.testing.expect(!belongs(path, owner ++ "1"));
    try std.testing.expect(!belongs(path, "STORAGE\\VOLUME\\{partition}"));
    const opened = try volumePath(std.testing.allocator, "\\Device\\HarddiskVolume28");
    defer std.testing.allocator.free(opened);
    try std.testing.expectEqualStrings("\\\\.\\HarddiskVolume28", opened);
    try std.testing.expectError(error.VolumeName, volumePath(std.testing.allocator, "\\Device\\HarddiskVolume28\\other"));
}
pub const Adapter = struct {
    event: io.Event,
    registration: usize,
    pub fn init() !Adapter {
        const event = try io.Event.init();
        errdefer event.close();
        var registration: usize = 0;
        var filter = std.mem.zeroes(Filter);
        filter.size = @sizeOf(Filter);
        filter.flags = 1; // All device interface classes: disks and volumes arrive separately.
        if (CM_Register_Notification(&filter, event.handle, changed, &registration) != 0) return error.NotificationRegistration;
        return .{ .event = event, .registration = registration };
    }
    fn changed(_: usize, ctx: *anyopaque, _: u32, _: *anyopaque, _: u32) callconv(.winapi) u32 {
        (io.Event{ .handle = ctx }).signal();
        return 0;
    }
    pub fn deinit(self: Adapter) void {
        if (CM_Unregister_Notification(self.registration) == 0) self.event.close();
    }
    pub fn enumerate(_: Adapter, a: std.mem.Allocator) ![]const []const u8 {
        return endpoints(a, null, RecoveryDisk{});
    }
    pub fn enumerateMatching(_: Adapter, a: std.mem.Allocator, filter: anytype) ![]const []const u8 {
        return endpoints(a, null, filter);
    }
    pub fn volumeFor(self: Adapter, a: std.mem.Allocator, disk_path: []const u8) ![]u8 {
        const deadline = self.nowMs() +| 15000;
        while (true) {
            var arena = std.heap.ArenaAllocator.init(a);
            defer arena.deinit();
            const volumes = try endpoints(arena.allocator(), disk_path, RecoveryDisk{});
            if (volumes.len == 1) return a.dupe(u8, volumes[0]);
            if (volumes.len > 1) return error.AmbiguousVolume;
            const now = self.nowMs();
            if (now >= deadline) return error.VolumeTimeout;
            self.waitChange(@intCast(deadline - now));
        }
    }
    fn endpoints(a: std.mem.Allocator, disk_path: ?[]const u8, filter: anytype) ![]const []const u8 {
        var results: std.ArrayList([]const u8) = .empty;
        const class = if (disk_path != null) &volume else &disk;
        while (true) {
            var n: u32 = 0;
            if (CM_Get_Device_Interface_List_SizeW(&n, class, null, 0) != 0 or n == 0) return error.DeviceList;
            const buf = try a.alloc(u16, n);
            defer a.free(buf);
            const rc = CM_Get_Device_Interface_ListW(class, null, buf.ptr, n, 0);
            if (rc == 0x1a) continue; // CR_BUFFER_SMALL during re-enumeration
            if (rc != 0) return error.DeviceList;
            var at: usize = 0;
            while (at < buf.len and buf[at] != 0) {
                const len = std.mem.indexOfScalar(u16, buf[at..], 0) orelse return error.DeviceList;
                const path = buf[at..][0..len :0];
                if (disk_path) |selected| {
                    var id_buf: [200]u16 = undefined;
                    const id = try instanceId(path, &id_buf);
                    if (belongs(selected, try std.unicode.utf16LeToUtf8Alloc(a, id))) {
                        var node: u32 = 0;
                        if (CM_Locate_DevNodeW(&node, id.ptr, 0) != 0) return error.DeviceInstance;
                        var name: [200]u16 = undefined;
                        var bytes: u32 = @sizeOf(@TypeOf(name));
                        var prop: u32 = 0;
                        if (CM_Get_DevNode_PropertyW(node, &pdo, &prop, @ptrCast(&name), &bytes, 0) != 0 or prop != 18 or bytes < 2 or bytes > 400 or bytes % 2 != 0 or name[bytes / 2 - 1] != 0) return error.VolumeName;
                        const device = try std.unicode.utf16LeToUtf8Alloc(a, name[0 .. bytes / 2 - 1]);
                        try results.append(a, try volumePath(a, device));
                    }
                } else if (try filter.matches(try diskNode(path))) try results.append(a, try std.unicode.utf16LeToUtf8Alloc(a, path));
                at += len + 1;
            }
            return results.items;
        }
    }
    pub fn sendRecovery(_: Adapter, output: u32) !u64 {
        return @import("midi_winmm.zig").sendRecovery(output);
    }
    pub fn nowMs(_: Adapter) u64 {
        return GetTickCount64();
    }
    pub fn waitChange(self: Adapter, ms: u32) void {
        _ = self.event.wait(ms);
    }
};
