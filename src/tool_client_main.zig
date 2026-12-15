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
        var stderr = std.Io.File.stderr().writer(init.io, &buffer);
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
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    var err_buffer: [4096]u8 = undefined;
    var err = std.Io.File.stderr().writer(init.io, &err_buffer);
    const code = try client.runArgs(arena, init.io, &out.interface, &err.interface, args);
    // stdout first: a reader of both sees the data before the summary line.
    out.interface.flush() catch return client.exit.failed;
    err.interface.flush() catch {};
    return code;
}
