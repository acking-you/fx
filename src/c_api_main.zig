//! fork(byok): the versioned C boundary of libfx_core (`include/fx.h`).
//! Valid handles stay owned by the host, which must serialize destruction
//! against every other operation on the same handle.
const std = @import("std");
const runtime = @import("core/embedding/runtime.zig");
const build_options = @import("build_options");

pub const abi_version: u32 = 1;

pub const Handle = opaque {};
threadlocal var error_buffer: [256]u8 = @splat(0);

fn fail(err: anyerror) c_int {
    return failWith(err, null);
}

/// fork(byok): `fail` whose message continues with ": " and `advice`, what
/// the refused field must hold. The name alone stands when both do not fit.
fn failWith(err: anyerror, advice: ?[]const u8) c_int {
    // An error name always fits the buffer.
    writeAdvice(err, advice) catch {
        _ = std.mem.printSentinel(&error_buffer, "{s}", .{@errorName(err)}, 0) catch unreachable;
    };
    return switch (err) {
        error.Closed => 3,
        error.Backpressure => 4,
        error.OutOfMemory => 5,
        else => 2,
    };
}

fn writeAdvice(err: anyerror, advice: ?[]const u8) error{ NoAdvice, NoSpaceLeft }!void {
    const text = advice orelse return error.NoAdvice;
    _ = try std.mem.printSentinel(&error_buffer, "{s}: {s}", .{ @errorName(err), text }, 0);
}

/// fork(byok): code 1, a null or empty argument. It sets the message too, so
/// `fx_last_error` never shows an earlier call's error after it.
fn invalid() c_int {
    return invalidBecause("InvalidArgument");
}

fn invalidBecause(name: []const u8) c_int {
    _ = std.mem.printSentinel(&error_buffer, "{s}", .{name}, 0) catch unreachable;
    return 1;
}

fn unwrap(handle: *Handle) *runtime.Runtime {
    return @ptrCast(@alignCast(handle));
}

export fn fx_abi_version() callconv(.c) u32 {
    return abi_version;
}

export fn fx_revision() callconv(.c) [*:0]const u8 {
    return build_options.git_commit ++ "\x00";
}

export fn fx_last_error() callconv(.c) [*:0]const u8 {
    return @ptrCast(&error_buffer);
}

export fn fx_runtime_create(config: ?[*]const u8, length: usize, output: ?*?*Handle) callconv(.c) c_int {
    const destination = output orelse return invalid();
    destination.* = null;
    const bytes = config orelse return invalid();
    const instance = runtime.Runtime.create(std.heap.c_allocator, bytes[0..length]) catch |err| return failWith(err, runtime.createAdvice(err));
    destination.* = @ptrCast(instance);
    return 0;
}

export fn fx_runtime_write(handle: ?*Handle, bytes: ?[*]const u8, length: usize) callconv(.c) c_int {
    const instance = unwrap(handle orelse return invalid());
    const input = bytes orelse return invalid();
    // fork(byok): the input queue never has room for more than its limit, so
    // FX_BACKPRESSURE here would have a host retry the write forever.
    if (length > instance.input.limit) return invalidBecause("FrameTooLarge");
    instance.input.write(input[0..length]) catch |err| return fail(err);
    return 0;
}

export fn fx_runtime_read(handle: ?*Handle, buffer: ?[*]u8, capacity: usize, written: ?*usize) callconv(.c) c_int {
    const result = written orelse return invalid();
    result.* = 0;
    const instance = unwrap(handle orelse return invalid());
    const destination = buffer orelse return invalid();
    if (capacity == 0) return invalid();
    result.* = instance.output.read(destination[0..capacity]) catch |err| return fail(err);
    return 0;
}

export fn fx_runtime_close(handle: ?*Handle) callconv(.c) void {
    if (handle) |value| unwrap(value).close();
}

export fn fx_runtime_exit_code(handle: ?*Handle) callconv(.c) u32 {
    return if (handle) |value| unwrap(value).exit_code.load(.acquire) else 1;
}

export fn fx_runtime_destroy(handle: ?*Handle) callconv(.c) void {
    if (handle) |value| unwrap(value).destroy();
}

test {
    _ = runtime;
}
