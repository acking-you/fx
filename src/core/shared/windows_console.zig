//! The Windows console as fx's terminal: raw mode, its size, waiting for
//! input, and reading it as UTF-8.
//!
//! Raw mode clears the console's line editing, echo, and Ctrl+C handling, as
//! termios raw mode does elsewhere, and turns on virtual terminal input and
//! output, so keys arrive as the same escape sequences a POSIX terminal
//! sends and fx's frames draw with the same sequences.
//!
//! The console's input handle is signalled for every input record, also for
//! a key's release, a focus change, or a resize, none of which gives a byte
//! to read. `waitForInput` drops those records, so a wait that says input is
//! ready is followed by a read that does not block. Reads go through
//! `ReadConsoleW` and come out as UTF-8 whatever the console's code page.
//!
//! Only Windows builds analyze this file.

const std = @import("std");
const io_mod = @import("io.zig");

const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const BOOL = windows.BOOL;

const enable_processed_input: u32 = 0x0001;
const enable_line_input: u32 = 0x0002;
const enable_echo_input: u32 = 0x0004;
const enable_window_input: u32 = 0x0008;
const enable_virtual_terminal_input: u32 = 0x0200;
const enable_processed_output: u32 = 0x0001;
const enable_virtual_terminal_processing: u32 = 0x0004;
const cp_utf8: u32 = 65001;

/// The console's modes and code pages before fx changed them, to give back.
pub const State = struct {
    input: ?HANDLE = null,
    output: ?HANDLE = null,
    original_input_mode: u32 = 0,
    original_output_mode: u32 = 0,
    original_input_cp: u32 = 0,
    original_output_cp: u32 = 0,
    captured: bool = false,

    /// Keeps the modes of `input` and `output`; fails when either is not a
    /// console.
    pub fn capture(self: *State, input: HANDLE, output: HANDLE) !void {
        var input_mode: u32 = 0;
        var output_mode: u32 = 0;
        if (GetConsoleMode(input, &input_mode) == .FALSE or GetConsoleMode(output, &output_mode) == .FALSE) {
            return error.NotATerminal;
        }
        self.* = .{
            .input = input,
            .output = output,
            .original_input_mode = input_mode,
            .original_output_mode = output_mode,
            .original_input_cp = GetConsoleCP(),
            .original_output_cp = GetConsoleOutputCP(),
            .captured = true,
        };
    }

    pub fn enableRaw(self: *State) !void {
        if (!self.captured) return error.NotATerminal;
        const input_mode = rawInputMode(self.original_input_mode);
        const output_mode = self.original_output_mode | enable_processed_output | enable_virtual_terminal_processing;
        errdefer self.restore();
        if (SetConsoleMode(self.input.?, input_mode) == .FALSE or SetConsoleMode(self.output.?, output_mode) == .FALSE) {
            return error.UnableToConfigureTerminal;
        }
        _ = SetConsoleOutputCP(cp_utf8);
        _ = SetConsoleCP(cp_utf8);
    }

    pub fn restore(self: *State) void {
        if (!self.captured) return;
        _ = SetConsoleMode(self.input.?, self.original_input_mode);
        _ = SetConsoleMode(self.output.?, self.original_output_mode);
        if (self.original_input_cp != 0) _ = SetConsoleCP(self.original_input_cp);
        if (self.original_output_cp != 0) _ = SetConsoleOutputCP(self.original_output_cp);
    }
};

/// Raw mode on the console `input` reads from and `output` draws to, for a
/// prompt that reads keys; `restore` the returned state after it.
pub fn enterRaw(input: HANDLE, output: HANDLE) !State {
    var state: State = .{};
    try state.capture(input, output);
    try state.enableRaw();
    return state;
}

/// Waits for a byte to read on `input` and reads one key's bytes, at most
/// `out.len`: an escape sequence's later bytes are taken while they come
/// within 25 ms. Returns 0 when the input ended.
pub fn readKey(input: HANDLE, out: []u8, sequence_complete: *const fn ([]const u8) bool) !usize {
    while (true) {
        const ready = waitForInput(input, -1);
        if (ready.hung_up) return error.TerminalHungUp;
        if (ready.readable) break;
    }
    var len = try read(input, out[0..1]);
    if (len == 0 or out[0] != 0x1b) return len;
    while (len < out.len and !sequence_complete(out[0..len])) {
        if (!waitForInput(input, 25).readable) break;
        const n = try read(input, out[len .. len + 1]);
        if (n == 0) break;
        len += n;
    }
    return len;
}

/// Whether a whole line waits on `input` in the console's line mode, where a
/// read waits for Enter: an Enter key among the console's records, or any
/// byte in a pipe. Never waits.
pub fn pollLine(input: HANDLE) Ready {
    if (staged_start < staged_end) return .{ .readable = true };
    if (!isConsole(input)) return pipeInputState(input, io_mod.awakeMilliTimestamp());
    var records: [256]InputRecord = undefined;
    var count: u32 = 0;
    if (PeekConsoleInputW(input, &records, records.len, &count) == .FALSE) return .{ .hung_up = true };
    for (records[0..count]) |record| {
        if (record.event_type != key_event) continue;
        const key = record.event.key;
        if (key.key_down != .FALSE and key.unicode_char == '\r') return .{ .readable = true };
    }
    return .{};
}

/// `read` for a line in the console's line mode: its CR LF ends come out as
/// LF, as a terminal gives them.
/// A read that held only the CR reads on, since its LF already waits.
pub fn readLine(input: HANDLE, out: []u8) !usize {
    while (true) {
        const n = try read(input, out);
        if (n == 0) return 0;
        var kept: usize = 0;
        for (out[0..n]) |byte| {
            if (byte == '\r') continue;
            out[kept] = byte;
            kept += 1;
        }
        if (kept > 0) return kept;
    }
}

/// Waits at most `timeout_ms` for Enter on `input`, dropping whatever else
/// was typed, as a prompt that only waits for Enter does elsewhere.
pub fn waitForEnter(input: HANDLE, timeout_ms: u64) error{TerminalHungUp}!bool {
    const wait: i32 = @intCast(@min(timeout_ms, @as(u64, std.math.maxInt(i32))));
    const deadline = io_mod.awakeMilliTimestamp() + wait;
    if (!isConsole(input)) {
        const ready = waitForInput(input, wait);
        if (ready.hung_up) return error.TerminalHungUp;
        if (!ready.readable) return false;
        var chunk: [512]u8 = undefined;
        const n = read(input, &chunk) catch return error.TerminalHungUp;
        if (n == 0) return error.TerminalHungUp;
        return std.mem.findScalar(u8, chunk[0..n], '\n') != null;
    }
    while (true) {
        var record: InputRecord = undefined;
        var count: u32 = 0;
        if (GetNumberOfConsoleInputEvents(input, &count) == .FALSE) return error.TerminalHungUp;
        if (count > 0) {
            if (ReadConsoleInputW(input, @ptrCast(&record), 1, &count) == .FALSE) return error.TerminalHungUp;
            if (count == 1 and record.event_type == key_event and record.event.key.key_down != .FALSE and
                (record.event.key.unicode_char == '\r' or record.event.key.unicode_char == '\n'))
            {
                return true;
            }
            continue;
        }
        const left = leftMs(deadline) orelse 0;
        if (left == 0) return false;
        switch (WaitForSingleObject(input, left)) {
            wait_object_0 => continue,
            wait_timeout => return false,
            else => return error.TerminalHungUp,
        }
    }
}

/// The raw input mode for a console whose mode was `original`.
pub fn rawInputMode(original: u32) u32 {
    return (original & ~(enable_processed_input | enable_line_input | enable_echo_input)) |
        enable_virtual_terminal_input | enable_window_input;
}

/// Turns on escape sequences for `handle` when it is a console, so color and
/// cursor movement show outside raw mode too, as in `fx ask`. Anything else
/// is left alone.
pub fn enableVirtualTerminalOutput(handle: HANDLE) void {
    var mode: u32 = 0;
    if (GetConsoleMode(handle, &mode) == .FALSE) return;
    _ = SetConsoleMode(handle, mode | enable_processed_output | enable_virtual_terminal_processing);
    _ = SetConsoleOutputCP(cp_utf8);
}

pub fn isConsole(handle: HANDLE) bool {
    var mode: u32 = 0;
    return GetConsoleMode(handle, &mode) != .FALSE;
}

pub const Size = struct { rows: u16, cols: u16 };

/// The size of the console's visible window. `handle` may be the input
/// handle, which has no screen buffer: the process's stdout, then stderr,
/// answer instead.
pub fn querySize(handle: HANDLE) !Size {
    const candidates = [_]HANDLE{ handle, std.Io.File.stdout().handle, std.Io.File.stderr().handle };
    for (candidates) |candidate| {
        var info: ConsoleScreenBufferInfo = undefined;
        if (GetConsoleScreenBufferInfo(candidate, &info) == .FALSE) continue;
        const rows = @as(i32, info.window.bottom) - @as(i32, info.window.top) + 1;
        const cols = @as(i32, info.window.right) - @as(i32, info.window.left) + 1;
        if (rows <= 0 or cols <= 0) continue;
        return .{ .rows = @intCast(@min(rows, std.math.maxInt(u16))), .cols = @intCast(@min(cols, std.math.maxInt(u16))) };
    }
    return error.UnableToReadTerminalSize;
}

/// What a wait for input found.
pub const Ready = struct {
    readable: bool = false,
    hung_up: bool = false,
    /// The console's window changed size while fx waited.
    resized: bool = false,
};

/// UTF-8 bytes read from the console that no read took yet, and the first
/// half of a surrogate pair that waits for its second.
var staged: [1024]u8 = undefined;
var staged_start: usize = 0;
var staged_end: usize = 0;
var pending_high_surrogate: ?u16 = null;

/// Waits at most `timeout_ms` (forever when negative) until `input` holds a
/// byte to read. A console's records that give none are dropped. A handle
/// that is not a console, such as a pipe, is looked at every few
/// milliseconds.
pub fn waitForInput(input: HANDLE, timeout_ms: i32) Ready {
    if (staged_start < staged_end) return .{ .readable = true };
    const deadline: ?i64 = if (timeout_ms < 0) null else io_mod.awakeMilliTimestamp() + timeout_ms;
    var ready: Ready = .{};
    while (true) {
        switch (consoleInputState(input)) {
            .chars => {
                ready.readable = true;
                return ready;
            },
            .resized => ready.resized = true,
            .empty => {},
            .not_console => return pipeInputState(input, deadline),
            .failed => {
                ready.hung_up = true;
                return ready;
            },
        }
        if (ready.resized) return ready;
        const left = leftMs(deadline) orelse std.math.maxInt(u32);
        if (left == 0) return ready;
        switch (WaitForSingleObject(input, left)) {
            wait_object_0 => continue,
            wait_timeout => return ready,
            else => {
                ready.hung_up = true;
                return ready;
            },
        }
    }
}

/// Reads at most `out.len` bytes of what the console holds, as UTF-8. It
/// blocks only when nothing waits; `waitForInput` says when something does.
pub fn read(input: HANDLE, out: []u8) !usize {
    if (out.len == 0) return 0;
    if (staged_start == staged_end) {
        const file: std.Io.File = .{ .handle = input, .flags = .{ .nonblocking = false } };
        if (!isConsole(input)) return file.readStreaming(io_mod.getIo(), &.{out}) catch |err| switch (err) {
            error.EndOfStream => return 0,
            else => |e| return e,
        };
        try fillStage(input);
    }
    const n = @min(out.len, staged_end - staged_start);
    @memcpy(out[0..n], staged[staged_start..][0..n]);
    staged_start += n;
    if (staged_start == staged_end) {
        staged_start = 0;
        staged_end = 0;
    }
    return n;
}

fn fillStage(input: HANDLE) !void {
    var units: [256]u16 = undefined;
    var count: u32 = 0;
    if (ReadConsoleW(input, &units, units.len, &count, null) == .FALSE) return error.InputOutput;
    staged_start = 0;
    staged_end = 0;
    for (units[0..count]) |unit| stageUnit(unit);
}

fn stageUnit(unit: u16) void {
    if (std.unicode.utf16IsHighSurrogate(unit)) {
        if (pending_high_surrogate != null) stageCodepoint(std.unicode.replacement_character);
        pending_high_surrogate = unit;
        return;
    }
    if (std.unicode.utf16IsLowSurrogate(unit)) {
        const high = pending_high_surrogate orelse return stageCodepoint(std.unicode.replacement_character);
        pending_high_surrogate = null;
        const codepoint = std.unicode.utf16DecodeSurrogatePair(&.{ high, unit }) catch std.unicode.replacement_character;
        return stageCodepoint(codepoint);
    }
    if (pending_high_surrogate != null) {
        pending_high_surrogate = null;
        stageCodepoint(std.unicode.replacement_character);
    }
    stageCodepoint(unit);
}

fn stageCodepoint(codepoint: u21) void {
    var bytes: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(codepoint, &bytes) catch std.unicode.utf8Encode(std.unicode.replacement_character, &bytes) catch unreachable;
    if (staged_end + len > staged.len) return;
    @memcpy(staged[staged_end..][0..len], bytes[0..len]);
    staged_end += len;
}

const InputState = enum { chars, resized, empty, not_console, failed };

/// Drops the console's leading records that give no byte, and says whether
/// one that does waits.
fn consoleInputState(input: HANDLE) InputState {
    var resized = false;
    while (true) {
        var record: InputRecord = undefined;
        var count: u32 = 0;
        if (PeekConsoleInputW(input, @ptrCast(&record), 1, &count) == .FALSE) {
            return if (isConsole(input)) .failed else .not_console;
        }
        if (count == 0) return if (resized) .resized else .empty;
        if (record.event_type == key_event) {
            const key = record.event.key;
            if (key.key_down != .FALSE and key.unicode_char != 0) return .chars;
        } else if (record.event_type == window_buffer_size_event) {
            resized = true;
        }
        var dropped: InputRecord = undefined;
        if (ReadConsoleInputW(input, @ptrCast(&dropped), 1, &count) == .FALSE) return .failed;
    }
}

/// A pipe has a byte when `PeekNamedPipe` counts one, and hung up when the
/// other end closed.
fn pipeInputState(input: HANDLE, deadline: ?i64) Ready {
    while (true) {
        var available: u32 = 0;
        if (PeekNamedPipe(input, null, 0, null, &available, null) == .FALSE) {
            // Not a pipe at all, such as a file: a read never waits.
            return if (windows.GetLastError() == .BROKEN_PIPE) .{ .hung_up = true } else .{ .readable = true };
        }
        if (available > 0) return .{ .readable = true };
        const left = leftMs(deadline) orelse 10;
        if (left == 0) return .{};
        Sleep(@min(left, 10));
    }
}

fn leftMs(deadline: ?i64) ?u32 {
    const end = deadline orelse return null;
    const now = io_mod.awakeMilliTimestamp();
    if (now >= end) return 0;
    return @intCast(@min(end - now, std.math.maxInt(u32) - 1));
}

const SmallRect = extern struct { left: i16, top: i16, right: i16, bottom: i16 };
const Coord = extern struct { x: i16, y: i16 };

const ConsoleScreenBufferInfo = extern struct {
    size: Coord,
    cursor_position: Coord,
    attributes: u16,
    window: SmallRect,
    maximum_window_size: Coord,
};

const key_event: u16 = 0x0001;
const window_buffer_size_event: u16 = 0x0004;

const KeyEventRecord = extern struct {
    key_down: BOOL,
    repeat_count: u16,
    virtual_key_code: u16,
    virtual_scan_code: u16,
    unicode_char: u16,
    control_key_state: u32,
};

const InputRecord = extern struct {
    event_type: u16,
    event: extern union {
        key: KeyEventRecord,
        // The largest record, a mouse event, is 16 bytes.
        padding: [16]u8,
    },
};

const wait_object_0: u32 = 0;
const wait_timeout: u32 = 258;

extern "kernel32" fn GetConsoleMode(handle: HANDLE, mode: *u32) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleMode(handle: HANDLE, mode: u32) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleCP() callconv(.winapi) u32;
extern "kernel32" fn SetConsoleCP(code_page: u32) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleOutputCP() callconv(.winapi) u32;
extern "kernel32" fn SetConsoleOutputCP(code_page: u32) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleScreenBufferInfo(handle: HANDLE, info: *ConsoleScreenBufferInfo) callconv(.winapi) BOOL;
extern "kernel32" fn PeekConsoleInputW(handle: HANDLE, buffer: [*]InputRecord, length: u32, read_count: *u32) callconv(.winapi) BOOL;
extern "kernel32" fn ReadConsoleInputW(handle: HANDLE, buffer: [*]InputRecord, length: u32, read_count: *u32) callconv(.winapi) BOOL;
extern "kernel32" fn ReadConsoleW(handle: HANDLE, buffer: [*]u16, length: u32, read_count: *u32, input_control: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn GetNumberOfConsoleInputEvents(handle: HANDLE, count: *u32) callconv(.winapi) BOOL;
extern "kernel32" fn PeekNamedPipe(handle: HANDLE, buffer: ?*anyopaque, buffer_size: u32, read_count: ?*u32, available: ?*u32, left_this_message: ?*u32) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(handle: HANDLE, milliseconds: u32) callconv(.winapi) u32;
extern "kernel32" fn Sleep(milliseconds: u32) callconv(.winapi) void;

test "raw input mode clears line editing, echo, and Ctrl+C, and asks for escape sequences" {
    const mode = rawInputMode(enable_processed_input | enable_line_input | enable_echo_input | 0x0040);
    try std.testing.expectEqual(@as(u32, 0), mode & (enable_processed_input | enable_line_input | enable_echo_input));
    try std.testing.expect(mode & enable_virtual_terminal_input != 0);
    try std.testing.expect(mode & 0x0040 != 0);
}

test "console input staged as UTF-8 joins surrogate pairs" {
    staged_start = 0;
    staged_end = 0;
    pending_high_surrogate = null;
    for ([_]u16{ 'a', 0xD83D, 0xDE00, 0xDC00 }) |unit| stageUnit(unit);
    try std.testing.expectEqualStrings("a\u{1F600}\u{FFFD}", staged[0..staged_end]);
    staged_end = 0;
}
