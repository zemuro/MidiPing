// SPDX-License-Identifier: MIT
pub const Direction = enum { input, output };
pub const Port = struct { index: u32, name: []const u8 };
pub const Selection = struct { input: u32, output: u32 };

pub fn select(inputs: usize, outputs: usize, input: ?u32, output: ?u32) !Selection {
    const i = input orelse return error.ExplicitPairRequired;
    const j = output orelse return error.ExplicitPairRequired;
    if (i >= inputs or j >= outputs) return error.PortMissing;
    return .{ .input = i, .output = j };
}
