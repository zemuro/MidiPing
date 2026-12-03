// SPDX-License-Identifier: MIT
// Original declarations from the documented ABI; no WinMM imports or loading.
pub const Handle = ?*anyopaque;
pub const MMRESULT = u32;
pub const Header = extern struct {
    lpData: ?[*]u8 align(1) = null,
    dwBufferLength: u32 align(1) = 0,
    dwBytesRecorded: u32 align(1) = 0,
    dwUser: usize align(1) = 0,
    dwFlags: u32 align(1) = 0,
    lpNext: ?*Header align(1) = null,
    reserved: usize align(1) = 0,
    dwOffset: u32 align(1) = 0,
    dwReserved: [8]usize align(1) = .{0} ** 8,
};
pub const Callback = *const fn (Handle, u32, usize, usize, usize) callconv(.winapi) void;
pub const HeaderFn = *const fn (Handle, *Header, u32) callconv(.winapi) MMRESULT;
pub const DeviceFn = *const fn (Handle) callconv(.winapi) MMRESULT;
pub const OpenFn = *const fn (*Handle, u32, usize, usize, u32) callconv(.winapi) MMRESULT;
pub const Api = struct { prepare: HeaderFn, add: HeaderFn, unprepare: HeaderFn, close: DeviceFn };
pub const ok = 0;
pub const unprepared = 64;
pub const still_playing = 65;
pub const long_data = 0x3c4;
pub const long_error = 0x3c6;

comptime {
    const wide = @sizeOf(usize) == 8;
    if (@sizeOf(Header) != (if (wide) @as(usize, 112) else 64) or @alignOf(Header) != 1)
        @compileError("MIDIHDR layout mismatch");
    if (@offsetOf(Header, "lpNext") != (if (wide) @as(usize, 28) else 20))
        @compileError("MIDIHDR packing mismatch");
    const fields = .{ "lpData", "dwBufferLength", "dwBytesRecorded", "dwUser", "dwFlags", "lpNext", "reserved", "dwOffset", "dwReserved" };
    const offsets = if (wide) [_]usize{ 0, 8, 12, 16, 24, 28, 36, 44, 48 } else [_]usize{ 0, 4, 8, 12, 16, 20, 24, 28, 32 };
    for (fields, offsets) |field, offset| {
        if (@offsetOf(Header, field) != offset) @compileError("MIDIHDR field offset mismatch");
    }
}
