// SPDX-License-Identifier: MIT
// Separate fixed-experiment backend. Does not relax the identity probe backend.
const o = @import("session_owner.zig");
const n = @import("probe_winmm.zig");
pub const Gate = @import("research_gate.zig").Gate;
pub const Backend = struct {
    table: n.Table,
    pair: n.Pair,
    gate: Gate,
    pub fn api(self: *Backend) o.Api {
        return .{ .user = self, .invoke = invoke };
    }
    fn invoke(user: *anyopaque, r: o.Request) o.Reply {
        const self: *Backend = @ptrCast(@alignCast(user));
        if (r.call.kind == .open_in or r.call.kind == .open_out)
            n.validate(self.table, self.pair) catch return .{ .result = .failed };
        if (r.call.kind == .prepare_out or r.call.kind == .send) {
            const header = r.header orelse return .{ .result = .failed };
            if (header.lpData == null or header.dwBufferLength > 1024 or
                !self.gate.check(header.lpData.?[0..header.dwBufferLength], r.call.kind == .send)) return .{ .result = .failed };
        }
        var opened: o.abi.Handle = null;
        const size = @sizeOf(o.abi.Header);
        const raw = switch (r.call.kind) {
            .open_in => self.table.in_open(&opened, self.pair.input, @intFromPtr(&o.callback), r.instance, 0x30000),
            .open_out => self.table.out_open(&opened, self.pair.output, @intFromPtr(&o.callback), r.instance, 0x30000),
            .prepare_in => self.table.in_prepare(r.input, r.header.?, size),
            .add_in => self.table.in_add(r.input, r.header.?, size),
            .start_in => self.table.in_start(r.input),
            .stop_in => self.table.in_stop(r.input),
            .reset_in => self.table.in_reset(r.input),
            .unprepare_in => self.table.in_unprepare(r.input, r.header.?, size),
            .close_in => self.table.in_close(r.input),
            .prepare_out => self.table.out_prepare(r.output, r.header.?, size),
            .send => self.table.out_send(r.output, r.header.?, size),
            .unprepare_out => self.table.out_unprepare(r.output, r.header.?, size),
            .close_out => self.table.out_close(r.output),
        };
        return .{ .raw_result = raw, .opened = opened };
    }
};
