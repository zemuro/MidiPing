// SPDX-License-Identifier: MIT
// Protocol admission policy; independent of native MIDI APIs.
const std = @import("std");
const w = @import("wire.zig");
const d = @import("diagnostic_protocol.zig");
pub const Gate = struct {
    mode: union(enum) { stage: []const u8, diagnostic: struct { nonce: [16]u8, build_id: [16]u8 } },
    start_sent: bool = false,
    query_sent: bool = false,
    query_attempts: u8 = 0,
    read_sent: bool = false,
    exit_sent: bool = false,
    sends: usize = 0,
    allow_flash_read: bool = false,
    allow_sector_write: bool = false,
    allow_app_write: bool = false,
    allow_header_write: bool = false,
    pub fn check(self: *Gate, bytes: []const u8, commit: bool) bool {
        if (self.sends >= (if (self.allow_app_write or self.allow_header_write) @import("app_write.zig").limit else if (self.mode == .diagnostic) 4097 + @as(usize, d.query_attempt_limit) else 4096)) return false;
        switch (self.mode) {
            .stage => |logical| {
                if (std.mem.eql(u8, bytes, &w.start)) {
                    if (self.start_sent) return false;
                    if (commit) self.start_sent = true;
                } else {
                    if (!self.start_sent) return false;
                    const decoded = w.decode(bytes) catch return false;
                    if (decoded.command != 0x30 or decoded.len < 8) return false;
                    var request_frame = decoded;
                    request_frame.len = 8;
                    const request = w.request(&request_frame) catch return false;
                    const expected = w.serve(logical, .application, request) catch return false;
                    if (!std.mem.eql(u8, bytes, expected.frame.slice())) return false;
                }
            },
            .diagnostic => |session| {
                const q = d.query(session.nonce);
                const e = d.exit(session.nonce, session.build_id);
                if (std.mem.eql(u8, bytes, q.slice())) {
                    if (self.exit_sent or self.read_sent or self.query_attempts >= d.query_attempt_limit) return false;
                    if (commit) {
                        self.query_sent = true;
                        self.query_attempts += 1;
                    }
                } else if (std.mem.eql(u8, bytes, e.slice())) {
                    if (!self.query_sent or self.exit_sent) return false;
                    if (commit) self.exit_sent = true;
                } else {
                    if (!self.allow_flash_read or !self.query_sent or self.exit_sent) return false;
                    const decoded = w.decode(bytes) catch return false;
                    if (self.allow_header_write and std.mem.eql(u8, &session.build_id, &@import("header_write.zig").build_id) and @import("header_write.zig").validateRequest(bytes, session.nonce)) {
                        if (commit) {
                            self.read_sent = true;
                            self.sends += 1;
                        }
                        return true;
                    }
                    if (self.allow_app_write and std.mem.eql(u8, &session.build_id, &@import("app_write.zig").build_id) and @import("app_write.zig").validateRequest(bytes, session.nonce)) {
                        if (commit) {
                            self.read_sent = true;
                            self.sends += 1;
                        }
                        return true;
                    }
                    if (self.allow_sector_write and std.mem.eql(u8, &session.build_id, &@import("sector_write.zig").build_id) and @import("sector_write.zig").validateRequest(bytes, session.nonce)) {
                        if (commit) {
                            self.read_sent = true;
                            self.sends += 1;
                        }
                        return true;
                    }
                    if (decoded.command != 0x70 or decoded.len != 32) return false;
                    const f = @import("flash_read.zig");
                    const expected = f.request(session.nonce, std.mem.readInt(u32, decoded.payload[22..26], .little), std.mem.readInt(u32, decoded.payload[26..30], .little), std.mem.readInt(u16, decoded.payload[30..32], .little)) catch return false;
                    if (!std.mem.eql(u8, bytes, expected.slice())) return false;
                    if (commit) self.read_sent = true;
                }
            },
        }
        if (commit) self.sends += 1;
        return true;
    }
};
