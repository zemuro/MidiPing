// SPDX-License-Identifier: MIT
const std = @import("std");
const o = @import("midi_transport.zig");
const w = @import("wire.zig");
pub const Permit = struct { used: std.atomic.Value(bool) = .init(false) };
pub const Outcome = enum { waiting, identity, timeout, failed, disconnected };
pub const Probe = struct {
    owner: o.Interface,
    outcome: Outcome = .waiting,
    identity: ?w.Identity = null,
    response: ?o.Message = null,
    handle: ?o.Handle = null,
    accepted: bool = false,
    buffer_returned: bool = false,
    delivery_unknown: bool = false,
    now: u64 = 0,
    // All virtual/native times are elapsed since process probe start.
    pub fn disconnected(self: *Probe) void {
        if (self.outcome == .waiting or self.outcome == .identity) self.outcome = .disconnected;
        self.owner.disconnected();
    }
    pub fn poll(self: *Probe, now: u64) void {
        if (now < self.now) return;
        self.now = now;
        self.owner.tick(now);
        const state = self.owner.status();
        if (state.failed) {
            if (self.outcome == .waiting or self.outcome == .identity) self.outcome = .failed;
            self.owner.close();
        }
        if (self.handle) |handle| {
            if (self.owner.outputStatus(handle)) |tx| {
                self.accepted = tx.accepted;
                self.buffer_returned = tx.locally_completed;
                self.delivery_unknown = self.delivery_unknown or tx.delivery_unknown;
                if (tx.delivery_unknown and (self.outcome == .waiting or self.outcome == .identity)) self.outcome = .failed;
            }
        }
        // Deadline wins over a response merely waiting in the queue at deadline.
        if (now >= 3000 and self.outcome == .waiting) {
            self.outcome = .timeout;
            self.owner.close();
        }
        if (self.handle == null) while (self.owner.takeMessage() != null) {};
        if (self.outcome == .waiting and self.handle == null and state.phase == .ready) {
            self.handle = self.owner.submitResearch(1, &@import("identity_protocol.zig").query, 3000) catch {
                self.outcome = .failed;
                self.owner.close();
                return;
            };
        }
        while (self.owner.takeMessage()) |message| {
            if (self.outcome != .waiting) continue;
            // An unsolicited pre-query reply cannot establish success.
            const handle = self.handle orelse continue;
            const tx = self.owner.outputStatus(handle) orelse continue;
            if (!tx.started or message.send_id_at_start != handle.id) continue;
            self.response = message;
            const decoded = w.decode(message.bytes[0..message.len]) catch {
                self.outcome = .failed;
                self.owner.close();
                continue;
            };
            self.identity = w.identity(&decoded) catch {
                self.outcome = .failed;
                self.owner.close();
                continue;
            };
            self.outcome = .identity;
            self.owner.close();
        }
        if (self.outcome != .waiting) self.owner.close();
        // Do not consume completion: outputStatus remains observable until exit.
    }
};
