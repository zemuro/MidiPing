// SPDX-License-Identifier: MIT
const std = @import("std");
pub const Event = union(enum) {
    none,
    message: []const u8,
    realtime: u8,
    fault: enum { missing_start, restarted, unexpected_status, overflow, truncated },
};

/// Framing independent of input buffer boundaries. Event storage is borrowed
/// until the next feed(). No clock, device or protocol command knowledge.
pub fn Parser(comptime capacity: usize) type {
    if (capacity < 2) @compileError("capacity must include F0 and F7");
    return struct {
        const Self = @This();
        bytes: [capacity]u8 = undefined,
        len: usize = 0,
        active: bool = false,
        pub fn reset(self: *Self) Event {
            const partial = self.active;
            self.active = false;
            self.len = 0;
            return if (partial) .{ .fault = .truncated } else .none;
        }
        pub fn feed(self: *Self, b: u8) Event {
            switch (b) {
                0xf8, 0xfa, 0xfb, 0xfc, 0xfe, 0xff => return .{ .realtime = b },
                else => {},
            }
            if (b == 0xf0) {
                const partial = self.active;
                self.active = true;
                self.len = 1;
                self.bytes[0] = b;
                return if (partial) .{ .fault = .restarted } else .none;
            }
            if (!self.active) return .{ .fault = .missing_start };
            if (b >= 0x80 and b != 0xf7) {
                self.active = false;
                self.len = 0;
                return .{ .fault = .unexpected_status };
            }
            if (self.len == capacity) {
                self.active = false;
                self.len = 0;
                return .{ .fault = .overflow };
            }
            self.bytes[self.len] = b;
            self.len += 1;
            if (b == 0xf7) {
                self.active = false;
                return .{ .message = self.bytes[0..self.len] };
            }
            return .none;
        }
    };
}

test "fragment framing and interleaved realtime" {
    var p: Parser(8) = .{};
    for ([_]u8{ 0xf0, 1 }) |b| try std.testing.expect(p.feed(b) == .none);
    try std.testing.expectEqual(@as(u8, 0xf8), p.feed(0xf8).realtime);
    try std.testing.expect(p.feed(2) == .none);
    try std.testing.expectEqualSlices(u8, &.{ 0xf0, 1, 2, 0xf7 }, p.feed(0xf7).message);
}
test "lost boundaries, replacement start, invalid status and capacity" {
    var p: Parser(3) = .{};
    try std.testing.expect(p.feed(1) == .fault);
    try std.testing.expect(p.feed(0xf7) == .fault);
    _ = p.feed(0xf0);
    try std.testing.expectEqual(.restarted, p.feed(0xf0).fault);
    try std.testing.expectEqual(.unexpected_status, p.feed(0xf9).fault);
    _ = p.feed(0xf0);
    _ = p.feed(1);
    try std.testing.expectEqualSlices(u8, &.{ 0xf0, 1, 0xf7 }, p.feed(0xf7).message);
    _ = p.feed(0xf0);
    _ = p.feed(1);
    _ = p.feed(2);
    try std.testing.expectEqual(.overflow, p.feed(0xf7).fault);
    _ = p.feed(0xf0);
    try std.testing.expectEqual(.truncated, p.reset().fault);
    try std.testing.expect(p.feed(0xf7) == .fault);
}
