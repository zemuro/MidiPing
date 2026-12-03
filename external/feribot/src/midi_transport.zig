// SPDX-License-Identifier: MIT
// Message-level contract. Tokens are opaque to clients, including their slot.
pub const Handle = struct { generation: u64, slot: usize, id: u32 };
pub const Outcome = enum { none, cancelled, failed_before_submit, submitted, delivery_unknown };
pub const Message = struct { send_id_at_start: u64 = 0, bytes: [1024]u8 = undefined, len: usize = 0 };
pub const Completion = struct {
    request_id: u64,
    handle: Handle,
    outcome: Outcome,
    delivery_unknown: bool,
    accepted: bool,
    locally_completed: bool,
    resources_released: bool,
};
pub const OutputStatus = struct { started: bool = false, accepted: bool, locally_completed: bool, resources_released: bool, delivery_unknown: bool };
pub const Status = struct {
    generation: u64,
    phase: enum { opening, ready, closing, failed, closed },
    failed: bool,
    resources_released: bool,
};
pub const Interface = struct {
    context: *anyopaque,
    vtable: *const VTable,
    pub const VTable = struct {
        status: *const fn (*anyopaque) Status,
        send: *const fn (*anyopaque, u64, []const u8, u64) anyerror!Handle,
        completion: *const fn (*anyopaque) ?Completion,
        message: *const fn (*anyopaque) ?Message,
        output: *const fn (*anyopaque, Handle) ?OutputStatus,
        tick: *const fn (*anyopaque, u64) void,
        close: *const fn (*anyopaque) void,
        disconnected: *const fn (*anyopaque) void,
        // Remaining readiness guard, in 100ns units; null until input is started.
        exchange_wait: *const fn (*anyopaque, u64) ?u64,
        detached_send: *const fn (*anyopaque, Handle) bool,
    };
    // send copies bytes before returning. Message is returned by value.
    // Local completion is never a device acknowledgement.
    pub fn submitResearch(self: Interface, id: u64, bytes: []const u8, deadline: u64) !Handle {
        return self.vtable.send(self.context, id, bytes, deadline);
    }
    pub fn submitSynthetic(self: Interface, id: u64, bytes: []const u8, deadline: u64) !Handle {
        return self.submitResearch(id, bytes, deadline);
    }
    pub fn status(self: Interface) Status {
        return self.vtable.status(self.context);
    }
    pub fn takeCompletion(self: Interface) ?Completion {
        return self.vtable.completion(self.context);
    }
    pub fn takeMessage(self: Interface) ?Message {
        return self.vtable.message(self.context);
    }
    pub fn outputStatus(self: Interface, h: Handle) ?OutputStatus {
        return self.vtable.output(self.context, h);
    }
    pub fn tick(self: Interface, now: u64) void {
        self.vtable.tick(self.context, now);
    }
    pub fn close(self: Interface) void {
        self.vtable.close(self.context);
    }
    pub fn disconnected(self: Interface) void {
        self.vtable.disconnected(self.context);
    }
    pub fn exchangeWait100ns(self: Interface, now: u64) ?u64 {
        return self.vtable.exchange_wait(self.context, now);
    }
    pub fn detachedSend(self: Interface, h: Handle) bool {
        return self.vtable.detached_send(self.context, h);
    }
};
