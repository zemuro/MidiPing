// SPDX-License-Identifier: MIT
const std = @import("std");
const midi = @import("rowin_midi.zig");
const feribot = @import("feribot");
const allocator = std.heap.page_allocator;
var app_io: std.Io = undefined;
var catalog_cache: feribot.ports.Catalog = .{};
fn midi_catalog_refresh() callconv(.c) c_int {
    catalog_cache = feribot.ports.enumerate(feribot.ports.systemTable()) catch {
        catalog_cache = .{};
        return 0;
    };
    return 1;
}
fn midi_catalog_count(incoming: c_int) callconv(.c) u32 {
    return @intCast(if (incoming != 0) catalog_cache.input_count else catalog_cache.output_count);
}
fn midi_catalog_name(incoming: c_int, index: u32, name: *[32]u16) callconv(.c) c_int {
    if (index >= midi_catalog_count(incoming)) return 0;
    name.* = if (incoming != 0) catalog_cache.inputs[index].name else catalog_cache.outputs[index].name;
    name[31] = 0;
    return 1;
}
extern fn run_window() c_int;
comptime {
    if (!@import("builtin").is_test) {
        _ = @import("midi_ping_scsi.zig");
        @export(&midi_catalog_refresh, .{ .name = "midi_catalog_refresh" });
        @export(&midi_catalog_count, .{ .name = "midi_catalog_count" });
        @export(&midi_catalog_name, .{ .name = "midi_catalog_name" });
        @export(&br25_digest, .{ .name = "br25_digest" });
        @export(&midi_named_identity, .{ .name = "midi_named_identity" });
        @export(&midi_ping, .{ .name = "midi_ping" });
        @export(&midi_quick_identity, .{ .name = "midi_quick_identity" });
        @export(&midi_last_report, .{ .name = "midi_last_report" });
    }
}
fn br25_digest(bytes: [*]const u8, len: usize, out: *[65]u8) callconv(.c) void {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes[0..len], &hash, .{});
    out[0..64].* = std.fmt.bytesToHex(hash, .lower);
    out[64] = 0;
}
pub fn main(init: std.process.Init) !u8 {
    app_io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const worker_args = args.len == 4 or args.len == 5;
    const trace = worker_args and std.mem.eql(u8, args[1], "--callback-identity-worker");
    if (worker_args and (trace or std.mem.eql(u8, args[1], "--identity-worker") or std.mem.eql(u8, args[1], "--quick-identity-worker"))) {
        english = args.len == 5 and std.mem.eql(u8, args[4], "en");
        const input = try std.fmt.parseInt(u32, args[2], 10);
        const output = try std.fmt.parseInt(u32, args[3], 10);
        probe(input, output, std.mem.eql(u8, args[1], "--quick-identity-worker"), trace) catch |err| describeFailure(err);
        if (trace) append("\r\n{s}", .{std.mem.span(midi_callback_trace())});
        try std.Io.File.stdout().writeStreamingAll(init.io, &.{@intFromBool(named_identity)});
        try std.Io.File.stdout().writeStreamingAll(init.io, report[0..used]);
        return 0;
    }
    return @intCast(run_window());
}
const expected = [_]u8{ 0xf0, 0x00, 0x32, 0x45, 0, 0, 0, 0x40, 0x7f, 0xf7 };
var report: [16384:0]u8 = undefined;
var used: usize = 0;
var named_identity = false;
var english = false;

export fn midi_set_english(enabled: c_int) void {
    english = enabled != 0;
}

fn appendLocalized(comptime ru: []const u8, comptime en: []const u8, args: anytype) void {
    if (english) append(en, args) else append(ru, args);
}
fn midi_named_identity() callconv(.c) c_int {
    return @intFromBool(named_identity);
}

fn append(comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(report[used..], fmt, args) catch return;
    used += s.len;
    report[used] = 0;
}

fn hex(bytes: []const u8) void {
    for (bytes, 0..) |b, i| append("{s}{X:0>2}", .{ if (i == 0) "" else " ", b });
}

fn wire(direction: u8, bytes: []const u8) !void {
    if (direction == '>' and !std.mem.eql(u8, bytes, &expected)) return error.UnexpectedRequest;
    append("{s} ({d} B)  ", .{ if (direction == '>') "TX" else "RX", bytes.len });
    hex(bytes);
    append("\r\n", .{});
}

const ProbeOwner = @FieldType(feribot.identity.Probe, "owner");
const MessageFn = @FieldType(ProbeOwner.VTable, "message");
var read_message: MessageFn = undefined;
var received_messages: usize = 0;
fn observeMessage(ctx: *anyopaque) @typeInfo(@typeInfo(MessageFn).pointer.child).@"fn".return_type.? {
    const message = read_message(ctx);
    if (message != null) received_messages += 1;
    return message;
}

extern fn midi_callback_trace() [*:0]const u8;
const Table = feribot.ports.Table;
const HeaderPtr = @typeInfo(@typeInfo(@FieldType(Table,"out_send")).pointer.child).@"fn".params[1].type.?;
extern fn traceInputOpen(*?*anyopaque,u32,usize,usize,u32) callconv(.winapi) u32;
extern fn midiPingStartInput(?*anyopaque) callconv(.winapi) u32;
extern fn traceReset(?*anyopaque) callconv(.winapi) u32;
extern fn traceSend(?*anyopaque,HeaderPtr,u32) callconv(.winapi) u32;

fn probe(input: u32, output: u32, quick: bool, trace: bool) !void {
    if (input >= 128 or output >= 128) return error.PortMissing;
    var api = feribot.ports.systemTable();
    api.in_start = midiPingStartInput;
    if (trace) {
        api.in_open = traceInputOpen;
        api.in_reset = traceReset;
        api.out_send = traceSend;
    }
    const catalog = try feribot.ports.enumerate(api);
    const pair = try feribot.ports.select(&catalog, input, output);
    var permit: feribot.identity.Permit = .{};
    var session = try feribot.midi.createIdentity(allocator, api, pair, &permit);
    var observed = session.probe.owner.vtable.*;
    read_message = observed.message;
    observed.message = observeMessage;
    session.probe.owner.vtable = &observed;
    const worker = try session.worker(allocator);
    const start = feribot.clock();
    try worker.start();
    defer worker.finish();
    var started = false;
    defer append("\r\nIN={d} OUT={d} ms={d} started={} accepted={} buffer_returned={} rx_messages={d} matched_rx={} outcome={s}\r\n", .{
        input, output, feribot.clock()-start, started, session.probe.accepted, session.probe.buffer_returned,
        received_messages, session.probe.response != null, @tagName(session.probe.outcome),
    });
    while (true) {
        if (worker.failed()) return error.MidiWorkerFailed;
        const elapsed = feribot.clock() - start;
        session.probe.poll(elapsed);
        if (session.probe.handle) |handle| {
            if (session.probe.owner.outputStatus(handle)) |tx| started = started or tx.started;
        }
        if (session.probe.outcome != .waiting and session.released()) break;
        const deadline: u64 = if (quick and session.probe.outcome == .waiting) 500 else if (session.probe.outcome == .waiting) 3000 else 6000;
        if (elapsed >= 6000 or (quick and elapsed >= deadline)) return error.Timeout;
        worker.wait(elapsed, deadline, null);
    }
    if (session.probe.handle != null) try wire('>', &feribot.query);
    const message = session.probe.response orelse {
        if (session.probe.outcome == .timeout) return error.Timeout;
        return error.MidiExchange;
    };
    const bytes = message.bytes[0..message.len];
    try wire('<', bytes);
    var buf: [2048]u8 = undefined;
    const payload = try midi.decode(bytes, .identity, &buf);
    if (session.probe.delivery_unknown or session.probe.owner.status().failed) return error.MidiExchange;
    const name = std.mem.trimEnd(u8, payload, "\x00");
    named_identity = name.len > 0;
    for (name) |b| if (b < 32 or b > 126) {
        named_identity = false;
        break;
    };
    describe(payload);
}

fn describe(payload: []const u8) void {
    if (payload.len == 0) {
        appendLocalized("Получен пустой ответ 0x11, совпадающий с запросом (возможно MIDI-эхо).", "Received an empty 0x11 reply matching the request (possible MIDI echo).", .{});
        return;
    }
    appendLocalized("Ответ 0x11 · контрольная сумма верна\r\nДанные ({d} Б)  ", "Reply 0x11 · checksum valid\r\nData ({d} B)  ", .{payload.len});
    hex(payload);
    append("\r\nASCII  ", .{});
    for (payload) |b| append("{c}", .{if (b >= 32 and b <= 126) b else @as(u8, '.')});
}

fn describeFailure(err: anyerror) void {
    switch (err) {
        error.Timeout => appendLocalized("За 3 секунды обмен не завершился.", "The exchange did not finish within 3 seconds.", .{}),
        error.Checksum => appendLocalized("Контрольная сумма ответа не совпала.", "The reply checksum did not match.", .{}),
        error.Frame, error.Length => appendLocalized("Полученные данные не распознаны как ответ M-UPGRADE 0x11.", "The received data was not recognized as an M-UPGRADE 0x11 reply.", .{}),
        else => appendLocalized("Ошибка MIDI ({s}). Проверьте подключение и доступность портов.", "MIDI error ({s}). Check the connection and port availability.", .{@errorName(err)}),
    }
}

fn ping(input: u32, output: u32, quick: bool) !void {
    // Feribot retains callback-owned memory for process lifetime. Isolate each
    // session so repeated pings do not accumulate handles in the GUI.
    const exe = try std.process.executablePathAlloc(app_io, allocator);
    defer allocator.free(exe);
    try pingWorker(app_io, exe, input, output, quick);
}

fn pingWorker(io: std.Io, exe: []const u8, input: u32, output: u32, quick: bool) !void {
    var in_text: [12]u8 = undefined;
    var out_text: [12]u8 = undefined;
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ exe, if (quick) "--quick-identity-worker" else "--identity-worker", try std.fmt.bufPrint(&in_text, "{d}", .{input}), try std.fmt.bufPrint(&out_text, "{d}", .{output}), if (english) "en" else "ru" },
        .stdout_limit = .limited(report.len),
        .stderr_limit = .limited(65536),
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(if (quick) 1200 else 12000) } },
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0 or result.stdout.len < 1 or result.stdout[0] > 1 or result.stdout.len > report.len) return error.MidiWorkerFailed;
    append("{s}", .{result.stdout[1..]});
    named_identity = result.stdout[0] == 1;
}

fn midi_ping(input: u32, output: u32) callconv(.c) [*:0]const u8 {
    used = 0;
    named_identity = false;
    report[0] = 0;
    ping(input, output, false) catch |err| describeFailure(err);
    return &report;
}
fn midi_quick_identity(input: u32, output: u32) callconv(.c) c_int {
    used = 0;
    named_identity = false;
    report[0] = 0;
    ping(input, output, true) catch |err| { describeFailure(err); return 0; };
    return @intFromBool(named_identity);
}
fn midi_last_report() callconv(.c) [*:0]const u8 {
    return &report;
}

test "Pong reports a synthetic identity and rejects an altered checksum" {
    var buf: [64]u8 = undefined;
    var packet: [64]u8 = undefined;
    const raw = try std.fmt.hexToBytes(&packet, "f00032455801000022451a3d6a524a5324543e41011306000000000000000000000000000000201ff7");
    used = 0;
    try wire('>', &expected);
    try wire('<', raw);
    const data = try midi.decode(raw, .identity, &buf);
    describe(data);
    try std.testing.expect(std.mem.indexOf(u8, report[0..used], "RX (41 B)  F0 00 32 45") != null);
    try std.testing.expect(std.mem.indexOf(u8, report[0..used], "ASCII  ") != null);
    raw[raw.len - 2] ^= 1;
    try std.testing.expectError(error.Checksum, midi.decode(raw, .identity, &buf));
    try std.testing.expectError(error.UnexpectedRequest, wire('>', raw));
}

test "Feribot identity request and zero-padded model" {
    try std.testing.expectEqualSlices(u8, &expected, &feribot.query);
    var packet: [41]u8 = undefined;
    const raw = try std.fmt.hexToBytes(&packet, "f00032455801000022451a3d6a524a5324543e41011306000000000000000000000000000000201ff7");
    var decoded: [48]u8 = undefined;
    const payload = try midi.decode(raw, .identity, &decoded);
    try std.testing.expectEqual(@as(usize, 27), payload.len);
    try std.testing.expectEqualStrings("DEMO-UNIT_001", std.mem.trimEnd(u8, payload, "\x00"));
}
