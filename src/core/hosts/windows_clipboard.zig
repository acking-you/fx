//! The Windows clipboard's text, through user32's clipboard calls. user32 is
//! loaded when fx first uses the clipboard, so a build that never copies, as
//! the library is, links against kernel32 alone.
//!
//! Only Windows builds analyze this file.

const std = @import("std");
const host = @import("host.zig");
const debug_trace = @import("../shared/debug_trace.zig");

const windows = std.os.windows;
const HANDLE = windows.HANDLE;
const BOOL = windows.BOOL;

const cf_unicode_text: u32 = 13;
const gmem_moveable: u32 = 0x0002;

/// Puts `text` on the clipboard as Unicode text. Returns false when user32
/// cannot be loaded.
pub fn copyText(text: []const u8) host.ClipboardError!bool {
    const api = User32.load() orelse return false;
    const wide = std.unicode.wtf8ToWtf16LeAllocZ(std.heap.page_allocator, text) catch return error.CopyFailed;
    defer std.heap.page_allocator.free(wide);

    const bytes = (wide.len + 1) * @sizeOf(u16);
    const memory = GlobalAlloc(gmem_moveable, bytes) orelse return error.CopyFailed;
    var owned_by_clipboard = false;
    defer if (!owned_by_clipboard) {
        _ = GlobalFree(memory);
    };
    const target: [*]u16 = @ptrCast(@alignCast(GlobalLock(memory) orelse return error.CopyFailed));
    @memcpy(target[0 .. wide.len + 1], wide[0 .. wide.len + 1]);
    _ = GlobalUnlock(memory);

    if (!openClipboard(api)) return error.CopyFailed;
    defer _ = api.CloseClipboard();
    if (api.EmptyClipboard() == .FALSE) return error.CopyFailed;
    if (api.SetClipboardData(cf_unicode_text, memory) == null) {
        debug_trace.logf("host", "clipboard copy failed reason=set_clipboard_data", .{});
        return error.CopyFailed;
    }
    owned_by_clipboard = true;
    return true;
}

/// The clipboard's text as UTF-8, null when it holds none, or when user32
/// cannot be loaded. Text past `max_bytes` is `error.ReadTooLarge`.
pub fn readText(alloc: std.mem.Allocator, max_bytes: usize) host.ClipboardError!?[]u8 {
    const api = User32.load() orelse return null;
    if (!openClipboard(api)) return error.ReadFailed;
    defer _ = api.CloseClipboard();
    const memory = api.GetClipboardData(cf_unicode_text) orelse return null;
    const units: [*:0]const u16 = @ptrCast(@alignCast(GlobalLock(memory) orelse return error.ReadFailed));
    defer _ = GlobalUnlock(memory);
    const wide = std.mem.span(units);
    if (wide.len > max_bytes) return error.ReadTooLarge;
    const text = std.unicode.wtf16LeToWtf8Alloc(alloc, wide) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (text.len > max_bytes) {
        alloc.free(text);
        return error.ReadTooLarge;
    }
    return text;
}

/// Another program may hold the clipboard for a moment, so the open tries a
/// few times.
fn openClipboard(api: User32) bool {
    for (0..10) |_| {
        if (api.OpenClipboard(null) != .FALSE) return true;
        Sleep(10);
    }
    return false;
}

const User32 = struct {
    OpenClipboard: *const fn (?HANDLE) callconv(.winapi) BOOL,
    CloseClipboard: *const fn () callconv(.winapi) BOOL,
    EmptyClipboard: *const fn () callconv(.winapi) BOOL,
    SetClipboardData: *const fn (u32, HANDLE) callconv(.winapi) ?HANDLE,
    GetClipboardData: *const fn (u32) callconv(.winapi) ?HANDLE,

    fn load() ?User32 {
        const module = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll")) orelse return null;
        var api: User32 = undefined;
        inline for (@typeInfo(User32).@"struct".field_names) |name| {
            const proc = GetProcAddress(module, name) orelse return null;
            @field(api, name) = @ptrCast(@alignCast(proc));
        }
        return api;
    }
};

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetProcAddress(module: HANDLE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn GlobalAlloc(flags: u32, bytes: usize) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GlobalFree(memory: HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GlobalLock(memory: HANDLE) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(memory: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn Sleep(milliseconds: u32) callconv(.winapi) void;
