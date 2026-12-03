// SPDX-License-Identifier: MIT
// Bounded synthetic event journal. No filesystem, native clock or writer in callbacks.
const std = @import("std");
const a = @import("adapter.zig");
comptime {
    if (!@import("research_mode.zig").enabled) @compileError("research journal requires dedicated research admission");
}
pub const Kind = enum {
    manifest,
    decision,
    submitted,
    claim,
    api_enter,
    api_return,
    callback_enter,
    callback_processed,
    buffer_return,
    output_return_classified,
    fragment,
    message,
    message_taken,
    request,
    completion,
    pause_begin,
    pause_end,
    discarded,
    cleanup,
    fault,
};
// In-memory manifest, not a stable disk or wire format.
const scenario = @import("scenario_journal.zig");
pub const Configuration = scenario.Configuration;
pub const Event = struct {
    configuration: ?Configuration = null,
    sequence: u64 = 0,
    time: u64 = 0,
    kind: Kind,
    call: ?a.Call = null,
    handle: ?a.Handle = null,
    request_id: u64 = 0,
    raw_result: ?u32 = null,
    result: ?a.Result = null,
    completion: ?a.Completion = null,
    return_disposition: ?a.OutputReturnDisposition = null,
    header_address: ?usize = null,
    value: u64 = 0,
    bytes: [1024]u8 = undefined,
    len: usize = 0,
};
pub const Journal = struct {
    pub fn scenarioLog(self: *Journal) scenario.Journal {
        return .{ .context = self, .methods = &.{ .advance = advanceScenario, .healthy = healthyScenario, .record = recordScenario } };
    }
    fn fromContext(ctx: *anyopaque) *Journal {
        return @ptrCast(@alignCast(ctx));
    }
    fn advanceScenario(ctx: *anyopaque, now: u64) void {
        fromContext(ctx).advance(now);
    }
    fn healthyScenario(ctx: *anyopaque) bool {
        return fromContext(ctx).healthy();
    }
    fn recordScenario(ctx: *anyopaque, event: scenario.Event, bytes: []const u8) bool {
        const kind: Kind = switch (event.kind) {
            inline else => |k| @field(Kind, @tagName(k)),
        };
        return fromContext(ctx).record(.{ .kind = kind, .configuration = event.configuration, .handle = event.handle, .request_id = event.request_id, .value = event.value }, bytes);
    }
    enabled: bool = true,
    best_effort: bool = false,
    mutex: @import("owner_mutex.zig").Mutex = .{},
    queue: [128]Event = undefined,
    head: usize = 0,
    count: usize = 0,
    limit: usize = 128,
    sequence: u64 = 0,
    now: u64 = 0,
    // Set once before producers. Native events sample the same elapsed clock;
    // virtual tests leave this null. No filesystem operation in callbacks.
    clock: ?*const fn () u64 = null,
    incomplete: bool = false,
    pub fn advance(self: *Journal, now: u64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (now >= self.now) self.now = now;
    }
    pub fn healthy(self: *Journal) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.best_effort or !self.incomplete;
    }
    pub fn writerFailed(self: *Journal) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.incomplete = true;
    }
    pub fn record(self: *Journal, event: Event, bytes: []const u8) bool {
        // Detailed transport recording is retained solely for offline tests.
        if (!@import("builtin").is_test) return true;
        self.mutex.lock();
        defer self.mutex.unlock();
        if (!self.enabled) return true;
        if (self.incomplete) return self.best_effort;
        if (self.count >= @min(self.limit, self.queue.len) or bytes.len > 1024 or self.sequence == std.math.maxInt(u64)) {
            self.incomplete = true;
            return self.best_effort;
        }
        var copy = event;
        self.sequence += 1;
        copy.sequence = self.sequence;
        copy.time = if (self.clock) |clock| clock() else self.now;
        copy.len = bytes.len;
        @memcpy(copy.bytes[0..bytes.len], bytes);
        self.queue[(self.head + self.count) % self.queue.len] = copy;
        self.count += 1;
        return true;
    }
    // Consumer copies one record under the short lock. Any slow sink runs AFTER it.
    pub fn take(self: *Journal) ?Event {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.count == 0) return null;
        const e = self.queue[self.head];
        self.head = (self.head + 1) % self.queue.len;
        self.count -= 1;
        return e;
    }
};
