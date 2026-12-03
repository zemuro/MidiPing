// SPDX-License-Identifier: MIT
// OS-independent synchronous transport contract. No native handles or ABI here.
pub const Direction = enum { out, in, none };
pub const TransportError = enum { timeout, detached, io, invalid_reply, alignment, invalid_request };
pub const NativeError = struct {
    domain: enum { none, win32, posix, iokit } = .none,
    code: i64 = 0,
};
pub const Request = struct {
    cdb: [16]u8,
    direction: Direction,
    data: []u8,
    timeout_seconds: u32,
};
pub const Result = struct {
    transport_error: ?TransportError = null,
    native_error: NativeError = .{},
    scsi_status: u8 = 0,
    sense: [32]u8 = @splat(0),
    sense_length: usize = 0,
    transferred: usize = 0,
};
// Backend.transfer returns only after OS ownership of all request buffers ends.
// Backend.close is called once by this session, including after detach.
// Opening/discovery and native path encoding belong to the backend.
pub fn Session(comptime Backend: type) type {
    return struct {
        const Self = @This();
        backend: *Backend,
        closed: bool = false,
        last_result: Result = .{},
        pub fn init(backend: *Backend) Self {
            return .{ .backend = backend };
        }
        pub fn close(self: *Self) void {
            if (!self.closed) self.backend.close();
            self.closed = true;
        }
        pub fn execute(self: *Self, cdb: [16]u8, direction: Direction, data: []u8, timeout_seconds: u32) !void {
            if (self.closed) return error.Closed;
            self.last_result = .{};
            if (timeout_seconds == 0 or (direction == .none) != (data.len == 0)) return error.InvalidRequest;
            const r = self.backend.transfer(.{ .cdb = cdb, .direction = direction, .data = data, .timeout_seconds = timeout_seconds });
            self.last_result = r;
            if (r.transport_error) |e| switch (e) {
                .detached => {
                    self.close();
                    return error.Detached;
                },
                .timeout => return error.Timeout,
                .io => return error.SystemIo,
                .invalid_reply => return error.InvalidReply,
                .alignment => return error.Alignment,
                .invalid_request => return error.InvalidRequest,
            };
            if (r.sense_length > r.sense.len or r.transferred > data.len) return error.InvalidReply;
            if (r.scsi_status != 0) return error.ScsiStatus;
            if (r.transferred != data.len) return error.ShortTransfer;
        }
    };
}
