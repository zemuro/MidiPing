// SPDX-License-Identifier: MIT
const std = @import("std");
const adapter = @import("recovery_windows_adapter.zig");
const scsi = @import("recovery_scsi.zig");
const mcn = @import("recovery_mcn.zig");

pub const McnTrial = struct { mode: mcn.Mode, disk: []const u8 };

pub const Options = struct {
    trace: bool = false,
    target_id: u8 = 0,
    lock_volume: bool = false,
    retry_flash_reads: bool = false,
    trial: ?McnTrial = null,
};

pub fn Connection(comptime Api: type) type {
    const Backend = adapter.Session(Api);
    return struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        api: Api,
        path: [:0]u16,
        backend: Backend,
        session: scsi.Session(Backend),
        guard: mcn.Guard(Api),
        storage: []u8,
        buffer: []u8,

        // Initialize in place: the session and guard borrow other fields of self.
        pub fn open(self: *Self, a: std.mem.Allocator, device: []const u8, size: usize, options: Options) !void {
            self.allocator = a;
            self.api = .{ .trace = options.trace or options.trial != null };
            self.path = try std.unicode.utf8ToUtf16LeAllocZ(a, device);
            errdefer a.free(self.path);
            self.backend = Backend.open(&self.api, self.path) catch |err| {
                std.debug.print("Recovery open failed for {s}: {s} (Win32 {d})\n", .{ device, @errorName(err), self.api.last_error });
                return err;
            };
            self.session = scsi.Session(Backend).init(&self.backend);
            errdefer self.session.close();
            self.backend.target_id = options.target_id;
            self.backend.retry_flash_reads = options.retry_flash_reads and options.trial == null;
            self.guard = .{ .api = &self.api };
            errdefer self.finishOrLog();
            if (options.trial) |trial| {
                const disk = try std.unicode.utf8ToUtf16LeAllocZ(a, trial.disk);
                defer a.free(disk);
                self.guard = try mcn.Guard(Api).start(&self.api, self.path, disk, trial.mode);
            }
            if (options.lock_volume) try self.api.lockVolume(self.backend.handle.?);
            const mask = self.backend.alignment_mask;
            self.storage = try a.alloc(u8, try std.math.add(usize, size, mask));
            const offset = (0 -% @intFromPtr(self.storage.ptr)) & mask;
            self.buffer = self.storage[offset..][0..size];
        }

        pub fn finish(self: *Self) !void {
            try self.guard.finish();
        }

        fn finishOrLog(self: *Self) void {
            self.finish() catch |err| std.debug.print("MCN cleanup failed: {s}\n", .{@errorName(err)});
        }

        pub fn close(self: *Self) void {
            self.allocator.free(self.storage);
            self.finishOrLog();
            self.session.close();
            self.allocator.free(self.path);
        }

        // Used only by the unlocked diagnostic read-back experiment.
        pub fn reopenForReadback(self: *Self) !void {
            const target = self.backend.target_id;
            self.session.close();
            self.backend = try Backend.open(&self.api, self.path);
            self.backend.target_id = target;
            self.session = scsi.Session(Backend).init(&self.backend);
        }
    };
}

pub fn isGeneralFailure(err: anyerror, detail: scsi.NativeError) bool {
    return err == error.SystemIo and detail.domain == .win32 and detail.code == 31;
}

pub fn isRunAppTimeout(err: anyerror, detail: scsi.NativeError) bool {
    return err == error.Timeout and detail.domain == .win32 and detail.code == 121;
}
