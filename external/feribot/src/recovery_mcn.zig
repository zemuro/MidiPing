// SPDX-License-Identifier: MIT
const std = @import("std");
pub const Mode = enum { control, disabled, disk_control, disk_disabled };

pub fn Guard(comptime Api: type) type {
    return struct {
        api: *Api,
        handle: ?usize = null,
        disabled: bool = false,

        pub fn start(api: *Api, volume: [:0]const u16, disk: [:0]const u16, mode: Mode) !@This() {
            var g = @This(){ .api = api };
            errdefer g.finish() catch {};
            const force_disk = mode == .disk_control or mode == .disk_disabled;
            std.debug.print("MCN arm={s} elevated={}\n", .{ @tagName(mode), try api.elevated() });
            g.handle = try api.openAttributes(if (force_disk) disk else volume);
            if (mode == .disabled or mode == .disk_disabled) {
                api.mcn(g.handle.?, true) catch |err| {
                    if (force_disk or api.last_error != 1) return err;
                    api.close(g.handle.?);
                    g.handle = null;
                    std.debug.print("MCN volume IOCTL unsupported; using matched disk (compare with disk_control).\n", .{});
                    g.handle = try api.openAttributes(disk);
                    try api.mcn(g.handle.?, true);
                };
                g.disabled = true;
            }
            return g;
        }
        pub fn finish(g: *@This()) !void {
            const h = g.handle orelse return;
            defer {
                g.api.close(h);
                g.handle = null;
            }
            if (g.disabled) try g.api.mcn(h, false);
        }
    };
}
