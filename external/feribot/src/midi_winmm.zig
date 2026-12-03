// SPDX-License-Identifier: MIT
// Message facade over the existing, unchanged WinMM ownership machine.
const o = @import("session_owner.zig");
const m = @import("midi_transport.zig");
const Allocator = @import("std").mem.Allocator;
const native = @import("probe_winmm.zig");
const identity = @import("identity_probe.zig");
const research = @import("research_backend.zig");
const std = @import("std");
const io = @import("research_io.zig");

// WinMM indices can move across recovery. Re-select only a unique named
// input/output pair and confirm both capability records before opening it.
pub fn namedPair(catalog: *const native.Catalog, name: [32]u16) !native.Pair {
    if (name[0] == 0) return error.PortMissing;
    var input: ?u32 = null;
    var output_id: ?u32 = null;
    for (catalog.inputs[0..catalog.input_count], 0..) |caps, i| {
        if (!std.meta.eql(caps.name, name)) continue;
        if (input != null) return error.AmbiguousPort;
        input = @intCast(i);
    }
    for (catalog.outputs[0..catalog.output_count], 0..) |caps, i| {
        if (!std.meta.eql(caps.name, name)) continue;
        if (output_id != null) return error.AmbiguousPort;
        output_id = @intCast(i);
    }
    return native.select(catalog, input orelse return error.PortMissing, output_id orelse return error.PortMissing);
}

pub fn applicationPair(output_id: u32) !native.Pair {
    const catalog = try native.enumerate(native.systemTable());
    if (output_id >= catalog.output_count) return error.PortMissing;
    return namedPair(&catalog, catalog.outputs[output_id].name);
}

pub fn confirmApplicationReturn(a: Allocator, original: native.Pair) !@import("wire.zig").Identity {
    const api = native.systemTable();
    const deadline = io.GetTickCount64() +| 15000;
    const pair = while (io.GetTickCount64() < deadline) {
        if (native.enumerate(api)) |catalog| {
            if (namedPair(&catalog, original.output_caps.name)) |current| {
                if (!std.meta.eql(current.input_caps, original.input_caps) or
                    !std.meta.eql(current.output_caps, original.output_caps)) return error.PortChanged;
                break current;
            } else |err| if (err != error.PortMissing) return err;
        } else |err| if (err != error.CatalogChanged) return err;
        io.Sleep(100);
    } else return error.PortMissing;

    var permit: identity.Permit = .{};
    var session = try createIdentity(a, api, pair, &permit);
    const worker = try session.worker(a);
    const started = io.GetTickCount64();
    try worker.start();
    defer worker.finish();
    while (true) {
        if (worker.failed()) return error.MidiWorkerFailed;
        session.probe.poll(io.GetTickCount64() - started);
        const waiting = session.probe.outcome == .waiting;
        if (!waiting and session.released()) break;
        worker.wait(io.GetTickCount64() - started, if (waiting) 3000 else std.math.maxInt(u64), null);
    }
    if (session.probe.outcome != .identity) return error.IdentityUnconfirmed;
    return session.probe.identity.?;
}

// A device leaving MIDI mode can disappear before returning the output header.
// Retain any driver-owned allocation and event until the research CLI exits.
pub fn sendRecovery(output_id: u32) !u64 {
    return sendRecoveryChecked(output_id, null);
}

pub fn sendRecoveryChecked(output_id: u32, validate: ?*const fn () callconv(.c) c_int) !u64 {
    const abi = @import("winmm_abi.zig");
    const api = native.systemTable();
    if (output_id >= api.out_count()) return error.OutputPort;
    const event = try io.Event.init();
    var keep_event = false;
    defer if (!keep_event) event.close();
    const Message = struct { bytes: [6]u8 = .{ 0xf0, 0x22, 0x24, 0x35, 0x7d, 0xf7 }, header: abi.Header = .{} };
    const msg = try std.heap.page_allocator.create(Message);
    var owned = false;
    defer if (!owned) std.heap.page_allocator.destroy(msg);
    msg.* = .{};
    msg.header.lpData = &msg.bytes;
    msg.header.dwBufferLength = msg.bytes.len;
    var h: abi.Handle = null;
    if (api.out_open(&h, output_id, @intFromPtr(event.handle), 0, 0x50000) != 0) return error.MidiOpen;
    defer {
        if (owned or api.out_close(h) != 0) keep_event = true;
    }
    if (validate) |check| if (check() == 0) return error.PortChanged;
    const size = @sizeOf(abi.Header);
    if (api.out_prepare(h, &msg.header, size) != 0) return error.MidiPrepare;
    owned = true;
    const submitted_at = io.qpcNow();
    const sent = api.out_send(h, &msg.header, size);
    const deadline = io.qpcNow() +| (try io.qpcFrequency());
    while (true) {
        const rc = api.out_unprepare(h, &msg.header, size);
        if (rc == 0) owned = false;
        if (rc != abi.still_playing or io.qpcNow() >= deadline) break;
        if (!event.wait(1000)) break;
    }
    if (sent != 0) return error.MidiSend;
    return submitted_at;
}

pub const Worker = struct {
    session: *o.Owner,
    work: io.Event,
    client: io.Event,
    timer: ?io.QueryTimer,
    stopping: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,
    pub fn failed(self: *Worker) bool {
        return self.session.worker_failed.load(.acquire);
    }
    pub fn nextDeadline(self: *Worker, now: u64) ?u64 {
        return self.session.nextDeadline(now);
    }

    // Call before starting the worker. Late callbacks retain both event handles.
    pub fn create(a: Allocator, session: *o.Owner, precise_query: bool) !*Worker {
        const self = try a.create(Worker);
        errdefer a.destroy(self);
        const work = try io.Event.init();
        errdefer work.close();
        const client = try io.Event.init();
        errdefer client.close();
        const timer = if (precise_query) try io.QueryTimer.init() else null;
        errdefer if (timer) |t| t.close();
        if (precise_query) session.query_clock = .{ .now = io.qpcNow, .frequency = try io.qpcFrequency() };
        self.* = .{ .session = session, .work = work, .client = client, .timer = timer };
        session.wake = .{ .context = self, .notify = notify };
        return self;
    }
    fn notify(ctx: *anyopaque, worker: bool, client: bool) void {
        const self: *Worker = @ptrCast(@alignCast(ctx));
        if (worker) self.work.signal();
        if (client) self.signalClient();
    }
    pub fn signalClient(self: *Worker) void {
        self.client.signal();
    }
    pub fn start(self: *Worker) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }
    fn run(self: *Worker) void {
        while (!self.stopping.load(.acquire)) {
            const worked = self.session.step() catch {
                self.session.worker_failed.store(true, .release);
                self.signalClient();
                return;
            };
            if (!worked) _ = self.work.wait(0xffffffff);
        }
    }
    pub fn wait(self: *Worker, now: u64, due: u64, precise: ?u64) void {
        const timeout: u32 = if (due == std.math.maxInt(u64)) 0xffffffff else @intCast(@min(due -| now, 0xfffffffe));
        if (precise) |remaining| {
            _ = self.timer.?.wait(self.client, remaining, timeout);
        } else {
            _ = self.client.wait(timeout);
        }
    }
    pub fn finish(self: *Worker) void {
        self.stopping.store(true, .release);
        self.work.signal();
        self.thread.join();
        if (self.timer) |timer| timer.close();
    }
};

// The worker drives native open after creation. Its callbacks retain the
// backend address, so successful native sessions use process-lifetime storage.
pub const IdentitySession = struct {
    probe: identity.Probe,
    backend: *native.Backend,

    pub fn worker(self: IdentitySession, a: Allocator) !*Worker {
        return Worker.create(a, owner(self.probe.owner.context), false);
    }
    pub fn released(self: IdentitySession) bool {
        return self.probe.owner.status().resources_released;
    }
    pub fn lastBoundaryCode(self: IdentitySession) u32 {
        return self.backend.last_raw.load(.acquire);
    }
};

pub fn createIdentity(allocator: Allocator, api: native.Table, pair: native.Pair, permit: *identity.Permit) !IdentitySession {
    const backend = try allocator.create(native.Backend);
    errdefer allocator.destroy(backend);
    backend.* = .{ .table = api, .pair = pair };
    return .{ .probe = try identityProbe(allocator, backend.api(), permit), .backend = backend };
}

pub fn identityProbe(a: Allocator, api: o.Api, permit: *identity.Permit) !identity.Probe {
    if (permit.used.swap(true, .acq_rel)) return error.OneSessionOnly;
    return .{ .owner = .{ .context = try o.Owner.createIdentityOnly(a, api), .vtable = &identity_table } };
}
const identity_table = blk: {
    var t = table;
    t.send = sendIdentity;
    break :blk t;
};
fn sendIdentity(ctx: *anyopaque, id: u64, bytes: []const u8, deadline: u64) !m.Handle {
    if (id != 1 or !std.mem.eql(u8, bytes, &@import("identity_protocol.zig").query)) return error.IdentityOnly;
    return owner(ctx).submitIdentity(deadline);
}
pub const ResearchSession = struct {
    worker_owner: *o.Owner,
    messages: m.Interface,
    pub fn worker(self: ResearchSession, a: Allocator, precise: bool, limit: ?usize, journal: *@import("research_journal.zig").Journal) !*Worker {
        if (limit) |n| self.worker_owner.retention_limit = n;
        try self.worker_owner.attachResearchJournal(journal);
        return Worker.create(a, self.worker_owner, precise);
    }
    pub fn log(self: ResearchSession) !@import("scenario_journal.zig").Journal {
        return scenarioLog(self.worker_owner);
    }
    pub fn traceStatus(self: ResearchSession) o.Owner.Status {
        return self.worker_owner.status();
    }
    pub fn traceOutput(self: ResearchSession, h: m.Handle) ?o.Owner.OutputStatus {
        return self.worker_owner.outputStatus(h);
    }
};

pub fn createResearch(allocator: Allocator, api: native.Table, pair: native.Pair, gate: research.Gate) !ResearchSession {
    const backend = try allocator.create(research.Backend);
    errdefer allocator.destroy(backend);
    backend.* = .{ .table = api, .pair = pair, .gate = gate };
    const value = try o.Owner.createResearch(allocator, backend.api());
    return .{ .worker_owner = value, .messages = wrap(value) };
}
fn owner(ctx: *anyopaque) *o.Owner {
    return @ptrCast(@alignCast(ctx));
}
pub fn wrap(value: *o.Owner) m.Interface {
    return .{ .context = value, .vtable = &table };
}
const table: m.Interface.VTable = .{
    .status = status,
    .send = send,
    .completion = completion,
    .message = message,
    .output = output,
    .tick = tick,
    .close = close,
    .disconnected = disconnected,
    .exchange_wait = exchangeWait,
    .detached_send = detachedSend,
};
fn status(ctx: *anyopaque) m.Status {
    const s = owner(ctx).status();
    return .{ .generation = s.generation, .phase = switch (s.phase) {
        .opening => .opening,
        .ready => .ready,
        .closing => .closing,
        .quarantined => .failed,
        .closed => .closed,
    }, .failed = s.faults != 0 or s.unresolved_raw != null or s.phase == .quarantined, .resources_released = !s.input_open and !s.output_open and s.pending == null and s.unresolved_raw == null };
}
fn send(ctx: *anyopaque, id: u64, bytes: []const u8, deadline: u64) !m.Handle {
    return owner(ctx).submitResearch(id, bytes, deadline);
}
fn completion(ctx: *anyopaque) ?m.Completion {
    const c = owner(ctx).takeCompletion() orelse return null;
    return .{ .request_id = c.request_id, .handle = c.handle, .outcome = c.outcome, .delivery_unknown = c.delivery_unknown, .accepted = c.api_accepted, .locally_completed = c.buffer_returned, .resources_released = c.released };
}
fn message(ctx: *anyopaque) ?m.Message {
    return owner(ctx).takeMessage();
}
fn output(ctx: *anyopaque, h: m.Handle) ?m.OutputStatus {
    const s = owner(ctx).outputStatus(h) orelse return null;
    return .{ .started = s.call_entered, .accepted = s.api_accepted, .locally_completed = s.buffer_returned, .resources_released = s.released, .delivery_unknown = s.delivery_unknown };
}
fn tick(ctx: *anyopaque, now: u64) void {
    owner(ctx).tick(now);
}
fn close(ctx: *anyopaque) void {
    owner(ctx).close();
}
fn disconnected(ctx: *anyopaque) void {
    owner(ctx).disconnected();
}
fn exchangeWait(ctx: *anyopaque, now: u64) ?u64 {
    const value = owner(ctx);
    if (value.query_clock != null) return value.queryRemaining100ns();
    const start = value.inputStartedAt() orelse return null;
    return ((start +| value.first_exchange_delay_ms) -| now) *| 10_000;
}
fn detachedSend(ctx: *anyopaque, h: m.Handle) bool {
    if (!owner(ctx).worker_failed.load(.acquire)) return false;
    const s = owner(ctx).status();
    if (s.unresolved_raw != 6) return false;
    const call = s.pending orelse return false;
    if (call.generation != h.generation) return false;
    return switch (call.kind) {
        .prepare_out, .send, .unprepare_out => call.slot == h.slot,
        .add_in, .stop_in, .reset_in, .unprepare_in, .close_in, .close_out => true,
        else => false,
    };
}
pub fn scenarioLog(value: *o.Owner) !@import("scenario_journal.zig").Journal {
    const trace = value.trace orelse return error.JournalNotAttached;
    return trace.scenarioLog();
}
