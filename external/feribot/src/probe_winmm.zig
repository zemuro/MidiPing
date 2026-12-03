// SPDX-License-Identifier: MIT
// Real ABI declarations; tests inject Table and never call systemTable().
const std = @import("std");
const o = @import("session_owner.zig");
const abi = o.abi;
const query = @import("identity_protocol.zig").query;
const ports = @import("midi_ports.zig");
pub const InCaps = extern struct {
    mid: u16 align(1) = 0,
    pid: u16 align(1) = 0,
    version: u32 align(1) = 0,
    name: [32]u16 align(1) = .{0} ** 32,
    support: u32 align(1) = 0,
};
pub const OutCaps = extern struct {
    mid: u16 align(1) = 0,
    pid: u16 align(1) = 0,
    version: u32 align(1) = 0,
    name: [32]u16 align(1) = .{0} ** 32,
    technology: u16 align(1) = 0,
    voices: u16 align(1) = 0,
    notes: u16 align(1) = 0,
    channels: u16 align(1) = 0,
    support: u32 align(1) = 0,
};
comptime {
    if (@sizeOf(InCaps) != 76 or @sizeOf(OutCaps) != 84) @compileError("caps ABI size");
}
pub const Table = struct {
    in_count: *const fn () callconv(.winapi) u32,
    out_count: *const fn () callconv(.winapi) u32,
    in_caps: *const fn (usize, *InCaps, u32) callconv(.winapi) u32,
    out_caps: *const fn (usize, *OutCaps, u32) callconv(.winapi) u32,
    in_open: abi.OpenFn,
    out_open: abi.OpenFn,
    in_prepare: abi.HeaderFn,
    in_add: abi.HeaderFn,
    in_unprepare: abi.HeaderFn,
    out_prepare: abi.HeaderFn,
    out_send: abi.HeaderFn,
    out_unprepare: abi.HeaderFn,
    in_start: abi.DeviceFn,
    in_stop: abi.DeviceFn,
    in_reset: abi.DeviceFn,
    in_close: abi.DeviceFn,
    out_close: abi.DeviceFn,
};
extern "winmm" fn midiInGetNumDevs() callconv(.winapi) u32;
extern "winmm" fn midiOutGetNumDevs() callconv(.winapi) u32;
extern "winmm" fn midiInGetDevCapsW(usize, *InCaps, u32) callconv(.winapi) u32;
extern "winmm" fn midiOutGetDevCapsW(usize, *OutCaps, u32) callconv(.winapi) u32;
extern "winmm" fn midiInOpen(*abi.Handle, u32, usize, usize, u32) callconv(.winapi) u32;
extern "winmm" fn midiOutOpen(*abi.Handle, u32, usize, usize, u32) callconv(.winapi) u32;
extern "winmm" fn midiInPrepareHeader(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiInAddBuffer(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiInUnprepareHeader(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiOutPrepareHeader(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiOutLongMsg(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiOutUnprepareHeader(abi.Handle, *abi.Header, u32) callconv(.winapi) u32;
extern "winmm" fn midiInStart(abi.Handle) callconv(.winapi) u32;
extern "winmm" fn midiInStop(abi.Handle) callconv(.winapi) u32;
extern "winmm" fn midiInReset(abi.Handle) callconv(.winapi) u32;
extern "winmm" fn midiInClose(abi.Handle) callconv(.winapi) u32;
extern "winmm" fn midiOutClose(abi.Handle) callconv(.winapi) u32;
pub fn systemTable() Table {
    if (@import("builtin").is_test) @compileError("real WinMM forbidden in tests");
    return .{ .in_count = midiInGetNumDevs, .out_count = midiOutGetNumDevs, .in_caps = midiInGetDevCapsW, .out_caps = midiOutGetDevCapsW, .in_open = midiInOpen, .out_open = midiOutOpen, .in_prepare = midiInPrepareHeader, .in_add = midiInAddBuffer, .in_unprepare = midiInUnprepareHeader, .out_prepare = midiOutPrepareHeader, .out_send = midiOutLongMsg, .out_unprepare = midiOutUnprepareHeader, .in_start = midiInStart, .in_stop = midiInStop, .in_reset = midiInReset, .in_close = midiInClose, .out_close = midiOutClose };
}
pub const Catalog = struct {
    inputs: [128]InCaps = undefined,
    outputs: [128]OutCaps = undefined,
    input_count: usize = 0,
    output_count: usize = 0,

    // Returned name borrows scratch until the caller reuses it. The native
    // capability snapshot stays intact for revalidation immediately before open.
    pub fn port(self: *const Catalog, direction: ports.Direction, index: u32, scratch: *[96]u8) ?ports.Port {
        const name: [32]u16 align(2) = switch (direction) {
            .input => if (index < self.input_count) self.inputs[index].name else return null,
            .output => if (index < self.output_count) self.outputs[index].name else return null,
        };
        const end = std.mem.indexOfScalar(u16, &name, 0) orelse name.len;
        const len = std.unicode.utf16LeToUtf8(scratch, name[0..end]) catch
            return .{ .index = index, .name = "<invalid name>" };
        return .{ .index = index, .name = scratch[0..len] };
    }
};
pub fn enumerate(api: Table) !Catalog {
    var result: Catalog = .{};
    result.input_count = api.in_count();
    result.output_count = api.out_count();
    if (result.input_count > 128 or result.output_count > 128) return error.TooManyPorts;
    for (result.inputs[0..result.input_count], 0..) |*caps, i| {
        caps.* = .{};
        if (api.in_caps(i, caps, @sizeOf(InCaps)) != 0) return error.CatalogChanged;
    }
    for (result.outputs[0..result.output_count], 0..) |*caps, i| {
        caps.* = .{};
        if (api.out_caps(i, caps, @sizeOf(OutCaps)) != 0) return error.CatalogChanged;
    }
    if (api.in_count() != result.input_count or api.out_count() != result.output_count) return error.CatalogChanged;
    return result;
}
pub const Pair = struct { input_count: usize, output_count: usize, input: u32, output: u32, input_caps: InCaps, output_caps: OutCaps };
pub fn select(catalog: *const Catalog, input: ?u32, output: ?u32) !Pair {
    const selected = try ports.select(catalog.input_count, catalog.output_count, input, output);
    const i = selected.input;
    const j = selected.output;
    return .{ .input_count = catalog.input_count, .output_count = catalog.output_count, .input = i, .output = j, .input_caps = catalog.inputs[i], .output_caps = catalog.outputs[j] };
}
pub fn validate(api: Table, pair: Pair) !void {
    const input_count = api.in_count();
    const output_count = api.out_count();
    if (pair.input >= input_count or pair.output >= output_count) return error.PortMissing;
    if (input_count != pair.input_count or output_count != pair.output_count) return error.CatalogChanged;
    var i: InCaps = .{};
    var j: OutCaps = .{};
    if (api.in_caps(pair.input, &i, @sizeOf(InCaps)) != 0 or api.out_caps(pair.output, &j, @sizeOf(OutCaps)) != 0) return error.PortMissing;
    if (!std.meta.eql(i, pair.input_caps) or !std.meta.eql(j, pair.output_caps)) return error.CatalogChanged;
}
// Immutable selection + a one-shot command gate, not a lifecycle scheduler.
pub const Backend = struct {
    table: Table,
    pair: Pair,
    sent: bool = false,
    last_raw: std.atomic.Value(u32) = .init(0),
    pub fn api(self: *Backend) o.Api {
        return .{ .user = self, .invoke = invoke };
    }
    fn reject(self: *Backend, code: u32) o.Reply {
        self.last_raw.store(code, .release);
        return .{ .raw_result = code };
    }
    fn invoke(user: *anyopaque, r: o.Request) o.Reply {
        const self: *Backend = @ptrCast(@alignCast(user));
        var opened: abi.Handle = null;
        const size = @sizeOf(abi.Header);
        if (r.call.kind == .open_in or r.call.kind == .open_out) {
            validate(self.table, self.pair) catch {
                self.last_raw.store(0xffff0101, .release); // local rejection, no WinMM call
                return .{ .result = .failed };
            };
        }
        if (r.call.kind == .prepare_out or r.call.kind == .send) {
            const h = r.header orelse return self.reject(0xffff0001);
            if (h.lpData == null or h.dwBufferLength != query.len or !std.mem.eql(u8, h.lpData.?[0..query.len], &query)) return self.reject(0xffff0001);
            if (self.sent) return self.reject(0xffff0002);
            if (r.call.kind == .send) self.sent = true; // consume even on unknown failure
        }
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
        self.last_raw.store(raw, .release);
        return .{ .raw_result = raw, .opened = opened };
    }
};
