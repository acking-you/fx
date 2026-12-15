//! fork(byok): the `fxtool` helper program. CodeMode writes it into the
//! bridge's private folder and puts that folder on the PATH of each command
//! fx's shell tool runs, so the command can call the session's tools
//! (`docs/fork-port/code-mode.md`). It is its own small program, not a mode
//! of fx, because a host that embeds libfx_core has no fx binary to run.
//! Everything it does is in `core/tool_bridge/client.zig`.
const std = @import("std");
const io_mod = @import("core/shared/io.zig");
const client = @import("core/tool_bridge/tool_bridge.zig").client;

pub fn main(init: std.process.Init) u8 {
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
        return e;
    };
    // stdout first: a reader of both sees the data before the summary line.
    out.interface.flush() catch return if (readerLeft(out.err)) code else client.exit.failed;
    err.interface.flush() catch {};
    return code;
}

/// Whether stdout failed because its reader stopped reading, as `head` does:
/// the reader has what it wanted, so `fxtool` ends quietly rather than as a
/// failed call.
fn readerLeft(failure: ?std.Io.File.Writer.Error) bool {
    return failure != null and failure.? == error.BrokenPipe;
}
