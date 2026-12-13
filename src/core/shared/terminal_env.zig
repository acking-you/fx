//! The standard variables that describe the user's terminal: `NO_COLOR`
//! (no-color.org) and `TERM=dumb`. Every output path asks these, so help,
//! `fx ask`, and the interactive session agree. `SSH_CONNECTION` and
//! `SSH_TTY` say that the terminal is on another machine.

const builtin = @import("builtin");
const std = @import("std");
const io_mod = @import("io.zig");

/// `NO_COLOR` set to anything but the empty string turns color off.
pub fn noColorValue(value: ?[]const u8) bool {
    return nonEmpty(value);
}

/// `TERM=dumb` names a terminal without color or cursor movement.
pub fn dumbTerminalValue(value: ?[]const u8) bool {
    const term = value orelse return false;
    return std.mem.eql(u8, term, "dumb");
}

/// sshd sets `SSH_CONNECTION` for every session and `SSH_TTY` when it
/// allocates a terminal.
fn sshSessionValues(connection: ?[]const u8, tty: ?[]const u8) bool {
    return nonEmpty(connection) or nonEmpty(tty);
}

pub fn noColor() bool {
    return noColorValue(io_mod.getenv("NO_COLOR"));
}

pub fn dumbTerminal() bool {
    return dumbTerminalValue(io_mod.getenv("TERM"));
}

/// Color is off when either variable says so.
pub fn colorDisabled() bool {
    return noColor() or dumbTerminal();
}

/// Whether stdout is a terminal, not a pipe or a file.
pub fn stdoutIsTerminal() bool {
    if (comptime builtin.target.os.tag == .windows) return windowsConsoleColumns(io_mod.stdoutHandle()) != null;
    if (comptime !builtin.link_libc) return false;
    return std.c.isatty(std.posix.STDOUT_FILENO) != 0;
}

/// The width of the terminal stdout writes to, in columns; null when stdout
/// is not a terminal or the terminal does not say.
pub fn stdoutColumns() ?usize {
    return terminalColumns(io_mod.stdoutHandle());
}

/// `stdoutColumns`, for the terminal stderr writes to.
pub fn stderrColumns() ?usize {
    return terminalColumns(io_mod.stderrHandle());
}

fn terminalColumns(fd: std.posix.fd_t) ?usize {
    if (comptime builtin.target.os.tag == .windows) return windowsConsoleColumns(fd);
    if (comptime !builtin.link_libc) return null;

    var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    const req: c_int = @intCast(std.c.T.IOCGWINSZ);
    const rc = std.c.ioctl(fd, req, &ws);
    if (rc == -1 or ws.col == 0) return null;
    return @intCast(ws.col);
}

/// The width of the Windows console `handle` draws to, or null when it is not
/// a console.
fn windowsConsoleColumns(handle: std.posix.fd_t) ?usize {
    const Coord = extern struct { x: i16, y: i16 };
    const Info = extern struct {
        size: Coord,
        cursor_position: Coord,
        attributes: u16,
        window: extern struct { left: i16, top: i16, right: i16, bottom: i16 },
        maximum_window_size: Coord,
    };
    const api = struct {
        extern "kernel32" fn GetConsoleScreenBufferInfo(console: std.os.windows.HANDLE, info: *Info) callconv(.winapi) std.os.windows.BOOL;
    };
    var info: Info = undefined;
    if (api.GetConsoleScreenBufferInfo(handle, &info) == .FALSE) return null;
    const cols = @as(i32, info.window.right) - @as(i32, info.window.left) + 1;
    return if (cols > 0) @intCast(cols) else null;
}

/// The terminal's mode that `COLORFGBG` ("fg;bg", palette numbers) gives:
/// true for a light background (8 or more), false for a dark one, and null
/// when the value names no background.
pub fn colorFgBgLight(value: []const u8) ?bool {
    const last_semicolon = std.mem.findScalarLast(u8, value, ';') orelse return null;
    const background = std.fmt.parseUnsigned(u8, value[last_semicolon + 1 ..], 10) catch return null;
    return background >= 8;
}

/// `colorFgBgLight` of the `COLORFGBG` this process got, or null.
pub fn colorFgBgLightFromEnv() ?bool {
    return colorFgBgLight(io_mod.getenv("COLORFGBG") orelse return null);
}

/// Whether fx runs over SSH, so the user's terminal and clipboard are on
/// another machine.
pub fn sshSession() bool {
    return sshSessionValues(io_mod.getenv("SSH_CONNECTION"), io_mod.getenv("SSH_TTY"));
}

fn nonEmpty(value: ?[]const u8) bool {
    const set = value orelse return false;
    return set.len > 0;
}

test "COLORFGBG gives the mode of the background it names" {
    try std.testing.expectEqual(@as(?bool, true), colorFgBgLight("0;15"));
    try std.testing.expectEqual(@as(?bool, true), colorFgBgLight("0;8"));
    try std.testing.expectEqual(@as(?bool, true), colorFgBgLight("1;3;15"));
    try std.testing.expectEqual(@as(?bool, false), colorFgBgLight("15;0"));
    try std.testing.expectEqual(@as(?bool, false), colorFgBgLight("0;7"));
    try std.testing.expectEqual(@as(?bool, null), colorFgBgLight(""));
    try std.testing.expectEqual(@as(?bool, null), colorFgBgLight("garbage"));
    try std.testing.expectEqual(@as(?bool, null), colorFgBgLight("15;"));
    try std.testing.expectEqual(@as(?bool, null), colorFgBgLight("15;300"));
}

test "NO_COLOR counts only when it is set to something" {
    try std.testing.expect(noColorValue("1"));
    try std.testing.expect(noColorValue("0"));
    try std.testing.expect(!noColorValue(""));
    try std.testing.expect(!noColorValue(null));
}

test "only TERM=dumb is a dumb terminal" {
    try std.testing.expect(dumbTerminalValue("dumb"));
    try std.testing.expect(!dumbTerminalValue("xterm-256color"));
    try std.testing.expect(!dumbTerminalValue("dumb-ish"));
    try std.testing.expect(!dumbTerminalValue(null));
}

test "either SSH variable marks an SSH session" {
    try std.testing.expect(sshSessionValues("10.0.0.2 52144 10.0.0.9 22", null));
    try std.testing.expect(sshSessionValues(null, "/dev/pts/3"));
    try std.testing.expect(!sshSessionValues("", ""));
    try std.testing.expect(!sshSessionValues(null, null));
}
