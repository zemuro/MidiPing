// SPDX-License-Identifier: MIT
// Synchronous file IO belongs to the main/logger threads, never WinMM callbacks.
const std = @import("std");
const Handle = *anyopaque;
extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
pub fn qpcNow() u64 {
    var value: i64 = 0;
    if (QueryPerformanceCounter(&value) == 0 or value < 0) @panic("QPC failed");
    return @intCast(value);
}
pub fn qpcFrequency() !u64 {
    var value: i64 = 0;
    if (QueryPerformanceFrequency(&value) == 0 or value <= 0) return error.QpcFrequency;
    return @intCast(value);
}
extern "kernel32" fn CreateWaitableTimerExW(?*anyopaque, ?[*:0]const u16, u32, u32) callconv(.winapi) ?Handle;
extern "kernel32" fn SetWaitableTimer(Handle, *const i64, i32, ?*anyopaque, ?*anyopaque, i32) callconv(.winapi) i32;
extern "kernel32" fn CancelWaitableTimer(Handle) callconv(.winapi) i32;
extern "kernel32" fn WaitForMultipleObjects(u32, [*]const Handle, i32, u32) callconv(.winapi) u32;
pub const QueryTimer = struct {
    handle: Handle,
    pub fn init() !QueryTimer {
        // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION; TIMER_MODIFY_STATE | SYNCHRONIZE.
        return .{ .handle = CreateWaitableTimerExW(null, null, 2, 0x00100002) orelse return error.QueryTimerCreate };
    }
    pub fn close(self: QueryTimer) void {
        _ = CloseHandle(self.handle);
    }
    pub fn wait(self: QueryTimer, event: Event, remaining_100ns: u64, timeout_ms: u32) bool {
        if (remaining_100ns == 0 or timeout_ms == 0) return event.wait(0);
        const due: i64 = -@as(i64, @intCast(@min(remaining_100ns, std.math.maxInt(i64))));
        if (SetWaitableTimer(self.handle, &due, 0, null, null, 0) == 0) @panic("query timer arm failed");
        const handles = [_]Handle{ event.handle, self.handle };
        const result = WaitForMultipleObjects(2, &handles, 0, timeout_ms);
        _ = CancelWaitableTimer(self.handle);
        if (result != 0 and result != 1 and result != 258) @panic("query timer wait failed");
        return result == 0;
    }
};
extern "kernel32" fn CreateEventW(?*anyopaque, i32, i32, ?[*:0]const u16) callconv(.winapi) ?Handle;
extern "kernel32" fn SetEvent(Handle) callconv(.winapi) i32;
extern "kernel32" fn WaitForSingleObject(Handle, u32) callconv(.winapi) u32;
pub const Event = struct {
    handle: Handle,
    pub fn init() !Event {
        return .{ .handle = CreateEventW(null, 0, 0, null) orelse return error.EventCreate };
    }
    pub fn signal(self: Event) void {
        if (SetEvent(self.handle) == 0) @panic("SetEvent failed");
    }
    pub fn wait(self: Event, timeout_ms: u32) bool {
        const result = WaitForSingleObject(self.handle, timeout_ms);
        if (result != 0 and result != 258) @panic("event wait failed");
        return result == 0;
    }
    pub fn close(self: Event) void {
        _ = CloseHandle(self.handle);
    }
};
extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?Handle) callconv(.winapi) Handle;
extern "kernel32" fn ReadFile(Handle, [*]u8, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn WriteFile(Handle, [*]const u8, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GetFileSizeEx(Handle, *i64) callconv(.winapi) i32;
extern "kernel32" fn FlushFileBuffers(Handle) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(Handle) callconv(.winapi) i32;
extern "kernel32" fn CreateMutexW(?*anyopaque, i32, [*:0]const u16) callconv(.winapi) ?Handle;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "kernel32" fn GetTempPathW(u32, [*]u16) callconv(.winapi) u32;
pub fn tempPath(basename: []const u8) ![]u8 {
    var buffer: [32768]u16 = undefined;
    const len = GetTempPathW(buffer.len, &buffer);
    if (len == 0 or len >= buffer.len) return error.TempPath;
    const a = std.heap.page_allocator;
    const path = try std.unicode.utf16LeToUtf8Alloc(a, buffer[0..len]);
    defer a.free(path);
    return std.fmt.allocPrint(a, "{s}{s}", .{ path, basename });
}
pub extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
pub extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
pub extern "kernel32" fn ExitProcess(u32) callconv(.winapi) noreturn;
extern "bcrypt" fn BCryptGenRandom(?*anyopaque, [*]u8, u32, u32) callconv(.winapi) i32;
pub fn nonce() ![16]u8 {
    var bytes: [16]u8 = undefined;
    if (BCryptGenRandom(null, &bytes, bytes.len, 2) != 0) return error.Random;
    return bytes;
}
pub fn lockProcess() !void {
    const name = std.unicode.utf8ToUtf16LeStringLiteral("Local\\FeribotResearchSingleSessionV1");
    const handle = CreateMutexW(null, 1, name) orelse return error.ProcessLock;
    if (GetLastError() == 183) {
        _ = CloseHandle(handle);
        return error.AnotherResearchProcess;
    }
    // Hold until process exit, including stalled cleanup. No interprocess rebind.
}
pub const File = struct {
    handle: Handle,
    fn open(path: []const u8, writing: bool) !File {
        const a = std.heap.page_allocator;
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
        defer a.free(wide);
        const handle = CreateFileW(wide, if (writing) 0x40000000 else 0x80000000, 1, null, if (writing) 1 else 3, 0x80, null);
        if (@intFromPtr(handle) == std.math.maxInt(usize)) return error.FileOpen;
        return .{ .handle = handle };
    }
    pub fn createNew(path: []const u8) !File {
        return open(path, true);
    }
    pub fn close(self: File) void {
        _ = CloseHandle(self.handle);
    }
    pub fn flush(self: File) !void {
        if (FlushFileBuffers(self.handle) == 0) return error.FileFlush;
    }
    pub fn write(self: File, bytes: []const u8) !void {
        var at: usize = 0;
        while (at < bytes.len) {
            var count: u32 = 0;
            if (WriteFile(self.handle, bytes[at..].ptr, @intCast(@min(bytes.len - at, 65536)), &count, null) == 0 or count == 0) return error.FileWrite;
            at += count;
        }
    }
    pub fn json(self: File, value: anytype) !void {
        const a = std.heap.page_allocator;
        const encoded = try std.json.Stringify.valueAlloc(a, value, .{});
        defer a.free(encoded);
        try self.write(encoded);
        try self.write("\n");
    }
};
pub fn readPackage(path: []const u8) ![]u8 {
    const f = try File.open(path, false);
    defer f.close();
    var size: i64 = 0;
    if (GetFileSizeEx(f.handle, &size) == 0 or size <= 0 or size > @import("package.zig").max_file) return error.FileSize;
    const bytes = try std.heap.page_allocator.alloc(u8, @intCast(size));
    errdefer std.heap.page_allocator.free(bytes);
    var at: usize = 0;
    while (at < bytes.len) {
        var count: u32 = 0;
        if (ReadFile(f.handle, bytes[at..].ptr, @intCast(@min(bytes.len - at, 65536)), &count, null) == 0 or count == 0) return error.FileRead;
        at += count;
    }
    return bytes;
}
