const std = @import("std");
const builtin = @import("builtin");
const command_admission = @import("../../core/permissions/command_admission.zig");
const command_contract = @import("../../core/execution/command_contract.zig");
const pathing = @import("../../core/workspace/pathing.zig");
const result_store = @import("../../core/session/result_store.zig");
const text_utils = @import("../../core/shared/text_utils.zig");
const shell_resolver = @import("../../core/execution/exec_shell.zig");
const tool_dispatch = @import("../../core/tooling/tool_dispatch.zig");
const tool_args = @import("../../core/tooling/tool_args.zig");
const types = @import("../../core/shared/types.zig");
const unified_exec = @import("../../core/execution/unified_exec.zig");
const debug_trace = @import("../../core/shared/debug_trace.zig");
const tool_bridge = @import("../../core/tool_bridge/tool_bridge.zig").bridge;
const fx_version = @import("../../version.zig").version;

const Allocator = std.mem.Allocator;

pub const ExecInput = struct {
    cmd: []u8,
    workdir: []u8,
    shell: []u8,
    login: bool = false,
    tty: bool = false,
    yield_time_ms: u64 = 10_000,
    max_output_tokens: ?u64 = null,

    fn deinit(self: *ExecInput, alloc: Allocator) void {
        alloc.free(self.cmd);
        alloc.free(self.workdir);
        alloc.free(self.shell);
        self.* = undefined;
    }
};

pub const WriteInput = struct {
    session_id: u64,
    chars: []u8,
    yield_time_ms: u64 = 250,
    max_output_tokens: ?u64 = null,

    fn deinit(self: *WriteInput, alloc: Allocator) void {
        alloc.free(self.chars);
        self.* = undefined;
    }
};

fn deinitExec(ptr: *anyopaque, alloc: Allocator) void {
    const input: *ExecInput = @ptrCast(@alignCast(ptr));
    input.deinit(alloc);
    alloc.destroy(input);
}

fn deinitWrite(ptr: *anyopaque, alloc: Allocator) void {
    const input: *WriteInput = @ptrCast(@alignCast(ptr));
    input.deinit(alloc);
    alloc.destroy(input);
}

pub fn decodeExec(ctx: tool_dispatch.DispatchContext, raw: []const u8) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    var parsed = std.json.parseFromSlice(std.json.Value, ctx.allocator, raw, .{}) catch {
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command arguments must be valid JSON") };
    };
    defer parsed.deinit();
    if (parsed.value != .object) return .{ .failure = try ctx.allocator.dupe(u8, "exec_command arguments must be an object") };
    const cmd_value = parsed.value.object.get("cmd") orelse return .{ .failure = try ctx.allocator.dupe(u8, "exec_command requires string field \"cmd\"") };
    if (cmd_value != .string) return .{ .failure = try ctx.allocator.dupe(u8, "exec_command field \"cmd\" must be a string") };
    if (parsed.value.object.get("workdir")) |value| if (value != .string)
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command field \"workdir\" must be a string") };
    if (parsed.value.object.get("shell")) |value| if (value != .string)
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command field \"shell\" must be a string") };
    if (parsed.value.object.get("login")) |value| if (value != .bool)
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command field \"login\" must be a boolean") };
    if (parsed.value.object.get("tty")) |value| if (value != .bool)
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command field \"tty\" must be a boolean") };
    const yield_time_ms = tool_args.optionalIntArg(parsed.value.object, "yield_time_ms");
    if (yield_time_ms) |value| if (value < 0) return .{ .failure = try ctx.allocator.dupe(u8, "yield_time_ms must not be negative") };
    const max_output_tokens = tool_args.optionalIntArg(parsed.value.object, "max_output_tokens");
    if (max_output_tokens) |value| if (value < 0) return .{ .failure = try ctx.allocator.dupe(u8, "max_output_tokens must not be negative") };
    const input = try ctx.allocator.create(ExecInput);
    errdefer ctx.allocator.destroy(input);
    var shell_buffer: [4096]u8 = undefined;
    const default_shell = shell_resolver.configuredOrDefaultLoginShellInto(&shell_buffer);
    input.* = .{
        .cmd = try ctx.allocator.dupe(u8, cmd_value.string),
        .workdir = try ctx.allocator.dupe(u8, tool_args.optionalStringArg(parsed.value.object, "workdir") orelse "."),
        .shell = try ctx.allocator.dupe(u8, tool_args.optionalStringArg(parsed.value.object, "shell") orelse default_shell),
        .login = tool_args.optionalBoolArg(parsed.value.object, "login") orelse false,
        .tty = tool_args.optionalBoolArg(parsed.value.object, "tty") orelse false,
    };
    errdefer input.deinit(ctx.allocator);
    if (yield_time_ms) |value| input.yield_time_ms = @intCast(value);
    if (max_output_tokens) |value| input.max_output_tokens = @intCast(value);
    return .{ .input = .{ .ptr = input, .deinit_fn = deinitExec } };
}

pub fn decodeWrite(ctx: tool_dispatch.DispatchContext, raw: []const u8) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    var parsed = std.json.parseFromSlice(std.json.Value, ctx.allocator, raw, .{}) catch {
        return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin arguments must be valid JSON") };
    };
    defer parsed.deinit();
    if (parsed.value != .object) return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin arguments must be an object") };
    const id = parsed.value.object.get("session_id") orelse return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin requires integer field \"session_id\"") };
    if (id != .integer or id.integer < 1) return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin field \"session_id\" must be a positive integer") };
    const session_id = std.math.cast(u64, id.integer) orelse return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin session_id is out of range") };
    if (parsed.value.object.get("chars")) |value| if (value != .string)
        return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin field \"chars\" must be a string") };
    const chars = tool_args.optionalStringArg(parsed.value.object, "chars") orelse "";
    const yield_time_ms = tool_args.optionalIntArg(parsed.value.object, "yield_time_ms");
    if (yield_time_ms) |value| if (value < 0) return .{ .failure = try ctx.allocator.dupe(u8, "yield_time_ms must not be negative") };
    const max_output_tokens = tool_args.optionalIntArg(parsed.value.object, "max_output_tokens");
    if (max_output_tokens) |value| if (value < 0) return .{ .failure = try ctx.allocator.dupe(u8, "max_output_tokens must not be negative") };
    const input = try ctx.allocator.create(WriteInput);
    errdefer ctx.allocator.destroy(input);
    input.* = .{
        .session_id = session_id,
        .chars = try ctx.allocator.dupe(u8, chars),
    };
    errdefer input.deinit(ctx.allocator);
    if (yield_time_ms) |value| input.yield_time_ms = @intCast(value);
    if (max_output_tokens) |value| input.max_output_tokens = @intCast(value);
    return .{ .input = .{ .ptr = input, .deinit_fn = deinitWrite } };
}

pub fn validateExec(ctx: tool_dispatch.DispatchContext, erased: tool_dispatch.ToolInput) tool_dispatch.DispatchError!?[]u8 {
    const input = erased.as(ExecInput);
    if (std.mem.trim(u8, input.cmd, " \t\r\n").len == 0) return try ctx.allocator.dupe(u8, "exec_command field \"cmd\" must not be empty");
    if (std.mem.trim(u8, input.shell, " \t\r\n").len == 0) return try ctx.allocator.dupe(u8, "exec_command field \"shell\" must not be empty");
    if (!shell_resolver.isSupportedShell(input.shell)) return try ctx.allocator.dupe(u8, "exec_command field \"shell\" must be an absolute supported shell path");
    if (input.tty and !@import("../../core/execution/pseudo_terminal.zig").supported())
        return try ctx.allocator.dupe(u8, "exec_command tty=true is unavailable on this host");
    return null;
}

pub fn validateWrite(_: tool_dispatch.DispatchContext, _: tool_dispatch.ToolInput) tool_dispatch.DispatchError!?[]u8 {
    return null;
}

pub fn writePresentation(args: std.json.ObjectMap) ?tool_dispatch.CallPresentation {
    const chars = tool_args.optionalStringArg(args, "chars") orelse "";
    return .{
        .activity_kind = .command,
        .action_label = if (chars.len == 0) "Waiting for" else "Interacting with",
        .completed_action_label = if (chars.len == 0) "Waited for" else "Interacted with",
        .label_arg_kind = .session_id,
        .label_arg_default = "exec session",
    };
}

pub fn callExec(ctx: tool_dispatch.DispatchContext, erased: tool_dispatch.ToolInput) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const input = erased.as(ExecInput);
    const manager = ctx.unified_exec orelse return .{ .failure = try ctx.allocator.dupe(u8, "exec_command is unavailable on this host") };
    const cwd = pathing.resolveWorkspaceOrExternalPath(ctx.allocator, ctx.workspace_root, input.workdir) catch |err| {
        return .{ .failure = try ctx.allocator.print("exec_command working directory is invalid: {s}", .{@errorName(err)}) };
    };
    defer ctx.allocator.free(cwd);
    const command_context: command_admission.CommandContext = .{
        .command = input.cmd,
        .resolved_cwd = cwd,
        .target_os = builtin.target.os.tag,
        .environment = .{ .user = input.shell },
        .execution_mode = if (input.tty) .tty else .captured,
        .placement = .local,
    };
    const fingerprint = switch (ctx.execution_authority orelse {
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command requires command execution authority") };
    }) {
        .run_command => |authority| switch (authority) {
            .direct_only => |value| value,
            .shell_allowed => |value| value.fingerprint,
        },
        else => return .{ .failure = try ctx.allocator.dupe(u8, "exec_command received invalid execution authority") },
    };
    if (!fingerprint.matches(command_context)) {
        return .{ .failure = try ctx.allocator.dupe(u8, "exec_command execution authority does not match the requested command") };
    }
    // fork(byok): CodeMode. The command reaches this agent's tools with
    // `fxtool` while it runs; its shell's end ends that (`end_notice`).
    const registration = registerWithBridge(ctx);
    defer if (comptime tool_bridge.supported) if (registration) |value| tool_bridge.unfollow(value);
    var result = manager.exec(ctx.allocator, .{
        .command = input.cmd,
        .cwd = cwd,
        .shell = input.shell,
        .login = input.login,
        .tty = input.tty,
        .yield_time_ms = input.yield_time_ms,
        .max_output_tokens = input.max_output_tokens,
        .command_artifact_capability = ctx.session_child_capability,
        .command_artifact_dir = ctx.command_artifact_dir,
        .command_artifact_threshold = ctx.max_command_output_bytes,
        .output_sink = outputSink(ctx),
        .cancel_flag = ctx.cancel_flag,
        .mode = ctx.exec_mode,
        .identity = ctx.program_identity,
        .extra_environment = if (registration) |value| value.environment() else &.{},
        .path_folder = if (registration) |value| .{ .folder = value.helperDir(), .first = value.helperFirst() } else null,
        .end_notice = if (comptime !tool_bridge.supported) null else if (registration) |value| bridgeEndNotice(value) else null,
    }) catch |err| {
        if (err == error.Cancelled) return error.Cancelled;
        return .{ .failure = try ctx.allocator.print("exec_command failed: {s}", .{@errorName(err)}) };
    };
    defer result.deinit(ctx.allocator);
    reportResultMemory(ctx, result) catch return error.OutOfMemory;
    if (ctx.command_result_json_sink) |sink| {
        sink.* = commandResultJson(ctx.allocator, input.cmd, cwd, result) catch return error.OutOfMemory;
    }
    const body = formatResult(ctx, result, input.max_output_tokens) catch return error.OutOfMemory;
    return if (result.status == .exited and
        ((result.exit_code orelse 0) != 0 or result.signal != null))
        .{ .failure = body }
    else
        .{ .success = body };
}

pub fn callWrite(ctx: tool_dispatch.DispatchContext, erased: tool_dispatch.ToolInput) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const input = erased.as(WriteInput);
    const manager = ctx.unified_exec orelse return .{ .failure = try ctx.allocator.dupe(u8, "write_stdin is unavailable on this host") };
    var result = manager.writeStdin(ctx.allocator, .{
        .process_id = input.session_id,
        .chars = input.chars,
        .yield_time_ms = input.yield_time_ms,
        .max_output_tokens = input.max_output_tokens,
        .output_sink = outputSink(ctx),
        .cancel_flag = ctx.cancel_flag,
    }) catch |err| {
        if (err == error.Cancelled) return error.Cancelled;
        return .{ .failure = try ctx.allocator.print("write_stdin failed: {s}", .{@errorName(err)}) };
    };
    defer result.deinit(ctx.allocator);
    reportResultMemory(ctx, result) catch return error.OutOfMemory;
    if (ctx.command_result_json_sink) |sink| {
        sink.* = commandResultJson(
            ctx.allocator,
            result.command orelse "",
            result.cwd orelse "",
            result,
        ) catch return error.OutOfMemory;
    }
    const body = formatResult(ctx, result, input.max_output_tokens) catch return error.OutOfMemory;
    return if (result.status == .exited and
        ((result.exit_code orelse 0) != 0 or result.signal != null))
        .{ .failure = body }
    else
        .{ .success = body };
}

/// fork(byok): registers the command this call is about to start with the
/// `fxtool` bridge, with this call following it, when the agent lends its
/// commands its tools (`DispatchContext.tool_bridge_agent`). Null where the
/// bridge does not exist, when the agent lends nothing, or when the bridge
/// refuses; the command then runs without `fxtool`. The caller must
/// `unfollow` what this returns once the call returns.
fn registerWithBridge(ctx: tool_dispatch.DispatchContext) ?*tool_bridge.Registration {
    if (comptime !tool_bridge.supported) return null;
    const agent = ctx.tool_bridge_agent orelse return null;
    return tool_bridge.register(agent, ctx.tool_bridge_row, ctx.tool_bridge_root_user_intent_context, .{
        .chat = ctx.program_identity.session_id,
        .agent = ctx.program_identity.agent,
        .workspace_root = if (ctx.workspace_root.len > 0) ctx.workspace_root else null,
        .fx_version = fx_version,
        .tools = true,
    }) catch |err| {
        debug_trace.logf("tool-bridge", "exec_command not registered with the bridge err={s}", .{@errorName(err)});
        return null;
    };
}

/// fork(byok): ends the command's `fxtool` access when its shell ends.
fn bridgeEndNotice(registration: *const tool_bridge.Registration) unified_exec.Manager.EndNotice {
    return .{ .id = tool_bridge.commandId(registration), .notify = tool_bridge.commandEnded };
}

fn outputSink(ctx: tool_dispatch.DispatchContext) ?unified_exec.Manager.OutputSink {
    const context = ctx.output_chunk_ctx orelse return null;
    const callback = ctx.on_output_chunk orelse return null;
    return .{
        .context = context,
        .lifecycle_id = ctx.output_chunk_lifecycle_id,
        .callback = callback,
        .drained = ctx.on_output_drained,
    };
}

fn reportResultMemory(ctx: tool_dispatch.DispatchContext, result: unified_exec.Manager.Result) !void {
    // fork(byok): upstream's ToolResultMemory has no command artifact handle;
    // the artifact paths reach hosts through the command result JSON
    // (`output_file`, `stdout_file`, `stderr_file`).
    var memory: types.ToolResultMemory = .{};
    if (result.status == .exited) {
        if (result.signal) |signal| {
            memory.command_process_presentation = .{ .signal = signal };
        } else if (result.exit_code) |code| {
            memory.command_process_presentation = .{ .exit_code = code };
        }
    }
    if (memory.command_process_presentation != null) {
        tool_dispatch.reportToolResultMemory(ctx, memory);
    }
    _ = ctx.allocator;
}

fn commandResultJson(alloc: Allocator, command: []const u8, cwd: []const u8, result: unified_exec.Manager.Result) ![]u8 {
    var foreground = command_contract.CommandResult{
        .command = command,
        .cwd = cwd,
        .exit_code = if (result.exit_code) |code| @as(i64, code) else null,
        .signal = if (result.signal) |signal| @as(u32, signal) else null,
        .duration_ms = @intFromFloat(result.wall_time_seconds * 1000.0),
        .stdout_bytes = result.stdout_bytes,
        .stderr_bytes = result.stderr_bytes,
        .truncated = result.stdout_truncated or result.stderr_truncated,
        .process_id = result.process_id,
    };
    if (result.output_file) |path| foreground.output_file = path;
    if (result.stdout_file) |path| foreground.stdout_file = path;
    if (result.stderr_file) |path| foreground.stderr_file = path;
    return foreground.toJson(alloc);
}

/// fork(byok): the closing of a result body after its output's text.
const body_end = "\"}";

/// fork(byok): bytes kept between a view's shown halves and the markers fx
/// put in a stream it cut. That stream's kept halves are at least
/// `limit / 2 - 3` bytes, and a view of at most `limit - marker_guard_bytes`
/// shows at most `limit / 2 - 4` from each end, so it never reaches them.
const marker_guard_bytes: usize = 8;

/// fork(byok): the model's view of a command result. The state comes first
/// (`session_id` while the command runs, `exit_code` or `signal` once it has
/// ended), then `wall_time_seconds`, `chunk_id`, `original_token_count`, and
/// `output` last. The body stays within `inlineResultBytes`, so the generic
/// 4 KiB preview of a stored result never replaces it: output that does not
/// fit keeps its start and end around one marker that counts the bytes left
/// out and says how to read them. Caller owns the body.
fn formatResult(ctx: tool_dispatch.DispatchContext, result: unified_exec.Manager.Result, max_output_tokens: ?u64) ![]u8 {
    const alloc = ctx.allocator;
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const joined = try joinOutput(alloc, result);
    defer alloc.free(joined);
    try writeHeader(&out.writer, result);
    const fixed_bytes = out.written().len + body_end.len;
    const budget = inlineResultBytes(ctx);
    const core_cut = result.stdout_truncated or result.stderr_truncated;
    if (!core_cut and fixed_bytes + encodedBytes(joined) <= budget) {
        try std.json.Stringify.encodeJsonStringChars(joined, .{}, &out.writer);
    } else {
        try writeCutOutput(ctx, &out.writer, result, joined, .{
            .room = budget -| fixed_bytes,
            .max_content = if (core_cut) unified_exec.maxOutputBytes(max_output_tokens) -| marker_guard_bytes else joined.len,
        });
    }
    try out.writer.writeAll(body_end);
    return out.toOwnedSlice();
}

/// fork(byok): stdout, then a newline and stderr when both have text.
/// Caller owns the text.
fn joinOutput(alloc: Allocator, result: unified_exec.Manager.Result) ![]u8 {
    if (result.stdout.len == 0 or result.stderr.len == 0) return std.mem.concat(alloc, u8, &.{ result.stdout, result.stderr });
    return std.mem.concat(alloc, u8, &.{ result.stdout, "\n", result.stderr });
}

/// fork(byok): every key of a result body up to the opening quote of
/// `output`'s text.
fn writeHeader(writer: *std.Io.Writer, result: unified_exec.Manager.Result) !void {
    try writer.writeByte('{');
    try writeState(writer, result);
    try writer.print(",\"wall_time_seconds\":{d:.3}", .{result.wall_time_seconds});
    if (result.chunk_id) |chunk_id| {
        try writer.writeAll(",\"chunk_id\":");
        try std.json.Stringify.value(chunk_id[0..], .{}, writer);
    }
    const original_token_count = (result.stdout_bytes +| result.stderr_bytes +| 3) / 4;
    try writer.print(",\"original_token_count\":{d},\"output\":\"", .{original_token_count});
}

/// fork(byok): a running command's session, or how an ended one ended. A
/// snapshot of a running command can carry an exit code; the model gets it
/// with the poll that reports the end.
fn writeState(writer: *std.Io.Writer, result: unified_exec.Manager.Result) !void {
    switch (result.status) {
        .running => if (result.process_id) |id|
            try writer.print("\"session_id\":{d}", .{id})
        else
            try writer.writeAll("\"session_id\":null"),
        .exited => if (result.signal) |signal|
            try writer.print("\"signal\":{d}", .{signal})
        else if (result.exit_code) |code|
            try writer.print("\"exit_code\":{d}", .{code})
        else
            try writer.writeAll("\"exit_code\":null"),
    }
}

/// fork(byok): the most bytes a command result body may take: the session's
/// tool result limit, and never more than the result store keeps inline.
fn inlineResultBytes(ctx: tool_dispatch.DispatchContext) usize {
    return @min(ctx.max_tool_result_bytes, result_store.large_result_threshold_bytes);
}

/// fork(byok): bytes `text` takes as JSON string characters.
fn encodedBytes(text: []const u8) usize {
    var buffer: [64]u8 = undefined;
    var counter: std.Io.Writer.Discarding = .init(&buffer);
    // A discarding writer never fails.
    std.json.Stringify.encodeJsonStringChars(text, .{}, &counter.writer) catch unreachable;
    return @intCast(counter.fullCount());
}

/// fork(byok): how much of a command's output a cut view may show:
/// `max_content` bytes of content, encoded in at most `room` bytes with the
/// marker.
const ViewLimits = struct { room: usize, max_content: usize };

/// fork(byok): writes a view of `joined` that keeps its start and end around
/// one marker. The whole output goes to the session's tool results first, so
/// the marker can name the handle that reads it. When even the marker does
/// not fit, the body passes the budget and the pipeline previews it; the
/// state still comes first.
fn writeCutOutput(
    ctx: tool_dispatch.DispatchContext,
    writer: *std.Io.Writer,
    result: unified_exec.Manager.Result,
    joined: []const u8,
    limits: ViewLimits,
) !void {
    const handle = try keepOutput(ctx, joined);
    defer if (handle) |value| ctx.allocator.free(value);
    var notice: ViewNotice = .{
        .omitted_bytes = result.stdout_bytes +| result.stderr_bytes,
        .handle = handle,
        .kept_bytes = joined.len,
        .core_cut = result.stdout_truncated or result.stderr_truncated,
    };
    const widest_marker = try encodedMarkerBytes(ctx.allocator, notice);
    const shown = fitEnds(joined, limits.max_content, limits.room -| widest_marker);
    notice.omitted_bytes = omittedBytes(result, shown, joined.len);
    var marker: std.Io.Writer.Allocating = .init(ctx.allocator);
    defer marker.deinit();
    try writeViewMarker(&marker.writer, notice);
    try std.json.Stringify.encodeJsonStringChars(shown.head, .{}, writer);
    try std.json.Stringify.encodeJsonStringChars(marker.written(), .{}, writer);
    try std.json.Stringify.encodeJsonStringChars(shown.tail, .{}, writer);
}

/// fork(byok): the largest start and end of `text` that `unified_exec.ends`
/// keeps for a content size of at most `max_content` and whose JSON encoding
/// fits in `room` bytes; empty ends when nothing fits. Pure. The encoded size
/// only grows with the content size, so a binary search finds it.
fn fitEnds(text: []const u8, max_content: usize, room: usize) unified_exec.Ends {
    // A shown byte takes at least one encoded byte and each edge moves at
    // most a character's worth, so a larger content size cannot fit.
    var low: usize = 0;
    var high: usize = @min(max_content, room +| 2 * text_utils.max_incomplete_utf8_tail);
    while (low < high) {
        const middle = low + (high - low + 1) / 2;
        if (endsEncodedBytes(unified_exec.ends(text, middle)) <= room) low = middle else high = middle - 1;
    }
    const shown = unified_exec.ends(text, low);
    if (endsEncodedBytes(shown) > room) return .{ .head = "", .tail = "" };
    return shown;
}

fn endsEncodedBytes(shown: unified_exec.Ends) usize {
    return encodedBytes(shown.head) +| encodedBytes(shown.tail);
}

/// fork(byok): the command's bytes a view leaves out: its totals less the
/// bytes it shows, not counting the newline that joins stdout and stderr.
/// Exact for UTF-8 output; a byte shown as `\xNN` counts as four.
fn omittedBytes(result: unified_exec.Manager.Result, shown: unified_exec.Ends, joined_len: usize) usize {
    var shown_bytes = shown.head.len + shown.tail.len;
    if (result.stdout.len > 0 and result.stderr.len > 0) {
        const newline = result.stdout.len;
        const in_tail = shown.tail.len > 0 and newline >= joined_len - shown.tail.len;
        if (newline < shown.head.len or in_tail) shown_bytes -= 1;
    }
    return (result.stdout_bytes +| result.stderr_bytes) -| shown_bytes;
}

/// fork(byok): keeps a command's whole joined output in the session's tool
/// results, so read_tool_result can read what a view leaves out. Null when
/// the session keeps no tool results, when the text is not model-safe (a NUL
/// byte), or when it is longer than the store takes. Caller owns the handle.
fn keepOutput(ctx: tool_dispatch.DispatchContext, output: []const u8) error{OutOfMemory}!?[]u8 {
    if (ctx.session_child_capability == null and ctx.tool_result_dir == null) return null;
    if (!text_utils.isModelSafeText(output) or output.len > result_store.stored_text_max_bytes) return null;
    const stored = if (ctx.session_child_capability) |capability|
        result_store.storeLargeResultManaged(ctx.allocator, capability, ctx.tool_call_id, ctx.tool_call_name, output)
    else
        result_store.storeLargeResult(ctx.allocator, ctx.tool_result_dir.?, ctx.tool_call_id, ctx.tool_call_name, output);
    return stored catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        // Safe to go on: the view's marker then says the bytes were not kept.
        debug_trace.logf("tools", "exec output not kept err={s} bytes={d}", .{ @errorName(err), output.len });
        return null;
    };
}

/// fork(byok): what a view's marker says: the bytes it left out, and where
/// to read them when the session kept the output.
const ViewNotice = struct {
    omitted_bytes: usize,
    handle: ?[]const u8,
    /// Bytes under `handle`: the whole output, or what fx kept of a stream
    /// it cut when `core_cut`.
    kept_bytes: usize,
    core_cut: bool,
};

/// fork(byok): the one marker a view shows the model, in one of three
/// wordings: the handle reads the whole output, the handle reads what fx
/// kept of it, or nothing was kept.
fn writeViewMarker(writer: *std.Io.Writer, notice: ViewNotice) !void {
    const rerun = "rerun the command with a filter or redirect its output to a file";
    const handle = notice.handle orelse
        return writer.print("\n[... {d} bytes omitted and not kept; " ++ rerun ++ " ...]\n", .{notice.omitted_bytes});
    if (!notice.core_cut) return writer.print(
        "\n[... {d} bytes omitted; read_tool_result with handle {s} reads the whole output, {d} bytes ...]\n",
        .{ notice.omitted_bytes, handle, notice.kept_bytes },
    );
    return writer.print(
        "\n[... {d} bytes omitted; read_tool_result with handle {s} reads the {d} bytes fx kept (its start and end); for the rest " ++ rerun ++ " ...]\n",
        .{ notice.omitted_bytes, handle, notice.kept_bytes },
    );
}

/// fork(byok): bytes the marker takes as JSON string characters with its
/// count at its widest.
fn encodedMarkerBytes(alloc: Allocator, notice: ViewNotice) !usize {
    var marker: std.Io.Writer.Allocating = .init(alloc);
    defer marker.deinit();
    try writeViewMarker(&marker.writer, notice);
    return encodedBytes(marker.written());
}

pub fn readsOnly(_: tool_dispatch.ToolInput) bool {
    return false;
}
pub fn irreversible(_: tool_dispatch.ToolInput) bool {
    return true;
}

test "unified exec tool formats a completed result" {
    var result: unified_exec.Manager.Result = .{
        .chunk_id = .{ 'a', '1', 'b', '2', 'c', '3' },
        .status = .exited,
        .exit_code = 0,
        .stdout = try std.testing.allocator.dupe(u8, "ok"),
        .stderr = try std.testing.allocator.dupe(u8, ""),
        .stdout_bytes = 2,
        .stderr_bytes = 0,
        .stdout_truncated = false,
        .stderr_truncated = false,
    };
    defer result.deinit(std.testing.allocator);
    const body = try formatResult(.{ .allocator = std.testing.allocator }, result, null);
    defer std.testing.allocator.free(body);
    try std.testing.expect(std.mem.find(u8, body, "\"exit_code\":0") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"chunk_id\":\"a1b2c3\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"output\":\"ok\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"wall_time_seconds\":0.000") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"original_token_count\":1") != null);
}

/// fork(byok): a result as the manager returns it, owning copies of the
/// streams, with `stdout_bytes` and `stderr_bytes` set to their lengths.
fn testResult(alloc: Allocator, stdout: []const u8, stderr: []const u8) !unified_exec.Manager.Result {
    const out = try alloc.dupe(u8, stdout);
    errdefer alloc.free(out);
    return .{
        .stdout = out,
        .stderr = try alloc.dupe(u8, stderr),
        .stdout_bytes = stdout.len,
        .stderr_bytes = stderr.len,
        .stdout_truncated = false,
        .stderr_truncated = false,
    };
}

/// fork(byok): 2,400 numbered lines and a verdict, like the command whose
/// verdict line the model never saw. Caller owns the text.
fn testVerdictOutput(alloc: Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    for (1..2401) |line| try out.writer.print("line {d} ......................\n", .{line});
    try out.writer.writeAll("FINAL_VERDICT_OK\n");
    return out.toOwnedSlice();
}

/// fork(byok): the exec_command body of that verdict output with exit code
/// 3, formatted with no store. Caller owns the body.
fn testVerdictBody(alloc: Allocator) ![]u8 {
    const stdout = try testVerdictOutput(alloc);
    defer alloc.free(stdout);
    var result = try testResult(alloc, stdout, "");
    defer result.deinit(alloc);
    result.exit_code = 3;
    return formatResult(.{ .allocator = alloc }, result, null);
}

/// fork(byok): a cut view's start, the count its one marker gives, the
/// marker, and its end.
const TestView = struct { head: []const u8, omitted: usize, marker: []const u8, tail: []const u8 };

fn testView(output: []const u8) !TestView {
    const open = "\n[... ";
    const close = " ...]\n";
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, output, "bytes omitted"));
    const start = std.mem.find(u8, output, open) orelse return error.TestExpectedMarker;
    const end = (std.mem.findPos(u8, output, start, close) orelse return error.TestExpectedMarker) + close.len;
    const count_end = std.mem.findScalarPos(u8, output, start + open.len, ' ') orelse return error.TestExpectedMarker;
    return .{
        .head = output[0..start],
        .omitted = try std.fmt.parseInt(usize, output[start + open.len .. count_end], 10),
        .marker = output[start..end],
        .tail = output[end..],
    };
}

/// fork(byok): the handle a view's marker names.
fn testHandle(marker: []const u8) ![]const u8 {
    const before = "read_tool_result with handle ";
    const start = (std.mem.find(u8, marker, before) orelse return error.TestExpectedHandle) + before.len;
    const end = std.mem.findScalarPos(u8, marker, start, ' ') orelse return error.TestExpectedHandle;
    return marker[start..end];
}

test "fork(byok): the state of an exec result comes before its output" {
    const alloc = std.testing.allocator;
    const Case = struct {
        status: unified_exec.Manager.Status,
        exit_code: ?i32 = null,
        signal: ?u8 = null,
        process_id: ?u64 = null,
        state: []const u8,
    };
    const cases = [_]Case{
        .{ .status = .exited, .exit_code = 3, .state = "{\"exit_code\":3," },
        .{ .status = .exited, .signal = 9, .state = "{\"signal\":9," },
        .{ .status = .running, .process_id = 7, .state = "{\"session_id\":7," },
        .{ .status = .exited, .state = "{\"exit_code\":null," },
        // A running command's snapshot can carry an exit code it has not
        // reported yet; while it runs the model sees only its session.
        .{ .status = .running, .exit_code = 0, .process_id = 7, .state = "{\"session_id\":7," },
    };
    for (cases) |case| {
        var result = try testResult(alloc, "ok", "");
        defer result.deinit(alloc);
        result.status = case.status;
        result.exit_code = case.exit_code;
        result.signal = case.signal;
        result.process_id = case.process_id;
        const body = try formatResult(.{ .allocator = alloc }, result, null);
        defer alloc.free(body);
        try std.testing.expect(std.mem.startsWith(u8, body, case.state));
        try std.testing.expect(std.mem.endsWith(u8, body, ",\"output\":\"ok\"}"));
        const states = std.mem.count(u8, body, "\"exit_code\"") + std.mem.count(u8, body, "\"signal\"") +
            std.mem.count(u8, body, "\"session_id\"");
        try std.testing.expectEqual(@as(usize, 1), states);
    }
}

test "fork(byok): an exec call's output sink carries the drain tick" {
    const Hooks = struct {
        fn chunk(_: *anyopaque, _: ?types.ToolLifecycleId, _: command_contract.CommandOutputStream, _: []const u8) anyerror!void {}
        fn drained(_: *anyopaque, _: ?types.ToolLifecycleId) void {}
    };
    var context: u8 = 0;
    var ctx: tool_dispatch.DispatchContext = .{
        .allocator = std.testing.allocator,
        .output_chunk_ctx = @ptrCast(&context),
        .on_output_chunk = Hooks.chunk,
        .on_output_drained = Hooks.drained,
    };
    try std.testing.expect(outputSink(ctx).?.drained.? == Hooks.drained);
    ctx.on_output_drained = null;
    try std.testing.expect(outputSink(ctx).?.drained == null);
}

test "fork(byok): an exec result larger than the inline size shows its state, start and end" {
    const alloc = std.testing.allocator;
    const body = try testVerdictBody(alloc);
    defer alloc.free(body);
    try std.testing.expect(body.len <= result_store.large_result_threshold_bytes);
    try std.testing.expect(std.mem.startsWith(u8, body, "{\"exit_code\":3,"));
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const output = parsed.value.object.get("output").?.string;
    try std.testing.expect(std.mem.startsWith(u8, output, "line 1 ......................\n"));
    try std.testing.expect(std.mem.endsWith(u8, output, "line 2400 ......................\nFINAL_VERDICT_OK\n"));
    const view = try testView(output);
    const stdout = try testVerdictOutput(alloc);
    defer alloc.free(stdout);
    try std.testing.expectEqual(stdout.len - view.head.len - view.tail.len, view.omitted);
    // The view uses the inline size, not the 4 KiB preview of a stored result.
    try std.testing.expect(view.head.len + view.tail.len > 12_000);
    try std.testing.expect(std.mem.find(u8, view.marker, " bytes omitted and not kept; rerun the command") != null);
}

test "fork(byok): the result store keeps an exec result whole" {
    const alloc = std.testing.allocator;
    const body = try testVerdictBody(alloc);
    defer alloc.free(body);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try @import("../../core/shared/io.zig").dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    const inline_cap = (tool_dispatch.DispatchContext{ .allocator = alloc }).max_tool_result_bytes;
    const prepared = try result_store.prepare(alloc, dir, "call_1", "exec_command", body.len, body, inline_cap);
    defer alloc.free(@constCast(prepared.model_output));
    defer if (prepared.memory.output_handle) |handle| alloc.free(@constCast(handle));
    defer if (prepared.memory.preview) |preview| alloc.free(@constCast(preview));
    try std.testing.expect(!prepared.memory.truncated);
    try std.testing.expectEqualStrings(body, prepared.model_output);
}

/// fork(byok): formats `result` and returns its parsed body; the caller
/// deinits it. The output is `.object.get("output").?.string`.
fn testParsedBody(ctx: tool_dispatch.DispatchContext, result: unified_exec.Manager.Result, max_output_tokens: ?u64) !std.json.Parsed(std.json.Value) {
    const body = try formatResult(ctx, result, max_output_tokens);
    defer ctx.allocator.free(body);
    return std.json.parseFromSlice(std.json.Value, ctx.allocator, body, .{});
}

test "fork(byok): the kept output of an exec result is read back by its handle" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try @import("../../core/shared/io.zig").dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    const ctx: tool_dispatch.DispatchContext = .{
        .allocator = alloc,
        .tool_result_dir = dir,
        .tool_call_id = "call_1",
        .tool_call_name = "exec_command",
    };
    const stdout = try testVerdictOutput(alloc);
    defer alloc.free(stdout);

    var whole = try testResult(alloc, stdout, "warning\n");
    defer whole.deinit(alloc);
    var whole_body = try testParsedBody(ctx, whole, null);
    defer whole_body.deinit();
    const whole_view = try testView(whole_body.value.object.get("output").?.string);
    // The joining newline is shown at the start of the view's end.
    try std.testing.expectEqual(stdout.len + 8 - (whole_view.head.len + whole_view.tail.len - 1), whole_view.omitted);
    const whole_wording = try alloc.print(" reads the whole output, {d} bytes ...]\n", .{stdout.len + 1 + 8});
    defer alloc.free(whole_wording);
    try std.testing.expect(std.mem.endsWith(u8, whole_view.marker, whole_wording));
    const handle = try testHandle(whole_view.marker);
    try std.testing.expect(std.mem.find(u8, whole_view.head, "line 600 ") == null);
    const found = try result_store.searchByQuery(alloc, dir, handle, "line 600 ");
    defer alloc.free(found);
    try std.testing.expect(std.mem.find(u8, found, "line 600 ......................") != null);
    const range = try result_store.readByRange(alloc, dir, handle, 0, 64);
    defer alloc.free(range);
    try std.testing.expect(std.mem.find(u8, range, "line 1 ......................\nline 2 ") != null);

    // A command that fx itself cut: the handle reads what fx kept.
    const kept = try std.mem.concat(alloc, u8, &.{ stdout[0..2_000], "\n[... 73017 bytes omitted ...]\n", stdout[stdout.len - 2_000 ..] });
    defer alloc.free(kept);
    var cut = try testResult(alloc, kept, "");
    defer cut.deinit(alloc);
    cut.stdout_bytes = stdout.len;
    cut.stdout_truncated = true;
    var cut_body = try testParsedBody(ctx, cut, 1_000);
    defer cut_body.deinit();
    const cut_view = try testView(cut_body.value.object.get("output").?.string);
    const cut_wording = try alloc.print(" reads the {d} bytes fx kept (its start and end); for the rest rerun the command", .{kept.len});
    defer alloc.free(cut_wording);
    try std.testing.expect(std.mem.find(u8, cut_view.marker, cut_wording) != null);
    try std.testing.expectEqual(stdout.len - cut_view.head.len - cut_view.tail.len, cut_view.omitted);

    // Text the store does not take, such as a NUL byte, is not kept.
    stdout[10] = 0;
    var nul = try testResult(alloc, stdout, "");
    defer nul.deinit(alloc);
    var nul_body = try testParsedBody(ctx, nul, null);
    defer nul_body.deinit();
    const nul_view = try testView(nul_body.value.object.get("output").?.string);
    try std.testing.expect(std.mem.find(u8, nul_view.marker, " bytes omitted and not kept; rerun the command") != null);
    try std.testing.expect(std.mem.find(u8, nul_view.marker, "read_tool_result") == null);
}

test "fork(byok): an exec view fits its budget for any text and any limit" {
    const alloc = std.testing.allocator;
    const plain = try testVerdictOutput(alloc);
    defer alloc.free(plain);
    const quotes = try alloc.alloc(u8, 20_000);
    defer alloc.free(quotes);
    @memset(quotes, '"');
    const controls = try alloc.alloc(u8, 20_000);
    defer alloc.free(controls);
    @memset(controls, 0x01);
    for ([_][]const u8{ plain, quotes, controls }) |text| {
        var previous: usize = 0;
        var room: usize = 0;
        while (room <= 20_000) : (room += 997) {
            const shown = fitEnds(text, text.len, room);
            try std.testing.expect(encodedBytes(shown.head) + encodedBytes(shown.tail) <= room);
            try std.testing.expect(shown.head.len + shown.tail.len >= previous);
            previous = shown.head.len + shown.tail.len;
        }
    }
    for ([_]?u64{ 0, 1, 2 }) |tokens| for ([_]usize{ 0, 1024 }) |max_bytes| for ([_]bool{ false, true }) |core_cut| {
        var result = try testResult(alloc, plain, "");
        defer result.deinit(alloc);
        result.exit_code = 0;
        result.stdout_truncated = core_cut;
        const body = try formatResult(.{ .allocator = alloc, .max_tool_result_bytes = max_bytes }, result, tokens);
        defer alloc.free(body);
        try std.testing.expect(std.mem.startsWith(u8, body, "{\"exit_code\":0,"));
        if (max_bytes == 1024) try std.testing.expect(body.len <= 1024);
    };

    // fx kept 4,000 bytes for 1,000 tokens; the view shows no more of them.
    const kept = try std.mem.concat(alloc, u8, &.{ plain[0..2_000], "\n[... 73017 bytes omitted ...]\n", plain[plain.len - 2_000 ..] });
    defer alloc.free(kept);
    var cut = try testResult(alloc, kept, "");
    defer cut.deinit(alloc);
    cut.stdout_bytes = plain.len;
    cut.stdout_truncated = true;
    var cut_body = try testParsedBody(.{ .allocator = alloc }, cut, 1_000);
    defer cut_body.deinit();
    const view = try testView(cut_body.value.object.get("output").?.string);
    try std.testing.expect(view.head.len + view.tail.len <= 4_000);
}

test "fork(byok): an exec_command call that cuts two large streams shows one marker" {
    if (builtin.target.os.tag == .windows or !unified_exec.Manager.supported()) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var manager = unified_exec.Manager.init(alloc);
    defer manager.deinit();
    const command = "yes out | head -n 20000; yes err | head -n 20000 >&2";
    for ([_]u64{ 100, 1_000, 3_000 }) |tokens| {
        var input: ExecInput = .{
            .cmd = try alloc.dupe(u8, command),
            .workdir = try alloc.dupe(u8, test_tmp),
            .shell = try alloc.dupe(u8, "/bin/sh"),
            .yield_time_ms = 10_000,
            .max_output_tokens = tokens,
        };
        defer input.deinit(alloc);
        var call_arena = std.heap.ArenaAllocator.init(alloc);
        defer call_arena.deinit();
        const ctx: tool_dispatch.DispatchContext = .{
            .allocator = call_arena.allocator(),
            .workspace_root = test_tmp,
            .unified_exec = &manager,
            .execution_authority = .{ .run_command = .{ .direct_only = .{
                .command = command,
                .resolved_cwd = test_tmp,
                .target_os = builtin.target.os.tag,
                .environment = .{ .user = "/bin/sh" },
                .execution_mode = .captured,
                .placement = .local,
            } } },
        };
        const body = switch (try callExec(ctx, .{ .ptr = @ptrCast(&input), .deinit_fn = deinitExec })) {
            .success => |text| text,
            else => return error.TestUnexpectedResult,
        };
        try std.testing.expect(std.mem.startsWith(u8, body, "{\"exit_code\":0,"));
        var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
        defer parsed.deinit();
        const output = parsed.value.object.get("output").?.string;
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, output, "bytes omitted"));
        try std.testing.expect(std.mem.startsWith(u8, output, "out\n"));
        try std.testing.expect(std.mem.endsWith(u8, output, "err\n"));
    }
}

test "write stdin presentation distinguishes polling from interaction" {
    var empty = try std.json.parseFromSlice(
        std.json.Value,
        std.testing.allocator,
        "{\"session_id\":7}",
        .{},
    );
    defer empty.deinit();
    const waited = writePresentation(empty.value.object).?;
    try std.testing.expectEqualStrings("Waiting for", waited.action_label);
    try std.testing.expectEqualStrings("Waited for", waited.completed_action_label);

    var input = try std.json.parseFromSlice(
        std.json.Value,
        std.testing.allocator,
        "{\"session_id\":7,\"chars\":\"yes\\n\"}",
        .{},
    );
    defer input.deinit();
    const interacted = writePresentation(input.value.object).?;
    try std.testing.expectEqualStrings("Interacting with", interacted.action_label);
    try std.testing.expectEqualStrings("Interacted with", interacted.completed_action_label);
}

/// fork(byok): an agent that lends commands one tool, `read_file`, for the
/// CodeMode test below.
const TestBridgeAgent = struct {
    const capability = @import("../../core/tool_bridge/tool_bridge.zig").capability;
    calls: std.atomic.Value(u32) = .init(0),

    fn lend(self: *TestBridgeAgent, id: u32) capability.AgentCapability {
        return .{ .context = @ptrCast(self), .id = id, .open_fn = open };
    }

    fn open(raw: *anyopaque, _: Allocator, _: capability.Opening) anyerror!capability.Capability {
        return .{ .context = raw, .authorize_fn = authorize, .call_fn = call, .lookup_fn = lookup };
    }

    fn authorize(_: *anyopaque, _: Allocator, _: []const u8, tool: []const u8, _: []const u8) anyerror!capability.Authorization {
        if (std.mem.eql(u8, tool, "read_file")) return .{ .allow = .{} };
        return .{ .deny = "Only read_file is lent." };
    }

    fn call(raw: *anyopaque, arena: Allocator, _: []const u8, _: []const u8, arguments_json: []const u8, _: @FieldType(capability.Authorization, "allow"), _: *std.atomic.Value(bool)) anyerror!capability.CallOutcome {
        const self: *TestBridgeAgent = @ptrCast(@alignCast(raw));
        _ = self.calls.fetchAdd(1, .acq_rel);
        return .{ .status = .ok, .bytes = try arena.print("read {s}", .{arguments_json}) };
    }

    fn lookup(_: *anyopaque, _: Allocator, _: capability.Lookup, _: *std.atomic.Value(bool)) anyerror!capability.CallOutcome {
        return .{ .status = .ok, .bytes = "read_file\n" };
    }
};

// The resolved /tmp: on macOS it is a link to /private/tmp, and a command's
// authority names its resolved working directory.
const test_tmp = if (builtin.target.os.tag.isDarwin()) "/private/tmp" else "/tmp";

test "fork(byok): an exec_command command calls the agent's tools with fxtool, and its access ends with it" {
    if (comptime !tool_bridge.supported) return error.SkipZigTest;
    if (!@import("../../core/tool_bridge/tool_bridge.zig").helper.available()) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var manager = unified_exec.Manager.init(alloc);
    defer manager.deinit();
    // Last: collects the stop that the last registration's end starts.
    defer _ = tool_bridge.leaveStopForExit(@import("../../core/shared/io.zig").awakeMilliTimestamp() + tool_bridge.clean_end_stop_ms);
    var agent: TestBridgeAgent = .{};
    const agent_id = TestBridgeAgent.capability.nextAgentId();
    defer tool_bridge.agentEnded(agent_id);
    // Another command keeps the bridge running after the first one ends.
    const keeper = try tool_bridge.register(agent.lend(agent_id), null, "", .{});
    defer tool_bridge.commandEnded(tool_bridge.commandId(keeper));
    defer tool_bridge.unfollow(keeper);

    const command = "fxtool read_file '{\"path\":\"a.txt\"}'; echo \" exit=$?\"; fxtool write_file '{}' 2>/dev/null; echo \"exit=$?\"; printf %s \"$FX_TOOL_TOKEN\"";
    var input: ExecInput = .{
        .cmd = try alloc.dupe(u8, command),
        .workdir = try alloc.dupe(u8, test_tmp),
        .shell = try alloc.dupe(u8, "/bin/sh"),
        .yield_time_ms = 10_000,
    };
    defer input.deinit(alloc);
    // A call's allocator is its turn's arena.
    var call_arena = std.heap.ArenaAllocator.init(alloc);
    defer call_arena.deinit();
    const ctx: tool_dispatch.DispatchContext = .{
        .allocator = call_arena.allocator(),
        .workspace_root = test_tmp,
        .unified_exec = &manager,
        .tool_bridge_agent = agent.lend(agent_id),
        .program_identity = .{ .session_id = "chat-9" },
        .execution_authority = .{ .run_command = .{ .direct_only = .{
            .command = command,
            .resolved_cwd = test_tmp,
            .target_os = builtin.target.os.tag,
            .environment = .{ .user = "/bin/sh" },
            .execution_mode = .captured,
            .placement = .local,
        } } },
    };
    const result = try callExec(ctx, .{ .ptr = @ptrCast(&input), .deinit_fn = deinitExec });
    const body = switch (result) {
        .success => |text| text,
        .failure => |text| {
            std.debug.print("exec_command failed: {s}\n", .{text});
            return error.TestUnexpectedResult;
        },
        .rich => return error.TestUnexpectedResult,
    };
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const output = parsed.value.object.get("output").?.string;
    errdefer std.debug.print("output: {s}\n", .{output});
    try std.testing.expect(std.mem.startsWith(u8, output, "read {\"path\":\"a.txt\"} exit=0\nexit=5\n"));
    try std.testing.expectEqual(@as(u32, 1), agent.calls.load(.acquire));

    // The first command has ended, so its token reaches nothing now, while the
    // bridge still runs for the other command.
    // The combined output ends with fxtool's line on standard error.
    var lines = std.mem.splitScalar(u8, output, '\n');
    _ = lines.next();
    _ = lines.next();
    const old_token = lines.next().?;
    try std.testing.expectEqual(@as(usize, 64), old_token.len);
    const reused = [_]@import("../../core/execution/command_runner.zig").EnvironmentVariable{
        keeper.environment()[0],
        .{ .name = keeper.environment()[1].name, .value = old_token },
    };
    var late = try manager.exec(alloc, .{
        .command = "fxtool read_file '{}' 2>/dev/null; echo \"exit=$?\"",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
        .extra_environment = &reused,
        .path_folder = .{ .folder = keeper.helperDir() },
    });
    defer late.deinit(alloc);
    try std.testing.expectEqualStrings("exit=3\n", late.stdout);
    try std.testing.expectEqual(@as(u32, 1), agent.calls.load(.acquire));

    // A command without a terminal has no input, so arguments asked from
    // stdin with nothing piped are empty: a usage mistake at once, not a wait.
    var no_input = try manager.exec(alloc, .{
        .command = "fxtool read_file - 2>/dev/null; echo \"exit=$?\"",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
        .extra_environment = keeper.environment(),
        .path_folder = .{ .folder = keeper.helperDir() },
    });
    defer no_input.deinit(alloc);
    try std.testing.expectEqualStrings("exit=2\n", no_input.stdout);
    try std.testing.expectEqual(@as(u32, 1), agent.calls.load(.acquire));

    // A command that loops gets a summary line for its first results only,
    // and the last of those lines says so.
    const looper = try tool_bridge.register(agent.lend(agent_id), null, "", .{});
    defer tool_bridge.commandEnded(tool_bridge.commandId(looper));
    defer tool_bridge.unfollow(looper);
    var loop = try manager.exec(alloc, .{
        .command = "for i in 1 2 3 4 5; do fxtool read_file '{\"path\":\"a.txt\"}' >/dev/null; done",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
        .extra_environment = looper.environment(),
        .path_folder = .{ .folder = looper.helperDir() },
    });
    defer loop.deinit(alloc);
    errdefer std.debug.print("loop stderr: {s}\n", .{loop.stderr});
    try std.testing.expectEqual(@as(u32, 6), agent.calls.load(.acquire));
    try std.testing.expectEqual(@as(usize, tool_bridge.summarized_calls), std.mem.count(u8, loop.stderr, "fxtool: wrote "));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, loop.stderr, "later calls of this command print no summary"));
    try std.testing.expect(std.mem.endsWith(u8, loop.stderr, "print no summary.\n"));
}

test "fork(byok): on Windows a Git Bash command calls the agent's tools with fxtool.exe" {
    if (comptime builtin.target.os.tag != .windows) return error.SkipZigTest;
    if (!@import("../../core/tool_bridge/tool_bridge.zig").helper.available()) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    // The runner's environment, as fx's own: Git Bash is found under
    // ProgramFiles, and the bridge's folder under TEMP.
    const io_mod = @import("../../core/shared/io.zig");
    var environ = try std.process.Environ.createMap(std.testing.environ, alloc);
    defer environ.deinit();
    io_mod.setEnvironMap(&environ);
    defer io_mod.resetEnvironForTest();
    var shell_buffer: [4096]u8 = undefined;
    const shell = shell_resolver.configuredOrDefaultLoginShellInto(&shell_buffer);
    if (!std.ascii.eqlIgnoreCase(std.Io.Dir.path.basename(shell), "bash.exe")) return error.SkipZigTest;
    var manager = unified_exec.Manager.init(alloc);
    defer manager.deinit();
    // Last: collects the stop that the registration's end starts.
    defer _ = tool_bridge.leaveStopForExit(io_mod.awakeMilliTimestamp() + tool_bridge.clean_end_stop_ms);
    var agent: TestBridgeAgent = .{};
    const agent_id = TestBridgeAgent.capability.nextAgentId();
    defer tool_bridge.agentEnded(agent_id);
    const registration = try tool_bridge.register(agent.lend(agent_id), null, "", .{});
    defer tool_bridge.commandEnded(tool_bridge.commandId(registration));
    defer tool_bridge.unfollow(registration);

    var result = try manager.exec(alloc, .{
        .command = "fxtool read_file '{\"path\":\"a.txt\"}'; echo \" exit=$?\"; fxtool write_file '{}' 2>/dev/null; echo \"exit=$?\"; \"$FX_TOOL_BIN\" list >/dev/null; echo \"bin=$?\"",
        .cwd = ".",
        .shell = shell,
        .yield_time_ms = 20_000,
        .extra_environment = registration.environment(),
        .path_folder = .{ .folder = registration.helperDir(), .first = registration.helperFirst() },
    });
    defer result.deinit(alloc);
    errdefer std.debug.print("stdout: {s}\nstderr: {s}\n", .{ result.stdout, result.stderr });
    try std.testing.expectEqual(unified_exec.Manager.Status.exited, result.status);
    try std.testing.expectEqualStrings("read {\"path\":\"a.txt\"} exit=0\nexit=5\nbin=0\n", result.stdout);
    try std.testing.expectEqual(@as(u32, 1), agent.calls.load(.acquire));
}
