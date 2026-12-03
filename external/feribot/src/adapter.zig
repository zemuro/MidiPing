// SPDX-License-Identifier: MIT
// Offline ownership machine: no OS imports, WinMM ABI or device access.
const std = @import("std");
const sysex = @import("sysex.zig");
pub const Gate = struct {
    pub const State = enum(u8) { queued, claimed, cancelled };
    state: std.atomic.Value(State) = .init(.queued),
    pub fn claim(self: *Gate) bool {
        return self.state.cmpxchgStrong(.queued, .claimed, .acq_rel, .acquire) == null;
    }
    pub fn cancel(self: *Gate) enum { cancelled_before_submit, too_late } {
        const prior = self.state.cmpxchgStrong(.queued, .cancelled, .acq_rel, .acquire);
        return if (prior == null or prior.? == .cancelled) .cancelled_before_submit else .too_late;
    }
};
pub const Kind = enum {
    open_in,
    open_out,
    prepare_in,
    add_in,
    start_in,
    prepare_out,
    send,
    unprepare_out,
    stop_in,
    reset_in,
    unprepare_in,
    close_in,
    close_out,
};
pub const Result = enum { ok, still_playing, failed };
pub const Call = struct { serial: u64, generation: u64, kind: Kind, slot: usize = 0 };
pub const Phase = enum { opening, ready, closing, quarantined, closed };
pub const Outcome = @import("midi_transport.zig").Outcome;
pub const max_send_id: u32 = std.math.maxInt(u32) >> 2;
pub const Tx = struct {
    request_id: u64 = 0,
    used: bool = false,
    id: u64 = 0,
    gate: Gate = .{},
    bytes: [1024]u8 = undefined,
    len: usize = 0,
    prepared: bool = false,
    send_entered: bool = false,
    send_returned: bool = false,
    send_accepted: bool = false,
    returned: bool = false,
    released: bool = false,
    deadline: u64 = 0,
    delivery_unknown: bool = false,
    outcome: Outcome = .none,
    completions: usize = 0,
    fn finish(self: *Tx, outcome: Outcome) void {
        if (self.outcome != .none) return;
        self.outcome = outcome;
        self.completions += 1;
    }
};
pub const OutputReturnDisposition = enum { accepted, duplicate, stale };
/// Classification of an event against current actor state. A handle is only
/// supplied for an eligible active reusable Tx, NOT claimed as a raw API ticket.
pub const OutputReturn = struct { disposition: OutputReturnDisposition, handle: ?Handle = null };
pub const InputTicket = struct { generation: u64, slot: usize, serial: u64 };
const Input = struct { prepared: bool = false, queued: bool = false, serial: u64 = 0 };
pub const Message = @import("midi_transport.zig").Message;
pub const Handle = @import("midi_transport.zig").Handle;
/// Final Tx evidence copied before reuse; not a peer-delivery acknowledgement.
pub const Completion = struct { request_id: u64, handle: Handle, outcome: Outcome, delivery_unknown: bool, api_accepted: bool, buffer_returned: bool, released: bool };

/// Single-owner actor except Gate.cancel/claim. Stable address until barrier.
/// Legacy pointer submissions are tombstones. Handle submissions can be consumed
/// and reused after release; cancellation touches only the separate atomic lease.
pub const Session = struct {
    generation: u64,
    phase: Phase = .opening,
    in_open: bool = false,
    out_open: bool = false,
    started: bool = false,
    reset_done: bool = false,
    closing: bool = false,
    blocked: bool = false,
    callback_barrier: bool = false,
    pending: ?Call = null,
    serial: u64 = 0,
    inputs: [2]Input = .{ .{}, .{} },
    txs: [8]Tx = [_]Tx{.{}} ** 8,
    leases: [8]std.atomic.Value(u32) = [_]std.atomic.Value(u32){.init(0)} ** 8,
    reusable: [8]bool = .{false} ** 8,
    last_send_id: u32 = 0,
    legacy_mode: bool = false,
    reusable_mode: bool = false,
    parser: sysex.Parser(1024) = .{},
    messages: [8]Message = [_]Message{.{}} ** 8,
    message_count: usize = 0,
    message_head: usize = 0,
    faults: usize = 0,
    stale_events: usize = 0,
    realtime: usize = 0,
    now: u64 = 0,
    fragment_started: u64 = 0,
    // Actor ordering: send commitment and input parsing are serialized by Owner.
    ingress_send_id: u64 = 0,
    fragment_send_id: u64 = 0,
    fragment_timeout: u64 = 1000,
    call_started: u64 = 0,
    call_timeout: u64 = 1000,

    pub fn submit(self: *Session, id: u64, bytes: []const u8, deadline: u64) !*Tx {
        if (self.reusable_mode) return error.HandleRequired;
        if (self.phase != .ready or self.closing) return error.NotReady;
        if (deadline <= self.now) return error.Expired;
        if (bytes.len < 2 or bytes.len > 1024 or bytes[0] != 0xf0 or bytes[bytes.len - 1] != 0xf7)
            return error.InvalidMessage;
        for (bytes[1 .. bytes.len - 1]) |b| if (b >= 0x80) return error.InvalidMessage;
        for (&self.txs) |*tx| if (tx.used and tx.id == id) return error.DuplicateId;
        for (&self.txs, 0..) |*tx, slot| {
            if (tx.used or self.reusable[slot]) continue;
            tx.* = .{ .used = true, .id = id, .len = bytes.len, .deadline = deadline };
            self.legacy_mode = true;
            @memcpy(tx.bytes[0..bytes.len], bytes);
            return tx;
        }
        return error.Capacity;
    }
    /// Actor-only allocation. Unlike submit(), this returns no borrowed Tx pointer.
    /// The separate atomic token prevents a late cancellation from claiming a
    /// recycled slot. Internal IDs never wrap; request_id is only a caller tag.
    pub fn submitReusable(self: *Session, request_id: u64, bytes: []const u8, deadline: u64) !Handle {
        if (self.phase != .ready or self.closing) return error.NotReady;
        if (self.legacy_mode) return error.HandleRequired;
        if (self.last_send_id >= max_send_id) return error.IdExhausted;
        if (deadline <= self.now) return error.Expired;
        if (bytes.len < 2 or bytes.len > 1024 or bytes[0] != 0xf0 or bytes[bytes.len - 1] != 0xf7) return error.InvalidMessage;
        for (bytes[1 .. bytes.len - 1]) |b| if (b >= 0x80) return error.InvalidMessage;
        for (&self.txs, 0..) |*tx, slot| {
            if (tx.used) continue;
            const id = self.last_send_id + 1;
            tx.* = .{ .request_id = request_id, .used = true, .id = id, .len = bytes.len, .deadline = deadline };
            @memcpy(tx.bytes[0..bytes.len], bytes);
            self.reusable[slot] = true;
            self.reusable_mode = true;
            self.last_send_id = id;
            self.leases[slot].store(id << 2, .release);
            return .{ .generation = self.generation, .slot = slot, .id = id };
        }
        return error.Capacity;
    }
    /// May race the owner, but the Session itself must remain alive until join.
    pub fn cancelHandle(self: *Session, handle: Handle) enum { cancelled_before_submit, too_late, stale } {
        if (handle.generation != self.generation or handle.slot >= self.leases.len or (handle.id == 0 or handle.id > max_send_id)) return .stale;
        const base = handle.id << 2;
        const previous = self.leases[handle.slot].cmpxchgStrong(base, base | 2, .acq_rel, .acquire);
        if (previous == null or previous.? == base | 2) return .cancelled_before_submit;
        return if (previous.? == base | 1) .too_late else .stale;
    }
    pub fn takeCompletion(self: *Session) ?Completion {
        for (&self.txs, 0..) |*tx, slot| {
            if (!self.reusable[slot] or !tx.used or !tx.released or tx.outcome == .none) continue;
            const result: Completion = .{ .request_id = tx.request_id, .handle = .{ .generation = self.generation, .slot = slot, .id = @intCast(tx.id) }, .outcome = tx.outcome, .delivery_unknown = tx.delivery_unknown, .api_accepted = tx.send_accepted, .buffer_returned = tx.returned, .released = tx.released };
            self.leases[slot].store((@as(u32, @intCast(tx.id)) << 2) | 3, .release);
            tx.used = false;
            return result;
        }
        return null;
    }
    pub fn takeMessage(self: *Session) ?Message {
        if (self.message_count == 0) return null;
        const result = self.messages[self.message_head];
        self.message_head = (self.message_head + 1) % self.messages.len;
        self.message_count -= 1;
        return result;
    }
    fn issue(self: *Session, kind: Kind, slot: usize) Call {
        self.serial += 1;
        const call: Call = .{ .serial = self.serial, .generation = self.generation, .kind = kind, .slot = slot };
        self.pending = call;
        self.call_started = self.now;
        // A requeued buffer can be returned before AddBuffer itself returns.
        if (kind == .add_in) {
            self.inputs[slot].serial = call.serial;
            self.inputs[slot].queued = true;
        }
        return call;
    }
    /// Returning a Call commits its invocation. The fake must eventually return
    /// its result even if callbacks/timeout/close happen first.
    pub fn next(self: *Session) ?Call {
        if (self.pending != null or self.blocked or self.phase == .closed) return null;
        if (self.closing) return self.cleanup();
        if (self.phase == .opening) {
            if (!self.in_open) return self.issue(.open_in, 0);
            if (!self.out_open) return self.issue(.open_out, 0);
            for (&self.inputs, 0..) |*input, i| {
                if (!input.prepared) return self.issue(.prepare_in, i);
                if (!input.queued) return self.issue(.add_in, i);
            }
            if (!self.started) return self.issue(.start_in, 0);
            self.phase = .ready;
        }
        if (self.phase != .ready) return null;
        for (&self.inputs, 0..) |*input, i| {
            if (!input.queued) return self.issue(.add_in, i);
        }
        while (true) {
            var selected: ?usize = null;
            for (&self.txs, 0..) |*candidate, index| {
                if (!candidate.used or candidate.released) continue;
                if (selected == null or candidate.id < self.txs[selected.?].id) selected = index;
            }
            const i = selected orelse return null;
            const tx = &self.txs[i];
            if (self.reusable[i]) {
                const base = @as(u32, @intCast(tx.id)) << 2;
                _ = self.leases[i].cmpxchgStrong(base, base | 1, .acq_rel, .acquire);
                tx.gate.state.store(if (self.leases[i].load(.acquire) == base | 2) .cancelled else .claimed, .release);
            }
            if (tx.gate.state.load(.acquire) == .queued) _ = tx.gate.claim();
            if (tx.gate.state.load(.acquire) == .cancelled) {
                tx.finish(.cancelled);
                tx.released = true;
                continue;
            }
            if (!tx.prepared) return self.issue(.prepare_out, i);
            if (!tx.send_entered) {
                tx.send_entered = true;
                // Linearization point, before invoking the external API without lock.
                self.ingress_send_id = tx.id;
                return self.issue(.send, i);
            }
            if (tx.returned and tx.send_returned) return self.issue(.unprepare_out, i);
            return null; // one driver-owned output buffer at a time
        }
    }
    fn quarantine(self: *Session) void {
        self.close();
        self.phase = .quarantined;
        self.blocked = true;
    }
    pub fn close(self: *Session) void {
        if (self.phase == .closed) return;
        if (!self.closing and self.parser.reset() == .fault) self.faults += 1;
        self.closing = true;
        if (self.phase != .quarantined) self.phase = .closing;
        for (&self.txs, 0..) |*tx, slot| {
            if (!tx.used or tx.released) continue;
            if (self.reusable[slot]) {
                const result = self.cancelHandle(.{ .generation = self.generation, .slot = slot, .id = @intCast(tx.id) });
                tx.gate.state.store(if (result == .cancelled_before_submit) .cancelled else .claimed, .release);
            }
            if (tx.gate.cancel() == .cancelled_before_submit) {
                tx.finish(.cancelled);
            } else if (!tx.send_entered) {
                tx.finish(.failed_before_submit);
            }
        }
    }
    pub fn retryCleanup(self: *Session) void {
        if (self.closing) self.blocked = false;
    }
    fn cleanup(self: *Session) ?Call {
        if (self.in_open and self.started) return self.issue(.stop_in, 0);
        if (self.in_open and !self.reset_done) return self.issue(.reset_in, 0);
        for (&self.inputs, 0..) |*input, i| {
            if (input.queued) return null;
            if (input.prepared) return self.issue(.unprepare_in, i);
        }
        for (&self.txs, 0..) |*tx, i| {
            if (!tx.used or tx.released) continue;
            if (tx.prepared) {
                if (tx.send_entered and (!tx.send_returned or !tx.returned)) return null;
                return self.issue(.unprepare_out, i);
            }
            tx.released = true;
        }
        if (self.in_open) return self.issue(.close_in, 0);
        if (self.out_open) return self.issue(.close_out, 0);
        if (self.callback_barrier) self.phase = .closed;
        return null;
    }
    pub fn complete(self: *Session, call: Call, result: Result) !void {
        const pending = self.pending orelse return error.NoCall;
        if (!std.meta.eql(pending, call)) return error.WrongCall;
        self.pending = null;
        if (call.kind == .send) {
            const tx = &self.txs[call.slot];
            tx.send_returned = true;
            tx.send_accepted = result == .ok;
            if (result != .ok) tx.delivery_unknown = true;
            tx.finish(if (result == .ok) .submitted else .delivery_unknown);
        }
        if (result != .ok) {
            // .failed models a definite rejection. STILLPLAYING explicitly
            // says the header is still queued; it is not an ownership release.
            if (call.kind == .add_in and result == .failed) self.inputs[call.slot].queued = false;
            if (call.kind == .prepare_out) self.txs[call.slot].finish(.failed_before_submit);
            self.faults += 1;
            self.quarantine();
            return;
        }
        switch (call.kind) {
            .open_in => self.in_open = true,
            .open_out => self.out_open = true,
            .prepare_in => self.inputs[call.slot].prepared = true,
            .add_in => {},
            .start_in => self.started = true,
            .stop_in => self.started = false,
            .prepare_out => self.txs[call.slot].prepared = true,
            .send => {},
            .unprepare_out => {
                self.txs[call.slot].prepared = false;
                self.txs[call.slot].released = true;
            },
            .reset_in => {
                self.reset_done = true;
                self.started = false;
            },
            .unprepare_in => self.inputs[call.slot].prepared = false,
            .close_in => self.in_open = false,
            .close_out => self.out_open = false,
        }
    }
    // Compatibility entry point: existing consumers retain void behavior.
    pub fn outputReturned(self: *Session, generation: u64, id: u64) void {
        _ = self.outputReturnedClassified(generation, id);
    }
    pub fn outputReturnedClassified(self: *Session, generation: u64, id: u64) OutputReturn {
        if (generation != self.generation or self.phase == .closed) {
            self.stale_events += 1;
            return .{ .disposition = .stale };
        }
        for (&self.txs, 0..) |*tx, slot| {
            if (tx.used and tx.id == id and tx.send_entered and !tx.released) {
                const handle: ?Handle = if (self.reusable[slot])
                    .{ .generation = generation, .slot = slot, .id = @intCast(id) }
                else
                    null;
                if (tx.returned) return .{ .disposition = .duplicate, .handle = handle };
                tx.returned = true;
                return .{ .disposition = .accepted, .handle = handle };
            }
        }
        self.stale_events += 1;
        return .{ .disposition = .stale };
    }
    /// Serialized, copied ingress envelope. WinMM does not supply this ticket:
    /// a future native ingress must bind it while the header lease is stable.
    pub fn inputReturned(self: *Session, ticket: InputTicket, bytes: []const u8, damaged: bool) void {
        if (ticket.generation != self.generation or self.phase == .closed) {
            self.stale_events += 1;
            return;
        }
        const slot = ticket.slot;
        if (slot >= self.inputs.len or ticket.serial == 0 or
            self.inputs[slot].serial != ticket.serial or !self.inputs[slot].queued)
        {
            self.stale_events += 1;
            return;
        }
        self.inputs[slot].queued = false;
        if (self.closing) return;
        if (damaged or bytes.len > 1024) {
            _ = self.parser.reset();
            self.faults += 1;
            self.quarantine();
            return;
        }
        for (bytes) |b| {
            if (b == 0xf0) {
                self.fragment_started = self.now;
                self.fragment_send_id = self.ingress_send_id;
            }
            switch (self.parser.feed(b)) {
                .none => {},
                .realtime => self.realtime += 1,
                .fault => {
                    // All framing faults latch closing/quarantine under the actor
                    // lock. A status poll is not the submission/dispatch barrier.
                    self.faults += 1;
                    self.quarantine();
                    return;
                },
                .message => |message| {
                    if (self.message_count == self.messages.len) {
                        self.faults += 1;
                        self.quarantine();
                        return;
                    }
                    const dst = &self.messages[(self.message_head + self.message_count) % self.messages.len];
                    @memcpy(dst.bytes[0..message.len], message);
                    dst.len = message.len;
                    dst.send_id_at_start = self.fragment_send_id;
                    self.message_count += 1;
                },
            }
        }
    }
    pub fn tick(self: *Session, now: u64) void {
        // Virtual monotonic clock. Ignore regressions rather than underflow.
        if (now < self.now) return;
        self.now = now;
        if (self.parser.active and now - self.fragment_started >= self.fragment_timeout) {
            _ = self.parser.reset();
            self.faults += 1;
            self.quarantine();
        }
        if (self.pending != null and now - self.call_started >= self.call_timeout) {
            if (self.pending.?.kind == .send) {
                const tx = &self.txs[self.pending.?.slot];
                tx.delivery_unknown = true;
                tx.finish(.delivery_unknown);
            }
            self.quarantine();
        }
        for (&self.txs) |*tx| {
            if (!tx.used or tx.released or now < tx.deadline) continue;
            if (tx.send_entered) {
                tx.delivery_unknown = true;
                tx.finish(.delivery_unknown);
            }
            self.quarantine();
        }
    }
    /// Fake-only proof: no future callbacks can refer to this context. Native
    /// WinMM has no equivalent call; native reclamation is deliberately open.
    pub fn barrier(self: *Session) !void {
        if (!self.closing or self.pending != null or self.in_open or self.out_open) return error.NotQuiescent;
        for (self.inputs) |input| if (input.prepared or input.queued) return error.NotQuiescent;
        for (self.txs) |tx| if (tx.used and !tx.released) return error.NotQuiescent;
        self.callback_barrier = true;
        self.phase = .closed;
    }
};
pub const Manager = struct {
    allocator: std.mem.Allocator,
    session: ?*Session = null,
    generation: u64 = 0,
    pub fn open(self: *Manager) !*Session {
        if (self.session != null) return error.SessionExists;
        const generation = std.math.add(u64, self.generation, 1) catch return error.GenerationExhausted;
        const session = try self.allocator.create(Session);
        session.* = .{ .generation = generation };
        self.generation = generation;
        self.session = session;
        return session;
    }
    pub fn release(self: *Manager) !void {
        const session = self.session orelse return error.NoSession;
        if (session.phase != .closed or !session.callback_barrier) return error.NotQuiescent;
        self.allocator.destroy(session);
        self.session = null;
    }
};
