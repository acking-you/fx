const std = @import("std");
const builtin = @import("builtin");
const command_admission = @import("../../core/permissions/command_admission.zig");
const command_contract = @import("../../core/execution/command_contract.zig");
const pathing = @import("../../core/workspace/pathing.zig");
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
    const body = formatResult(ctx.allocator, result) catch return error.OutOfMemory;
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
    const body = formatResult(ctx.allocator, result) catch return error.OutOfMemory;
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

fn formatResult(alloc: Allocator, result: unified_exec.Manager.Result) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try out.writer.writeByte('{');
    var combined: std.ArrayList(u8) = .empty;
    defer combined.deinit(alloc);
    try combined.appendSlice(alloc, result.stdout);
    if (result.stderr.len > 0) {
        if (combined.items.len > 0) try combined.append(alloc, '\n');
        try combined.appendSlice(alloc, result.stderr);
    }
    if (result.chunk_id) |chunk_id| {
        try out.writer.writeAll("\"chunk_id\":");
        try std.json.Stringify.value(chunk_id[0..], .{}, &out.writer);
        try out.writer.writeByte(',');
    }
    try out.writer.print("\"wall_time_seconds\":{d:.3},\"output\":", .{result.wall_time_seconds});
    try std.json.Stringify.value(combined.items, .{}, &out.writer);
    if (result.exit_code) |code| try out.writer.print(",\"exit_code\":{d}", .{code});
    if (result.signal) |signal| try out.writer.print(",\"signal\":{d}", .{signal});
    if (result.process_id) |id| try out.writer.print(",\"session_id\":{d}", .{id});
    const original_token_count = (result.stdout_bytes +| result.stderr_bytes +| 3) / 4;
    try out.writer.print(",\"original_token_count\":{d}}}", .{original_token_count});
    return out.toOwnedSlice();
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
    const body = try formatResult(std.testing.allocator, result);
    defer std.testing.allocator.free(body);
    try std.testing.expect(std.mem.find(u8, body, "\"exit_code\":0") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"chunk_id\":\"a1b2c3\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"output\":\"ok\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"wall_time_seconds\":0.000") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"original_token_count\":1") != null);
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
