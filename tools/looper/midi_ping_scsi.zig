// SPDX-License-Identifier: MIT
const std = @import("std");
const f = @import("feribot");
const a = std.heap.page_allocator;
const Connection = f.recovery.Connection;
extern const wl82_ro1_loader: [3444]u8;

fn operationError(connection: *Connection, err: anyerror) u32 {
    const native = connection.session.last_result.native_error;
    if (native.domain == .win32 and native.code != 0) return @intCast(native.code);
    return switch (err) {
        error.UnexpectedRom, error.ProbeIdentity, error.ProbeEntry => 1200,
        error.UnsupportedCapacity => 50,
        error.DumpCrc, error.ReadMismatch, error.RamReadback => 23,
        else => winError(err),
    };
}

export fn midi_wl82_launch(connection: *Connection) u32 {
    f.recovery_launch.launch(&connection.session, connection.buffer, &wl82_ro1_loader) catch |err| return operationError(connection, err);
    return 0;
}

const SnapshotPass = struct {
    snapshot: []u8,
    compare: bool,
    pub fn save(self: @This(), image: []const u8) !void {
        if (image.len != self.snapshot.len) return error.UnsupportedCapacity;
        if (self.compare) {
            if (!std.mem.eql(u8, image, self.snapshot)) return error.ReadMismatch;
        } else @memcpy(self.snapshot, image);
    }
};

const Progress = *const fn (*anyopaque, u32, u32) callconv(.c) void;
const Reading = struct {
    connection: *Connection,
    notify: Progress,
    context: *anyopaque,
    pass: u32,
    last_percent: u32 = 0,

    pub fn execute(self: *@This(), cmd: [16]u8, dir: @import("feribot").Direction, buffer: []u8, timeout: u32) !void {
        try self.connection.session.execute(cmd, dir, buffer, timeout);
        if (cmd[0] == 0xfd and cmd[1] == 5) {
            const end = std.mem.readInt(u32, cmd[2..6], .big) + @as(u32, @intCast(buffer.len));
            const percent = end * 100 / f.recovery_dump.capacity;
            if (percent != self.last_percent) self.notify(self.context, self.pass, percent);
            self.last_percent = percent;
        }
    }
};

export fn midi_wl82_read(connection: *Connection, bytes: [*]u8, size: u32, compare: c_int, id: *u32, notify: Progress, context: *anyopaque) u32 {
    if (size != f.recovery_dump.capacity) return 50;
    const dest = SnapshotPass{ .snapshot = bytes[0..size], .compare = compare != 0 };
    var reader = Reading{ .connection = connection, .notify = notify, .context = context, .pass = if (compare != 0) 2 else 1 };
    const result = f.recovery_dump.readVerified(a, &reader, connection.buffer[0..f.recovery_dump.block], dest, "MFLRRO1") catch |err| return operationError(connection, err);
    if (compare != 0 and id.* != result.jedec) return 23;
    id.* = result.jedec;
    return 0;
}
extern fn midi_match_disk(*anyopaque, u32) c_int;
extern fn midi_verify_output() callconv(.c) c_int;

export fn midi_send_recovery(output: u32) u32 {
    _ = f.midi.sendRecoveryChecked(output, midi_verify_output) catch |err| return switch (err) {
        error.PortChanged, error.OutputPort => 2, // MMSYSERR_BADDEVICEID
        else => 1,
    };
    return 0;
}

const Filter = struct {
    context: *anyopaque,
    pub fn matches(self: @This(), node: u32) !bool {
        return midi_match_disk(self.context, node) != 0;
    }
};

fn diskPath(adapter: f.discovery.Adapter, alloc: std.mem.Allocator, filter: Filter, wait: bool) ![]u8 {
    const deadline = adapter.nowMs() + 15000;
    while (true) {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const disks = try adapter.enumerateMatching(arena.allocator(), filter);
        if (disks.len > 1) return error.AmbiguousDisk;
        if (disks.len == 1) return alloc.dupe(u8, disks[0]);
        const now = adapter.nowMs();
        if (!wait or now >= deadline) return error.DiskNotFound;
        adapter.waitChange(@intCast(deadline - now));
    }
}

fn winError(err: anyerror) u32 {
    return switch (err) {
        error.AmbiguousVolume, error.AmbiguousDisk => 52,
        error.DiskNotFound => 1168,
        error.Timeout, error.VolumeLockTimeout, error.VolumeTimeout => 1460,
        error.OutOfMemory => 14,
        error.Detached => 1167,
        else => 1117,
    };
}

export fn midi_find_disk(context: *anyopaque) u32 {
    const adapter = f.discovery.Adapter.init() catch |err| return winError(err);
    defer adapter.deinit();
    const path = diskPath(adapter, a, .{ .context = context }, false) catch |err| return winError(err);
    a.free(path);
    return 0;
}

export fn midi_scsi_open(context: *anyopaque, pid: u16, stage: *u32, result: **Connection) u32 {
    stage.* = 0;
    const adapter = f.discovery.Adapter.init() catch |err| return winError(err);
    defer adapter.deinit();
    const disk = diskPath(adapter, a, .{ .context = context }, true) catch |err| return winError(err);
    defer a.free(disk);
    stage.* = 1;
    const vol = adapter.volumeFor(a, disk) catch |err| return winError(err);
    defer a.free(vol);
    stage.* = 2;
    const connection = a.create(Connection) catch return 14;
    const target: u8 = switch (pid) { 0x8057 => 0, 0x2542 => 1, else => { a.destroy(connection); return 50; } };
    connection.open(a, vol, 4096, .{ .lock_volume = true, .retry_flash_reads = true, .target_id = target }) catch |err| {
        const code = connection.api.last_error;
        a.destroy(connection);
        return if (code != 0) code else winError(err);
    };
    result.* = connection;
    return 0;
}

export fn midi_scsi_close(connection: *Connection) void {
    connection.close();
    a.destroy(connection);
}

export fn midi_scsi_exchange(connection: *Connection, command: [*]const u8, clen: u8, data: [*]u8, len: u32, out: c_int) u32 {
    if (len > connection.buffer.len or clen != (if (command[0] == 0x12) @as(u8, 6) else @as(u8, 16))) return 87;
    var cdb = [_]u8{0} ** 16;
    @memcpy(cdb[0..clen], command[0..clen]);
    const buffer = connection.buffer[0..len];
    if (out != 0) @memcpy(buffer, data[0..len]);
    connection.session.execute(cdb, if (out != 0) .out else .in, buffer, 5) catch |err| {
        const detail = connection.session.last_result.native_error;
        return if (detail.domain == .win32 and detail.code != 0) @intCast(detail.code) else winError(err);
    };
    if (out == 0) @memcpy(data[0..len], buffer);
    return 0;
}
