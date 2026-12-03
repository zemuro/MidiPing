// SPDX-License-Identifier: MIT
// Storage/synchronization/execution shell around adapter.Session, NOT a second
// lifecycle automaton. Replaceable API; native use is identity-only.
// No native_ingress.Context instance.
const std = @import("std");
const builtin = @import("builtin");
const research = @import("research_mode.zig");
pub const a = @import("adapter.zig");
pub const abi = @import("winmm_abi.zig");
pub const Request = struct { call: a.Call, input: abi.Handle, output: abi.Handle, header: ?*abi.Header, instance: usize };
pub const Reply = struct { result: a.Result = .ok, opened: abi.Handle = null, raw_result: ?u32 = null };
pub const Api = struct { user: *anyopaque, invoke: *const fn (*anyopaque, Request) Reply };
const Storage = opaque {};
const State = struct { session: a.Session, unresolved_raw: ?u32 = null, identity_only: bool = false, identity_attempted: bool = false };
const RetainedOutput = struct {
    next: ?*RetainedOutput = null,
    header: abi.Header = .{},
    bytes: [1024]u8 = undefined,
    id: u64,
};
pub const Owner = struct {
    allocator: std.mem.Allocator,
    storage: *Storage,
    api: Api,
    input: abi.Handle = null,
    output: abi.Handle = null,
    headers: [2]abi.Header align(8) = .{ .{}, .{} },
    buffers: [2][1024]u8 = .{ .{0} ** 1024, .{0} ** 1024 },
    output_headers: [8]abi.Header align(8) = [_]abi.Header{.{}} ** 8,
    mutex: @import("owner_mutex.zig").Mutex = .{},
    callbacks: std.atomic.Value(usize) = .init(0),
    // Installed before threads/open; retained with Owner, never a lifecycle proof.
    wake: ?struct { context: *anyopaque, notify: *const fn (*anyopaque, bool, bool) void } = null,
    fresh_outputs: bool = false,
    retained: ?*RetainedOutput = null,
    retained_count: usize = 0,
    retention_limit: usize = 8192, // Set before worker start; old headers never recycled.
    input_started_at: ?u64 = null,
    worker_failed: std.atomic.Value(bool) = .init(false),
    first_exchange_delay_ms: u64 = 3,
    // Optional precise clock for the first diagnostic QUERY only. Installed
    // before threads start; protocol/cleanup clocks remain in milliseconds.
    query_clock: ?struct { now: *const fn () u64, frequency: u64 } = null,
    query_due_tick: ?u64 = null,
    active_output: [8]?*RetainedOutput = .{null} ** 8,
    // Native research retains each output header/buffer until process exit.
    // Identity-only builds still have no journal storage.
    trace: if (research.enabled) ?*@import("research_journal.zig").Journal else void = if (research.enabled) null else {},
    fn notify(self: *Owner, worker: bool, client: bool) void {
        if (self.wake) |w| w.notify(w.context, worker, client);
    }
    pub fn nextDeadline(self: *Owner, now: u64) ?u64 {
        self.lock();
        defer self.unlock();
        var deadline: ?u64 = null;
        for (self.state().session.txs) |tx| {
            if (tx.used and !tx.released and tx.deadline > now)
                deadline = @min(deadline orelse tx.deadline, tx.deadline);
        }
        return deadline;
    }
    pub fn inputStartedAt(self: *Owner) ?u64 {
        self.lock();
        defer self.unlock();
        return self.input_started_at;
    }
    pub fn queryRemaining100ns(self: *Owner) ?u64 {
        self.lock();
        defer self.unlock();
        const clock = self.query_clock orelse return null;
        const due = self.query_due_tick orelse return null;
        const remaining = due -| clock.now();
        // Round up: neither conversion may shorten the three millisecond guard.
        return @intCast((@as(u128, remaining) * 10_000_000 + clock.frequency - 1) / clock.frequency);
    }
    pub fn attachTestJournal(self: *Owner, journal: *@import("research_journal.zig").Journal) !void {
        if (!builtin.is_test) @compileError("research journal attachment is test-only");
        return self.attachResearchJournal(journal);
    }
    pub fn attachResearchJournal(self: *Owner, journal: *@import("research_journal.zig").Journal) !void {
        if (!research.enabled) @compileError("research admission required");
        self.lock();
        defer self.unlock();
        if (self.trace != null or self.state().session.serial != 0 or self.state().identity_only) return error.TraceAttachment;
        self.trace = journal;
    }
    // Called only with Owner locked; journal never calls Owner or a writer.
    fn checkTrace(self: *Owner) bool {
        if (research.enabled) if (self.trace) |j| {
            if (!j.healthy()) {
                self.state().session.close();
                return false;
            }
        };
        return true;
    }
    // Owner -> journal lock order. Writer only holds journal, never Owner.
    // Failure registration and call commitment have one serialized boundary.
    fn nextObserved(self: *Owner) ?a.Call {
        if (research.enabled) if (self.trace) |journal| {
            // Native commitment uses the current clock, not the last host poll.
            // Offline journals keep their explicitly driven virtual time.
            if (journal.clock) |clock| self.state().session.tick(clock());
            journal.mutex.lock();
            defer journal.mutex.unlock();
            if (journal.incomplete and !journal.best_effort) self.state().session.close();
            return self.state().session.next();
        };
        return self.state().session.next();
    }
    fn observe(self: *Owner, event: anytype, bytes: []const u8) void {
        if (research.enabled) if (self.trace) |j| {
            var record: @import("research_journal.zig").Event = .{ .kind = event.kind };
            inline for (@typeInfo(@TypeOf(event)).@"struct".fields) |field| {
                @field(record, field.name) = @field(event, field.name);
            }
            if (!j.record(record, bytes)) self.state().session.close();
        };
    }

    pub fn create(allocator: std.mem.Allocator, api: Api, generation: u64) !*Owner {
        if (!builtin.is_test) return error.SimulationOnly;
        return allocate(allocator, api, generation, false);
    }
    pub fn createIdentityOnly(allocator: std.mem.Allocator, api: Api) !*Owner {
        return allocate(allocator, api, 1, true);
    }
    pub fn createResearch(allocator: std.mem.Allocator, api: Api) !*Owner {
        if (!research.enabled) return error.ResearchOnly;
        const self = try allocate(allocator, api, 1, false);
        self.fresh_outputs = true;
        return self;
    }
    fn allocate(allocator: std.mem.Allocator, api: Api, generation: u64, identity_only: bool) !*Owner {
        if (generation == 0) return error.InvalidGeneration;
        const self = try allocator.create(Owner);
        errdefer allocator.destroy(self);
        const storage_state = try allocator.create(State);
        storage_state.* = .{ .session = .{ .generation = generation }, .identity_only = identity_only };
        self.* = .{ .allocator = allocator, .api = api, .storage = @ptrCast(storage_state) };
        for (&self.headers, 0..) |*header, i| {
            header.lpData = &self.buffers[i];
            header.dwBufferLength = 1024;
        }
        return self;
    }
    fn state(self: *Owner) *State {
        return @ptrCast(@alignCast(self.storage));
    }
    // Value snapshot for arranging offline schedules, never a mutable borrow.
    pub fn testSnapshot(self: *Owner) a.Session {
        if (!builtin.is_test) @compileError("test-only snapshot");
        self.lock();
        defer self.unlock();
        return self.state().session;
    }
    pub fn testForgePendingCompletion(self: *Owner) !void {
        if (!builtin.is_test) return error.SimulationOnly;
        self.lock();
        defer self.unlock();
        const pending = self.state().session.pending orelse return error.NoCall;
        try self.state().session.complete(pending, .failed);
    }
    fn lock(self: *Owner) void {
        self.mutex.lock();
    }
    fn unlock(self: *Owner) void {
        self.mutex.unlock();
    }
    const ClaimHook = struct { context: *anyopaque, run: *const fn (*anyopaque, a.Call) void };
    /// Deterministic test schedule after commitment/unlock, before API invocation.
    pub fn testStepAfterClaim(self: *Owner, context: *anyopaque, hook: *const fn (*anyopaque, a.Call) void) !bool {
        if (!builtin.is_test) @compileError("claim scheduler is test-only");
        return self.stepInternal(.{ .context = context, .run = hook });
    }
    pub fn step(self: *Owner) !bool {
        return self.stepInternal(null);
    }
    // Only for a prepare that has not entered the API. Never use this for a
    // returned/unknown native error or an outstanding invocation.
    fn rejectLocalPrepare(self: *Owner, call: a.Call, reason: u64) void {
        std.debug.assert(call.kind == .prepare_out);
        self.state().session.complete(call, .failed) catch unreachable;
        self.state().session.retryCleanup();
        self.observe(.{ .kind = .fault, .call = call, .value = reason }, &.{});
    }
    fn stepInternal(self: *Owner, hook: ?ClaimHook) !bool {
        self.lock();
        if (self.state().unresolved_raw != null) {
            self.unlock();
            return false;
        }
        const phase_before = self.state().session.phase;
        const call = self.nextObserved() orelse {
            // next() can publish readiness (or finish closing) without an API
            // call. The client may already have consumed the previous call's
            // notification, so this state transition needs its own wakeup.
            const phase_changed = self.state().session.phase != phase_before;
            self.unlock();
            if (phase_changed) self.notify(false, true);
            return false;
        };
        defer self.notify(false, true);
        if (research.enabled) {
            const output_call = call.kind == .prepare_out or call.kind == .send or call.kind == .unprepare_out;
            const tx = &self.state().session.txs[call.slot];
            self.observe(.{
                .kind = .claim,
                .call = call,
                .request_id = if (output_call) tx.request_id else 0,
                .handle = if (output_call) @as(?a.Handle, .{ .generation = call.generation, .slot = call.slot, .id = @intCast(tx.id) }) else null,
            }, &.{});
        }
        if (call.kind == .prepare_out) {
            const tx = &self.state().session.txs[call.slot];
            if (self.fresh_outputs) {
                // Bounded retention, never recycle old native header addresses.
                if (self.retained_count >= self.retention_limit) {
                    self.rejectLocalPrepare(call, 1);
                    self.unlock();
                    return true;
                }
                const record = self.allocator.create(RetainedOutput) catch {
                    self.rejectLocalPrepare(call, 2);
                    self.unlock();
                    return true;
                };
                record.* = .{ .id = tx.id, .next = self.retained };
                @memcpy(record.bytes[0..tx.len], tx.bytes[0..tx.len]);
                record.header = .{ .lpData = &record.bytes, .dwBufferLength = @intCast(tx.len) };
                self.retained = record;
                self.retained_count += 1;
                self.active_output[call.slot] = record;
            } else self.output_headers[call.slot] = .{ .lpData = &tx.bytes, .dwBufferLength = @intCast(tx.len) };
        }
        const request: Request = .{ .call = call, .input = self.input, .output = self.output, .instance = @intFromPtr(self), .header = switch (call.kind) {
            .prepare_in, .add_in, .unprepare_in => &self.headers[call.slot],
            .prepare_out, .send, .unprepare_out => if (self.fresh_outputs) &self.active_output[call.slot].?.header else &self.output_headers[call.slot],
            else => null,
        } };
        self.unlock();
        // Session.pending is already committed. Shutdown/timeout can run while
        // this invocation is held, but no other invocation can start.
        if (builtin.is_test) {
            if (hook) |schedule| schedule.run(schedule.context, call);
        }
        if (research.enabled) if (self.trace) |j| {
            _ = j.record(.{ .kind = .api_enter, .call = call }, if (call.kind == .send) request.header.?.lpData.?[0..request.header.?.dwBufferLength] else &.{});
        };
        const reply = self.api.invoke(self.api.user, request);
        if (research.enabled) if (self.trace) |j| {
            _ = j.record(.{ .kind = .api_return, .call = call, .raw_result = reply.raw_result, .result = if (reply.raw_result) |raw| classify(call.kind, raw) else reply.result }, &.{});
        };
        self.lock();
        defer self.unlock();
        _ = self.checkTrace();
        const result = if (reply.raw_result) |raw| classify(call.kind, raw) orelse {
            // Invocation returned, but its effects cannot be classified. Keep
            // the unresolved pending record as a permanent cleanup barrier.
            self.state().unresolved_raw = raw;
            if (call.kind == .send) self.state().session.txs[call.slot].delivery_unknown = true;
            self.state().session.close();
            self.state().session.phase = .quarantined;
            self.state().session.blocked = true;
            self.state().session.faults += 1;
            return error.UnclassifiedResult;
        } else reply.result;
        if (call.kind == .start_in and result == .ok) {
            if (self.query_clock) |clock| {
                const ticks: u64 = @intCast((@as(u128, clock.frequency) * 3 + 999) / 1000);
                self.query_due_tick = clock.now() +| ticks;
            }
            // Sample after successful native return, not at call entry or a
            // later client poll. Tests use the Owner's virtual clock.
            var started_at = self.state().session.now;
            if (research.enabled) if (self.trace) |journal| {
                if (journal.clock) |clock| started_at = clock();
            };
            self.input_started_at = started_at;
        }
        if (result == .ok) switch (call.kind) {
            .open_in => {
                if (reply.opened == null) return error.InvalidFakeReply;
                self.input = reply.opened;
            },
            .open_out => {
                if (reply.opened == null) return error.InvalidFakeReply;
                self.output = reply.opened;
            },
            .close_in => self.input = null,
            .close_out => self.output = null,
            else => {},
        };
        try self.state().session.complete(call, result);
        return true;
    }
    pub fn drain(self: *Owner) !void {
        var count: usize = 0;
        while (try self.step()) {
            count += 1;
            if (count > 128) return error.Livelock;
        }
    }
    pub fn submitSynthetic(self: *Owner, request_id: u64, bytes: []const u8, deadline: u64) !a.Handle {
        if (!builtin.is_test) return error.SimulationOnly;
        return self.submitResearch(request_id, bytes, deadline);
    }
    pub fn submitResearch(self: *Owner, request_id: u64, bytes: []const u8, deadline: u64) !a.Handle {
        defer self.notify(true, false);
        if (!research.enabled) return error.ResearchOnly;
        self.lock();
        defer self.unlock();
        if (self.fresh_outputs and self.retained_count >= self.retention_limit) return error.RetentionLimit;
        if (self.state().unresolved_raw != null) return error.UnclassifiedResult;
        if (self.state().identity_only) return error.IdentityOnly;
        if (research.enabled) if (self.trace) |journal| {
            journal.mutex.lock();
            defer journal.mutex.unlock();
            if (journal.incomplete and !journal.best_effort) {
                self.state().session.close();
                return error.TraceLost;
            }
            return self.state().session.submitReusable(request_id, bytes, deadline);
        };
        return self.state().session.submitReusable(request_id, bytes, deadline);
    }
    pub fn submitIdentity(self: *Owner, deadline: u64) !a.Handle {
        defer self.notify(true, false);
        self.lock();
        defer self.unlock();
        const probe_state = self.state();
        if (!probe_state.identity_only) return error.IdentityOnly;
        if (probe_state.unresolved_raw != null) return error.UnclassifiedResult;
        if (probe_state.identity_attempted) return error.AlreadyAttempted;
        probe_state.identity_attempted = true;
        return probe_state.session.submitReusable(1, &@import("identity_protocol.zig").query, deadline);
    }
    pub fn takeCompletion(self: *Owner) ?a.Completion {
        self.lock();
        defer self.unlock();
        if (self.state().unresolved_raw != null) return null;
        const completion = self.state().session.takeCompletion() orelse return null;
        self.observe(.{ .kind = .completion, .completion = completion, .handle = completion.handle, .request_id = completion.request_id }, &.{});
        return completion;
    }
    pub const OutputStatus = struct { prepared: bool, call_entered: bool, call_returned: bool, api_accepted: bool, buffer_returned: bool, released: bool, delivery_unknown: bool, outcome: a.Outcome };
    pub fn outputStatus(self: *Owner, handle: a.Handle) ?OutputStatus {
        self.lock();
        defer self.unlock();
        if (handle.generation != self.state().session.generation or handle.slot >= self.state().session.txs.len) return null;
        const tx = &self.state().session.txs[handle.slot];
        if (!tx.used or tx.id != handle.id) return null;
        return .{ .prepared = tx.prepared, .call_entered = tx.send_entered, .call_returned = tx.send_returned, .api_accepted = tx.send_accepted, .buffer_returned = tx.returned, .released = tx.released, .delivery_unknown = tx.delivery_unknown, .outcome = tx.outcome };
    }
    pub fn outputEvent(self: *Owner, handle: a.Handle) void {
        self.lock();
        defer self.unlock();
        self.state().session.outputReturned(handle.generation, handle.id);
    }
    pub fn disconnected(self: *Owner) void {
        self.lock();
        defer self.unlock();
        for (&self.state().session.txs) |*tx| if (tx.used and tx.send_entered and !tx.released) {
            tx.delivery_unknown = true;
        };
        self.state().session.close();
    }
    pub fn close(self: *Owner) void {
        defer self.notify(true, false);
        self.lock();
        defer self.unlock();
        self.state().session.close();
    }
    pub fn tick(self: *Owner, now: u64) void {
        defer self.notify(true, false);
        self.lock();
        defer self.unlock();
        self.state().session.tick(now);
    }
    pub fn retryCleanup(self: *Owner) void {
        self.lock();
        defer self.unlock();
        if (self.state().unresolved_raw != null) return;
        self.state().session.retryCleanup();
    }
    pub fn takeMessage(self: *Owner) ?a.Message {
        self.lock();
        defer self.unlock();
        return self.state().session.takeMessage();
    }
    pub fn deliver(self: *Owner, ticket: a.InputTicket, bytes: []const u8, damaged: bool) void {
        self.lock();
        defer self.unlock();
        self.state().session.inputReturned(ticket, bytes, damaged);
    }
    pub const Status = struct { generation: u64, unresolved_raw: ?u32, phase: a.Phase, pending: ?a.Call, input_open: bool, output_open: bool, started: bool, queued: [2]bool, prepared: [2]bool, messages: usize, faults: usize, stale: usize };
    pub fn status(self: *Owner) Status {
        self.lock();
        defer self.unlock();
        return .{ .generation = self.state().session.generation, .unresolved_raw = self.state().unresolved_raw, .phase = self.state().session.phase, .pending = self.state().session.pending, .input_open = self.state().session.in_open, .output_open = self.state().session.out_open, .started = self.state().session.started, .queued = .{ self.state().session.inputs[0].queued, self.state().session.inputs[1].queued }, .prepared = .{ self.state().session.inputs[0].prepared, self.state().session.inputs[1].prepared }, .messages = self.state().session.message_count, .faults = self.state().session.faults, .stale = self.state().session.stale_events };
    }
    pub fn retiredGeneration(self: *Owner) ?u64 {
        self.lock();
        defer self.unlock();
        return if (self.state().unresolved_raw == null and self.state().session.phase == .closed and self.state().session.callback_barrier) self.state().session.generation else null;
    }
    /// Test environment must first disable future fake dispatch and join callers.
    pub fn fakeBarrierAfterJoin(self: *Owner) !void {
        if (!builtin.is_test) return error.SimulationOnly;
        self.lock();
        defer self.unlock();
        if (self.state().unresolved_raw != null) return error.UnclassifiedResult;
        if (self.input != null or self.output != null or self.callbacks.load(.acquire) != 0) return error.NotQuiescent;
        try self.state().session.barrier();
    }
    /// Only for a stopped synthetic environment; never emits retirement.
    fn discardUnresolvedTest(self: *Owner) !void {
        if (!builtin.is_test) return error.SimulationOnly;
        if (self.status().unresolved_raw == null or self.callbacks.load(.acquire) != 0) return error.Retained;
        self.freeRetainedTest();
        self.allocator.destroy(self.state());
        self.allocator.destroy(self);
    }
    pub fn destroyAfterFakeBarrier(self: *Owner) !void {
        if (!builtin.is_test or self.retiredGeneration() == null) return error.Retained;
        self.freeRetainedTest();
        self.allocator.destroy(self.state());
        self.allocator.destroy(self);
    }
    fn freeRetainedTest(self: *Owner) void {
        if (!builtin.is_test) unreachable;
        while (self.retained) |record| {
            self.retained = record.next;
            self.allocator.destroy(record);
        }
    }
};

pub fn callback(handle: abi.Handle, message: u32, instance: usize, address: usize, _: usize) callconv(.winapi) void {
    if (instance == 0) return;
    const self: *Owner = @ptrFromInt(instance); // lifetime held by the owner/manager
    defer self.notify(true, true);
    _ = self.callbacks.fetchAdd(1, .acq_rel);
    defer _ = self.callbacks.fetchSub(1, .release);
    if (research.enabled) if (self.trace) |j| {
        _ = j.record(.{ .kind = .callback_enter, .value = message }, &.{});
    };
    self.lock();
    defer self.unlock();
    defer self.observe(.{ .kind = .callback_processed, .value = message }, &.{});
    _ = self.checkTrace();
    if (message == 0x3c9) { // MOM_DONE
        if (handle != self.output or self.output == null) {
            self.state().session.stale_events += 1;
            self.observe(.{ .kind = .output_return_classified, .return_disposition = .stale, .header_address = address }, &.{});
            return;
        }
        if (self.fresh_outputs) {
            var item = self.retained;
            while (item) |record| : (item = record.next) {
                if (@intFromPtr(&record.header) != address) continue;
                const returned = self.state().session.outputReturnedClassified(self.state().session.generation, record.id);
                self.observe(.{ .kind = .output_return_classified, .return_disposition = returned.disposition, .handle = returned.handle, .header_address = address }, &.{});
                if (returned.disposition == .accepted) self.observe(.{ .kind = .buffer_return, .handle = returned.handle, .header_address = address }, &.{});
                return;
            }
            self.state().session.faults += 1;
            self.state().session.close();
            return;
        }
        for (&self.output_headers, 0..) |*header, i| {
            if (@intFromPtr(header) != address) continue;
            const returned = self.state().session.outputReturnedClassified(self.state().session.generation, self.state().session.txs[i].id);
            self.observe(.{ .kind = .output_return_classified, .return_disposition = returned.disposition, .handle = returned.handle, .header_address = address }, &.{});
            if (returned.disposition == .accepted)
                self.observe(.{ .kind = .buffer_return, .handle = returned.handle, .header_address = address }, &.{});
            return;
        }
        self.state().session.faults += 1;
        self.state().session.close();
        return;
    }
    // OPEN/CLOSE notifications are not proof of open result or quiescence.
    if (message != abi.long_data and message != abi.long_error) return;
    if (handle != self.input or self.input == null) {
        self.state().session.stale_events += 1;
        return;
    }
    for (&self.headers, 0..) |*header, i| {
        if (@intFromPtr(header) != address) continue;
        const ticket: a.InputTicket = .{ .generation = self.state().session.generation, .slot = i, .serial = self.state().session.inputs[i].serial };
        const bad = header.lpData != @as(?[*]u8, &self.buffers[i]) or header.dwBufferLength != 1024 or header.dwBytesRecorded > 1024;
        // Session retires the lease before parsing or recording overflow. There
        // is no second ingress-owned bit and no lossy ownership-return queue.
        self.observe(.{ .kind = .fragment, .value = ticket.serial }, if (bad) &.{} else self.buffers[i][0..header.dwBytesRecorded]);
        const before = self.state().session.message_count;
        self.state().session.inputReturned(ticket, if (bad) &.{} else self.buffers[i][0..header.dwBytesRecorded], bad or message == abi.long_error);
        if (research.enabled) {
            const session = &self.state().session;
            for (before..session.message_count) |n| {
                const assembled = &session.messages[(session.message_head + n) % session.messages.len];
                self.observe(.{ .kind = .message, .value = assembled.send_id_at_start }, assembled.bytes[0..assembled.len]);
            }
        }
        return;
    }
    self.state().session.faults += 1;
    self.state().session.close(); // unknown pointer is never dereferenced
}

/// Retains the sole allocation even after handles close, until fake-only proof.
pub const Manager = struct {
    allocator: std.mem.Allocator,
    current: ?*Owner = null,
    generation: u64 = 0,
    test_abandoned: bool = false,
    pub fn open(self: *Manager, api: Api) !*Owner {
        if (self.test_abandoned or self.current != null) return error.SessionRetained;
        const generation = try std.math.add(u64, self.generation, 1);
        const owner = try Owner.create(self.allocator, api, generation);
        self.current = owner;
        self.generation = generation;
        return owner;
    }
    /// Caller proves fake dispatch permanently stopped and all producers joined.
    /// This consumes the manager permanently; it is not successful retirement.
    pub fn discardUnresolvedAfterFakeStopped(self: *Manager) !void {
        if (!builtin.is_test) return error.SimulationOnly;
        const owner = self.current orelse return error.NoSession;
        try owner.discardUnresolvedTest();
        self.current = null;
        self.test_abandoned = true;
    }
    pub fn releaseAfterFakeBarrier(self: *Manager) !void {
        const owner = self.current orelse return error.NoSession;
        try owner.destroyAfterFakeBarrier();
        self.current = null;
    }
};

/// Conservative output-only MMRESULT policy, not a native backend. Null means
/// unclassified effects: retain the entire session without automatic cleanup.
pub fn classify(kind: a.Kind, raw: u32) ?a.Result {
    if (raw == 0) return .ok;
    return switch (kind) {
        .prepare_out => if (raw == 5 or raw == 11 or raw == 7) .failed else null,
        // Even documented send errors do not prove delivery/return in this
        // prototype. Existing Session failure path retains until MOM_DONE.
        .send => if (raw == 5 or raw == 11 or raw == 64 or raw == 67) .failed else null,
        .unprepare_out => if (raw == 65) .still_playing else if (raw == 5 or raw == 11) .failed else null,
        .close_out => if (raw == 65) .still_playing else if (raw == 5 or raw == 7) .failed else null,
        .open_in => if (raw == 4 or raw == 2 or raw == 10 or raw == 11 or raw == 7) .failed else null,
        .open_out => if (raw == 4 or raw == 2 or raw == 11 or raw == 7 or raw == 68) .failed else null,
        .prepare_in => if (raw == 5 or raw == 11 or raw == 7) .failed else null,
        .add_in => if (raw == 65) .still_playing else if (raw == 64 or raw == 5 or raw == 11 or raw == 7) .failed else null,
        .start_in, .stop_in, .reset_in => if (raw == 5) .failed else null,
        .unprepare_in => if (raw == 65) .still_playing else if (raw == 5 or raw == 11) .failed else null,
        .close_in => if (raw == 65) .still_playing else if (raw == 5) .failed else null,
    };
}
