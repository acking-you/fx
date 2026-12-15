//! fork(byok): the `fxtool` helper program. CodeMode writes it into the
//! bridge's private folder and puts that folder on the PATH of each command
//! fx's shell tool runs, so the command can call the session's tools
//! (`docs/fork-port/code-mode.md`). It is its own small program, not a mode
//! of fx, because a host that embeds libfx_core has no fx binary to run.
//! Everything it does is in `core/tool_bridge/client.zig`.
const std = @import("std");
const builtin = @import("builtin");
const io_mod = @import("core/shared/io.zig");
const client = @import("core/tool_bridge/tool_bridge.zig").client;

pub fn main(init: std.process.Init) u8 {
    ignoreBrokenPipeSignal();
    io_mod.setIo(init.io);
    io_mod.setEnvironMap(init.environ_map);
    return run(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var stderr = std.Io.File.stderr().writerStreaming(init.io, &buffer);
        stderr.interface.print("fxtool: {s}\n", .{@errorName(err)}) catch {};
        stderr.interface.flush() catch {};
        return client.exit.failed;
    };
}

fn run(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    const args = try arena.alloc([]const u8, argv.len -| 1);
    for (args, argv[@min(1, argv.len)..]) |*arg, raw| arg.* = raw;

    var out_buffer: [64 * 1024]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    var err_buffer: [4096]u8 = undefined;
    var err = std.Io.File.stderr().writerStreaming(init.io, &err_buffer);
    const code = client.runArgs(arena, init.io, &out.interface, &err.interface, args) catch |e| {
        if (e == error.WriteFailed and readerLeft(out.err)) return client.exit.ok;
        if (e == error.WriteFailed and out.err != null) return outputLost(&err.interface, out.err.?, args);
        return e;
    };
    // stdout first: a reader of both sees the data before the summary line.
    out.interface.flush() catch {
        if (readerLeft(out.err)) return code;
        return outputLost(&err.interface, out.err orelse error.Unexpected, args);
    };
    err.interface.flush() catch {};
    return code;
}

/// stdout failed after the reply came. For a call the tool already ran:
/// says so, so a script does not take exit 1 as a call that never happened
/// and run it again. The summary still buffered for stderr ("wrote N bytes")
/// is dropped, since nothing was written.
fn outputLost(err: *std.Io.Writer, failure: std.Io.File.Writer.Error, args: []const []const u8) u8 {
    err.end = 0;
    if (client.callsTool(args)) {
        err.print("fxtool: the tool ran, but its output could not be written ({s}).\n", .{@errorName(failure)}) catch {};
    } else {
        err.print("fxtool: the output could not be written ({s}).\n", .{@errorName(failure)}) catch {};
    }
    err.flush() catch {};
    return client.exit.failed;
}

/// A reader that stops early (`fxtool ... | head`) would otherwise end
/// fxtool with SIGPIPE before `readerLeft` sees `BrokenPipe`. fxtool starts
/// no children, so nothing inherits the ignored signal.
fn ignoreBrokenPipeSignal() void {
    if (comptime builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi) return;
    const ignore: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.IGN },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.PIPE, &ignore, null);
}

/// Whether stdout failed because its reader stopped reading, as `head` does:
/// the reader has what it wanted, so `fxtool` ends quietly rather than as a
/// failed call.
fn readerLeft(failure: ?std.Io.File.Writer.Error) bool {
    return failure != null and failure.? == error.BrokenPipe;
}
