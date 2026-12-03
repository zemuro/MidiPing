// SPDX-License-Identifier: MIT
const std = @import("std");
const builtin = @import("builtin");
extern "kernel32" fn AcquireSRWLockExclusive(*usize) callconv(.winapi) void;
extern "kernel32" fn ReleaseSRWLockExclusive(*usize) callconv(.winapi) void;
pub const Mutex = struct {
    word: usize = 0,
    fallback: std.atomic.Value(bool) = .init(false),
    pub fn lock(self: *Mutex) void {
        if (builtin.os.tag == .windows) AcquireSRWLockExclusive(&self.word) else {
            while (self.fallback.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        }
    }
    pub fn unlock(self: *Mutex) void {
        if (builtin.os.tag == .windows) ReleaseSRWLockExclusive(&self.word) else self.fallback.store(false, .release);
    }
};
