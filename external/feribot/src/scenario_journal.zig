// SPDX-License-Identifier: MIT
const midi = @import("midi_transport.zig");
pub const Configuration = struct {
    phase: @import("wire.zig").Phase,
    pause_kind: u8,
    pause_ms: u64,
    poll_interval: ?u64,
    after_pause_wait: u64,
    idle_wait: u64,
    total_wait: u64,
    tx_wait: u64,
    offset: ?u32 = null,
    length: ?u32 = null,
    occurrence: ?u32 = null,
    logical_hash: [32]u8,
};
pub const Event = struct {
    kind: enum { manifest, decision, submitted, message_taken, request, pause_begin, pause_end, discarded, cleanup, fault },
    configuration: ?Configuration = null,
    handle: ?midi.Handle = null,
    request_id: u64 = 0,
    value: u64 = 0,
};
pub const Journal = struct {
    context: *anyopaque,
    methods: *const Methods,
    pub const Methods = struct {
        advance: *const fn (*anyopaque, u64) void,
        healthy: *const fn (*anyopaque) bool,
        record: *const fn (*anyopaque, Event, []const u8) bool,
    };
    pub fn advance(self: Journal, now: u64) void {
        self.methods.advance(self.context, now);
    }
    pub fn healthy(self: Journal) bool {
        return self.methods.healthy(self.context);
    }
    pub fn record(self: Journal, event: Event, bytes: []const u8) bool {
        return self.methods.record(self.context, event, bytes);
    }
};
