// SPDX-License-Identifier: MIT
// Native Windows API only; deliberately not imported by offline tests.
const s = @import("recovery_windows_adapter.zig");
extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?*anyopaque) callconv(.winapi) usize;
extern "kernel32" fn CloseHandle(usize) callconv(.winapi) i32;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn DeviceIoControl(usize, u32, ?*anyopaque, u32, ?*anyopaque, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
extern "advapi32" fn GetTokenInformation(usize, u32, *u32, u32, *u32) callconv(.winapi) i32;
pub const Api = struct {
    trace: bool = false,
    last_error: u32 = 0,
    pub fn elevated(_: *Api) !bool {
        var value: u32 = 0;
        var size: u32 = 0;
        // Current process token pseudo-handle, TokenElevation.
        if (GetTokenInformation(~@as(usize, 3), 20, &value, 4, &size) == 0 or size != 4) return error.TokenQuery;
        return value != 0;
    }
    pub fn openAttributes(self: *Api, path: [:0]const u16) !usize {
        const h = CreateFileW(path.ptr, 0x80, 3, null, 3, 0, null);
        const failed = h == ~@as(usize, 0);
        self.last_error = if (failed) GetLastError() else 0;
        @import("std").debug.print("MCN CreateFile({f}, FILE_READ_ATTRIBUTES) win32={d}\n", .{ @import("std").unicode.fmtUtf16Le(path), self.last_error });
        if (failed) return error.McnOpen;
        return h;
    }
    pub fn mcn(self: *Api, h: usize, disable: bool) !void {
        var value: u8 = @intFromBool(disable);
        var returned: u32 = 0;
        const ok = DeviceIoControl(h, 0x2d0944, &value, 1, null, 0, &returned, null);
        self.last_error = if (ok == 0) GetLastError() else 0;
        @import("std").debug.print("MCN h={x} disable={} win32={d}\n", .{ h, disable, self.last_error });
        if (ok == 0) return error.McnControl;
    }
    extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
    extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
    extern "kernel32" fn GetSystemTimePreciseAsFileTime(*u64) callconv(.winapi) void;
    pub fn open(self: *Api, path: [:0]const u16) !usize {
        const h = CreateFileW(path.ptr, 0xc0000000, 3, null, 3, 0, null);
        if (h == ~@as(usize, 0)) {
            self.last_error = GetLastError();
            return error.OpenFailed;
        }
        return h;
    }
    pub fn close(_: *Api, h: usize) void {
        _ = CloseHandle(h);
    }
    pub fn lockVolume(self: *Api, h: usize) !void {
        var hz: i64 = 0;
        var start: i64 = 0;
        if (QueryPerformanceFrequency(&hz) == 0 or hz <= 0 or QueryPerformanceCounter(&start) == 0) return error.ClockFailed;
        const deadline = start + 5 * hz;
        var attempt: usize = 1;
        while (true) : (attempt += 1) {
            var now: i64 = 0;
            if (QueryPerformanceCounter(&now) == 0) return error.ClockFailed;
            if (now >= deadline) return error.VolumeLockTimeout;
            var returned: u32 = 0;
            const ok = DeviceIoControl(h, 0x90018, null, 0, null, 0, &returned, null);
            self.last_error = if (ok == 0) GetLastError() else 0;
            if (QueryPerformanceCounter(&now) == 0) return error.ClockFailed;
            const us = @divTrunc((now - start) * 1_000_000, hz);
            @import("std").debug.print("FSCTL_LOCK_VOLUME h={x} attempt={d} qpc={d} elapsed_us={d} ok={d} win32={d} returned={d}\n", .{ h, attempt, now, us, ok, self.last_error, returned });
            if (ok != 0) return;
            if (self.last_error != 5) return error.VolumeLockFailed;
            if (now >= deadline) return error.VolumeLockTimeout;
            Sleep(25);
        }
    }
    extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
    pub fn sleepMs(_: *Api, ms: u32) void {
        Sleep(ms);
    }
    pub fn alignment(self: *Api, h: usize) !usize {
        // STORAGE_PROPERTY_QUERY: StorageAdapterProperty, PropertyStandardQuery.
        var query = [_]u32{ 1, 0, 0 };
        var descriptor: [128]u8 align(8) = @splat(0);
        var returned: u32 = 0;
        if (DeviceIoControl(h, 0x2d1400, &query, @sizeOf(@TypeOf(query)), &descriptor, descriptor.len, &returned, null) == 0) {
            self.last_error = GetLastError();
            return error.AdapterQuery;
        }
        if (returned < 20) return error.AdapterQuery;
        const std = @import("std");
        const mask = std.mem.readInt(u32, descriptor[16..20], .little);
        if (mask == 0xffffffff or mask & (mask + 1) != 0) return error.AdapterQuery;
        return mask;
    }
    pub fn ioctl(self: *Api, h: usize, code: u32, p: *s.Packet) struct { win32: u32, returned: u32 } {
        const std = @import("std");
        const cdb = p.header.cdb;
        const timed_status = cdb[0] == 0xfc and cdb[1] == 0x46;
        const timeout_s = p.header.timeout_seconds;
        var returned: u32 = 0;
        var start: i64 = 0;
        if (self.trace or timed_status) _ = QueryPerformanceCounter(&start);
        const ok = DeviceIoControl(h, code, p, @sizeOf(s.Packet), p, @sizeOf(s.Packet), &returned, null);
        self.last_error = if (ok == 0) GetLastError() else 0;
        if (self.trace or timed_status) {
            var end: i64 = 0;
            var utc: u64 = 0;
            var anchor: i64 = 0;
            var hz: i64 = 0;
            _ = QueryPerformanceCounter(&end);
            GetSystemTimePreciseAsFileTime(&utc);
            _ = QueryPerformanceCounter(&anchor);
            _ = QueryPerformanceFrequency(&hz);
            std.debug.print("h={x} cdb={x} qpc={d}..{d} anchor_qpc={d} utc_filetime={d} hz={d} ok={d} win32={d} returned={d}", .{ h, &cdb, start, end, anchor, utc, hz, ok, self.last_error, returned });
            if (timed_status and hz > 0) std.debug.print(" duration_us={d} timeout_s={d}", .{ @divTrunc((end - start) * 1_000_000, hz), timeout_s });
            if (ok != 0 and returned >= @sizeOf(s.Header)) std.debug.print(" scsi={d} transferred={d}", .{ p.header.status, p.header.transfer_length });
            std.debug.print("\n", .{});
        }
        if (self.last_error != 0) {
            std.debug.print("SPTI CDB {x:0>2} {x:0>2}: Win32 {d}, lpBytesReturned={d}", .{ cdb[0], cdb[1], self.last_error, returned });
            if (cdb[0] == 0xfb and cdb[1] == 0x06)
                std.debug.print(", RAM address=0x{x:0>8}, length={d}", .{ std.mem.readInt(u32, cdb[2..6], .big), std.mem.readInt(u16, cdb[6..8], .big) });
            std.debug.print("\n", .{});
        }
        return .{ .win32 = self.last_error, .returned = returned };
    }
};
pub const Backend = s.Session(Api);
pub const Connection = @import("recovery_windows_connection.zig").Connection(Api);
pub const Session = @import("recovery_scsi.zig").Session(Backend);
// Compile-only entry point: never opens a device.
export fn recovery_compile_check(api: *Api, path: [*:0]const u16, data: [*]u8) void {
    const std = @import("std");
    var backend = Backend.open(api, std.mem.span(path)) catch return;
    var session = Session.init(&backend);
    defer session.close();
    session.execute(@splat(0), .in, data[0..16], 5) catch {};
}
