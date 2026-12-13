//! Windows console control events, handed to a handler of the POSIX signal
//! handler's shape, so the closer (`closer.zig`) closes fx on Windows as it
//! does on a close signal elsewhere.
//!
//! Windows has no SIGTERM or SIGHUP. Its console sends a control event
//! instead, on a thread of its own: Ctrl+C and Ctrl+Break, the closing of the
//! console window, a logoff, or a shutdown. Ctrl+C and Ctrl+Break reach the
//! handler as SIGINT and SIGBREAK, which the handler takes and fx goes on.
//! The other three reach it as SIGTERM, and Windows ends the process as soon
//! as the routine returns, so the routine waits there instead: the closer
//! saves and ends fx within its budget, well inside the few seconds Windows
//! gives.
//!
//! Elsewhere every function here does nothing.

const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.target.os.tag == .windows;
const windows = std.os.windows;

/// The handler's shape, as `std.posix.Sigaction.handler_fn` has it elsewhere.
pub const Action = *const fn (std.posix.SIG) callconv(.c) void;

var action: std.atomic.Value(?Action) = .init(null);
var installed = false;

const ctrl_c_event: u32 = 0;
const ctrl_break_event: u32 = 1;
const ctrl_close_event: u32 = 2;
const ctrl_logoff_event: u32 = 5;
const ctrl_shutdown_event: u32 = 6;

/// Hands the console's control events to `handler` until `remove`. Returns
/// false when the console refused the routine, or elsewhere than Windows.
pub fn install(handler: Action) bool {
    if (comptime !is_windows) return false;
    action.store(handler, .release);
    if (installed) return true;
    if (SetConsoleCtrlHandler(routine, .TRUE) == .FALSE) {
        action.store(null, .release);
        return false;
    }
    installed = true;
    return true;
}

/// The handler the control events go to now, or null, so a caller that
/// installs its own for a while can give them back with `install` or `remove`.
pub fn current() ?Action {
    if (comptime !is_windows) return null;
    return action.load(.acquire);
}

/// Gives the control events back to Windows' default, which ends the process.
pub fn remove() void {
    if (comptime !is_windows) return;
    if (installed) _ = SetConsoleCtrlHandler(routine, .FALSE);
    installed = false;
    action.store(null, .release);
}

/// The signal a control event stands for, or null for one fx leaves to
/// Windows.
pub fn signalOf(event: u32) ?std.posix.SIG {
    if (comptime !is_windows) return null;
    return switch (event) {
        ctrl_c_event => .INT,
        ctrl_break_event => .BREAK,
        ctrl_close_event, ctrl_logoff_event, ctrl_shutdown_event => .TERM,
        else => null,
    };
}

fn routine(event: u32) callconv(.winapi) windows.BOOL {
    const handler = action.load(.acquire) orelse return .FALSE;
    const sig = signalOf(event) orelse return .FALSE;
    handler(sig);
    if (sig != .TERM) return .TRUE;
    // Windows ends fx once this returns; the closer ends it first.
    while (true) Sleep(std.math.maxInt(u32));
}

const HandlerRoutine = *const fn (u32) callconv(.winapi) windows.BOOL;

extern "kernel32" fn SetConsoleCtrlHandler(handler: ?HandlerRoutine, add: windows.BOOL) callconv(.winapi) windows.BOOL;
extern "kernel32" fn Sleep(milliseconds: u32) callconv(.winapi) void;

test "the console's control events stand for the signals fx closes on" {
    if (comptime !is_windows) return error.SkipZigTest;
    try std.testing.expectEqual(std.posix.SIG.INT, signalOf(ctrl_c_event).?);
    try std.testing.expectEqual(std.posix.SIG.TERM, signalOf(ctrl_close_event).?);
    try std.testing.expectEqual(@as(?std.posix.SIG, null), signalOf(3));
}
