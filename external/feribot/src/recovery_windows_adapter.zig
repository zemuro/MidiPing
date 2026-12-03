// SPDX-License-Identifier: MIT
// Synchronous SCSI adapter. API calls own their buffers until they return.
const std = @import("std");
const transport = @import("recovery_scsi.zig");
pub const direct_ioctl = 0x4d014;
pub const Header = extern struct {
    length: u16 = @sizeOf(Header),
    status: u8 = 0,
    path: u8 = 0,
    target: u8 = 0,
    lun: u8 = 0,
    cdb_length: u8 = 16,
    sense_length: u8 = 32,
    direction: u8 = 1,
    transfer_length: u32 = 0,
    timeout_seconds: u32 = 5,
    data: ?*anyopaque = null,
    sense_offset: u32 = @offsetOf(Packet, "sense"),
    cdb: [16]u8 = @splat(0),
};
pub const Packet = extern struct {
    header: Header = .{},
    sense: [32]u8 = @splat(0),
};
pub const Direction = enum(u8) { out = 0, in = 1, none = 2 };
pub const Failure = struct {
    win32: u32 = 0,
    scsi: u8 = 0,
    sense: [32]u8 = @splat(0),
    sense_length: usize = 0,
    transferred: u32 = 0,
};
// Api supplies open(path), ioctl(handle, code, packet), close(handle).
// ioctl returns { win32, returned }; no asynchronous pointers escape this call.
pub fn Session(comptime Api: type) type {
    return struct {
        const Self = @This();
        api: *Api,
        handle: ?usize,
        alignment_mask: usize,
        retry_flash_reads: bool = false,
        target_id: u8 = 0,
        failure: Failure = .{},
        pub fn open(api: *Api, path: [:0]const u16) !Self {
            const h = try api.open(path);
            errdefer api.close(h);
            return .{ .api = api, .handle = h, .alignment_mask = try api.alignment(h) };
        }
        pub fn close(self: *Self) void {
            if (self.handle) |h| self.api.close(h);
            self.handle = null;
        }
        pub fn transfer(self: *Self, request: transport.Request) transport.Result {
            const direction: Direction = switch (request.direction) {
                .in => .in,
                .out => .out,
                .none => .none,
            };
            var failure: ?transport.TransportError = null;
            self.execute(request.cdb, direction, request.data, request.timeout_seconds) catch |err| {
                failure = switch (err) {
                    error.ScsiStatus, error.ShortTransfer => null,
                    error.Detached, error.Closed => .detached,
                    error.Timeout => .timeout,
                    error.Alignment => .alignment,
                    error.InvalidRequest => .invalid_request,
                    error.InvalidReply => .invalid_reply,
                    else => .io,
                };
            };
            return .{
                .transport_error = failure,
                .native_error = .{ .domain = if (self.failure.win32 == 0) .none else .win32, .code = self.failure.win32 },
                .scsi_status = self.failure.scsi,
                .sense = self.failure.sense,
                .sense_length = self.failure.sense_length,
                .transferred = self.failure.transferred,
            };
        }
        pub fn execute(self: *Self, cdb: [16]u8, direction: Direction, data: []u8, timeout_seconds: u32) !void {
            const h = self.handle orelse return error.Closed;
            self.failure = .{};
            if (timeout_seconds == 0 or data.len > std.math.maxInt(u32)) return error.InvalidRequest;
            if ((direction == .none) != (data.len == 0)) return error.InvalidRequest;
            if (data.len != 0 and @intFromPtr(data.ptr) & self.alignment_mask != 0) return error.Alignment;
            var p: Packet = .{};
            p.header.cdb = cdb;
            p.header.target = self.target_id;
            if (cdb[0] == 0x12) p.header.cdb_length = 6; // standard SCSI INQUIRY
            p.header.direction = @intFromEnum(direction);
            p.header.transfer_length = @intCast(data.len);
            p.header.timeout_seconds = timeout_seconds;
            p.header.data = if (data.len == 0) null else @ptrCast(data.ptr);
            const original = p;
            var result = self.api.ioctl(h, direct_ioctl, &p);
            if (cdb[0] == 0xfd and cdb[1] == 5 and direction == .in and data.len == 4096) {
                var attempt: usize = 1;
                while (result.win32 != 0) : (attempt += 1) {
                    std.debug.print("FD05 offset=0x{x:0>8} completed_blocks={d} length={d} attempt={d} win32={d} returned={d}\n", .{ std.mem.readInt(u32, cdb[2..6], .big), std.mem.readInt(u32, cdb[2..6], .big) / 4096, data.len, attempt, result.win32, result.returned });
                    if (!self.retry_flash_reads or attempt >= 3 or result.win32 != 31 or result.returned != 0) break;
                    self.api.sleepMs(25);
                    p = original;
                    result = self.api.ioctl(h, direct_ioctl, &p);
                }
            }
            self.failure.win32 = result.win32;
            if (result.win32 != 0) {
                if (result.win32 == 1167) {
                    self.close();
                    return error.Detached;
                }
                if (result.win32 == 121 or result.win32 == 1460) return error.Timeout;
                return error.SystemIo;
            }
            if (result.returned < @sizeOf(Header) or result.returned > @sizeOf(Packet)) return error.InvalidReply;
            const sense_len: usize = @min(@as(usize, p.header.sense_length), 32);
            if (p.header.sense_offset != @offsetOf(Packet, "sense") or
                (sense_len != 0 and result.returned < @offsetOf(Packet, "sense") + sense_len)) return error.InvalidReply;
            self.failure.scsi = p.header.status;
            self.failure.sense = p.sense;
            self.failure.sense_length = sense_len;
            self.failure.transferred = p.header.transfer_length;
            if (p.header.status != 0) return error.ScsiStatus;
            if (p.header.transfer_length > data.len) return error.InvalidReply;
            if (p.header.transfer_length != data.len) return error.ShortTransfer;
        }
    };
}
