//! fork(byok): CodeMode's agent side. What an agent lends the `fxtool` bridge
//! (`src/core/tool_bridge/capability.zig`) for one request: the permission
//! check, the call, and the tool lookups, built over the agent's tool context
//! as the surface that owns the agent took it at that moment
//! (`docs/fork-port/code-mode.md`).
//!
//! A command reaches every tool the agent may call directly, built-in or a
//! host's own, except those that make no sense from a command (`callable`).
//! A call meets exactly the check the same agent's direct call would meet
//! then (`tool_runtime.checkBridgeCall`), and runs with the authority that
//! check gave it (`tool_runtime.executeToolCallAuthorized`).
const std = @import("std");
const tool_runtime = @import("tool_runtime.zig");
const tool_dispatch = @import("tool_dispatch.zig");
const toolbox = @import("toolbox.zig");
const model_tool_schema = @import("model_tool_schema.zig");
const agent_stream_provider = @import("../agent/stream_provider.zig");
const command_admission = @import("../permissions/command_admission.zig");
const lexical_relevance = @import("../shared/lexical_relevance.zig");
const sort_utils = @import("../shared/sort_utils.zig");
const text_utils = @import("../shared/text_utils.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const types = @import("../shared/types.zig");
const capability = @import("../tool_bridge/tool_bridge.zig").capability;

const Allocator = std.mem.Allocator;
const Context = tool_runtime.Context;
const DynamicFunctionTool = agent_stream_provider.DynamicFunctionTool;

/// The tool context one request runs in, which the surface that owns the
/// agent built for it from the agent's state at that moment, with its own
/// copy of every value the owner can change or free.
pub const BridgeContext = struct {
    ctx: Context,
    /// No person can answer the agent's prompts now, but one can in a later
    /// turn: an editor between prompt turns. A check that needs a person then
    /// waits for that turn (`Authorization.needs_turn`).
    prompt_later: bool = false,
    /// The definitions of the host's own tools this agent may call, which the
    /// registry holds only by name. A host tool without one is not callable.
    host_tools: []const DynamicFunctionTool = &.{},
};

/// One request's check and call over `built`, in `arena`. The opening's
/// cancel, set when the agent ends, stops the check's automatic review and
/// prompt. A surface's `AgentCapability.open` returns it.
pub fn openBridgeRequest(arena: Allocator, built: BridgeContext, opening: capability.Opening) Allocator.Error!capability.Capability {
    const state = try arena.create(State);
    state.* = .{ .runtime = built.ctx, .prompt_later = built.prompt_later, .host_tools = built.host_tools };
    state.runtime.root_user_intent_context = opening.root_user_intent_context;
    // A bridge call shows no row of the shell call's yet, and streams no
    // output into it.
    state.runtime.output_chunk_lifecycle_id = null;
    state.runtime.output_chunk_presentation_group_id = null;
    if (opening.cancel) |cancel| {
        state.runtime.cancel_flag = cancel;
        state.runtime.auto_classifier.provider_input.cancel_flag = cancel;
    }
    return .{
        .context = @ptrCast(state),
        .authorize_fn = authorize,
        .call_fn = call,
        .lookup_fn = lookup,
    };
}

const State = struct {
    runtime: Context,
    prompt_later: bool,
    host_tools: []const DynamicFunctionTool,
};

/// A tool a command may call: a built-in with its registry entry, or a host's
/// own with its definition.
pub const Callable = union(enum) {
    builtin: *const tool_dispatch.Tool,
    host: DynamicFunctionTool,

    pub fn name(self: Callable) []const u8 {
        return switch (self) {
            .builtin => |tool| tool.name,
            .host => |tool| tool.name,
        };
    }

    pub fn description(self: Callable) []const u8 {
        return switch (self) {
            .builtin => |tool| tool.model_schema.description,
            .host => |tool| tool.description,
        };
    }
};

/// Whether a command may call `tool` through the bridge, by its registry
/// entry alone: never a shell (the command already is one), the toolbox (the
/// lookups replace it), a tool that reads the model's own context or needs
/// the turn's interface, one that returns an image, or one the provider runs.
pub fn excluded(tool: *const tool_dispatch.Tool) bool {
    if (tool.provider_executed) return true;
    if (tool.runtime_provider != .none) return true;
    return switch (tool.executor_kind) {
        .exec_command, .write_stdin, .terminal, .run_command, .toolbox, .read_tool_result, .subagent, .ask_user_question, .vision => true,
        .glob_files, .grep_files, .read_file, .write_file, .edit_file, .web_fetch, .web_search, .install_skill, .host => false,
    };
}

/// The tool named `name` if this agent may call it from a command.
pub fn callable(ctx: Context, host_tools: []const DynamicFunctionTool, name: []const u8) ?Callable {
    const tool = ctx.tool_registry.lookup(name) orelse return null;
    if (excluded(tool)) return null;
    if (tool.executor_kind == .host) {
        for (host_tools) |definition| {
            if (std.mem.eql(u8, definition.name, name)) return .{ .host = definition };
        }
        return null;
    }
    if (!tool.model_visible) return null;
    return .{ .builtin = tool };
}

/// Every tool this agent may call from a command, in registry order.
fn callables(arena: Allocator, ctx: Context, host_tools: []const DynamicFunctionTool) Allocator.Error![]const Callable {
    var list: std.ArrayList(Callable) = .empty;
    for (ctx.tool_registry.tools) |*tool| {
        const found = callable(ctx, host_tools, tool.name) orelse continue;
        try list.append(arena, found);
    }
    return list.items;
}

fn unknownToolText(arena: Allocator, tool: []const u8) Allocator.Error![]const u8 {
    return arena.print("No tool named {f} can be called from a command. Find tool names with fxtool list.", .{text_utils.terminalSafe(tool)});
}

fn authorize(
    raw: *anyopaque,
    arena: Allocator,
    request_id: []const u8,
    tool: []const u8,
    arguments_json: []const u8,
) anyerror!capability.Authorization {
    const state: *State = @ptrCast(@alignCast(raw));
    const ctx = state.runtime;
    if (callable(ctx, state.host_tools, tool) == null) return .{ .deny = try unknownToolText(arena, tool) };
    const tool_call: types.ToolCall = .{ .id = request_id, .name = tool, .arguments_json = arguments_json };
    if (try tool_runtime.checkToolAvailability(ctx, arena, tool_call)) |why| {
        return .{ .deny = try arena.print("{f}", .{text_utils.terminalSafe(why)}) };
    }
    return switch (try tool_runtime.checkBridgeCall(ctx, arena, tool_call)) {
        .allow => |allowed| blk: {
            const kept = try arena.create(Allowed);
            kept.* = .{ .ctx = allowed.ctx, .authority = allowed.authority };
            break :blk .{ .allow = .{ .authority = @ptrCast(kept) } };
        },
        .deny => |why| .{ .deny = why },
        .needs_person => |why| if (state.prompt_later) .needs_turn else .{ .deny = why },
    };
}

/// What `authorize` allowed, handed back to `call` through the bridge.
const Allowed = struct {
    ctx: Context,
    authority: command_admission.ToolExecutionAuthority,
};

const call_cancelled: capability.CallOutcome = .{ .status = .failed, .bytes = "The call was cancelled before it started. Nothing ran." };
const lookup_cancelled: capability.CallOutcome = .{ .status = .failed, .bytes = "The lookup was cancelled." };

fn call(
    raw: *anyopaque,
    arena: Allocator,
    request_id: []const u8,
    tool: []const u8,
    arguments_json: []const u8,
    allowed: @FieldType(capability.Authorization, "allow"),
    cancel: *std.atomic.Value(bool),
) anyerror!capability.CallOutcome {
    _ = raw;
    if (cancel.load(.acquire)) return call_cancelled;
    // The bridge hands back only what `authorize` allowed (`core.zig`: no
    // call without an allow), so a missing record is a bug, never a way in.
    const kept: *const Allowed = @ptrCast(@alignCast(allowed.authority orelse return error.MissingToolExecutionAuthority));
    var ctx = kept.ctx;
    ctx.cancel_flag = cancel;
    const tool_call: types.ToolCall = .{ .id = request_id, .name = tool, .arguments_json = arguments_json };
    // A file mutation keeps the call's working memory apart from its result
    // (`file_mutation_execution.zig` refuses one owner for both), as the
    // agent loop does. The call's arena lives in the request's, which frees
    // both when the request ends.
    const call_arena = try arena.create(std.heap.ArenaAllocator);
    call_arena.* = .init(arena);
    const result = tool_runtime.executeToolCallAuthorized(ctx, .{
        .call_allocator = call_arena.allocator(),
        .result_allocator = arena,
        .call = tool_call,
        .authority = kept.authority,
        .root_user_intent_context = ctx.root_user_intent_context,
        .current_turn_messages = ctx.current_turn_messages,
        .session_grants = ctx.session_grants,
        .advertised_dynamic_tool_names = ctx.advertised_dynamic_tool_names,
        .agent_settings = ctx.agent_settings,
        .toolbox_behind = ctx.toolbox_behind,
    }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            debug_trace.logf("tool-bridge", "request={s} tool={s} failed err={s}", .{ request_id, tool, @errorName(err) });
            return .{ .status = .failed, .bytes = try arena.print("The call to {f} failed: {s}.", .{ text_utils.terminalSafe(tool), @errorName(err) }) };
        },
    };
    // A shell's result commit never comes from a tool a command may call,
    // but one that does is kept, as the agent loop keeps a direct call's.
    if (result.result_commit) |commit| try commit.commit();
    if (result.cancelled) return .{ .status = .failed, .bytes = "The call was cancelled." };
    if (result.model_output.len > capability.max_result_bytes) {
        return .{ .status = .too_large, .bytes = try arena.print("{f} returned {d} bytes, more than a command takes from one call.", .{ text_utils.terminalSafe(tool), result.model_output.len }) };
    }
    return .{
        .status = switch (result.status) {
            .success => .ok,
            .failure => .tool_error,
        },
        .bytes = result.model_output,
    };
}

/// Most tools a search returns.
const max_search_matches = 20;
/// How long a tool's line in a list may run, its name aside.
const line_description_bytes = 100;

fn lookup(
    raw: *anyopaque,
    arena: Allocator,
    question: capability.Lookup,
    cancel: *std.atomic.Value(bool),
) anyerror!capability.CallOutcome {
    const state: *State = @ptrCast(@alignCast(raw));
    if (cancel.load(.acquire)) return lookup_cancelled;
    var out: std.Io.Writer.Allocating = .init(arena);
    switch (question) {
        .help => |tool| {
            const found = callable(state.runtime, state.host_tools, tool) orelse
                return .{ .status = .failed, .bytes = try unknownToolText(arena, tool) };
            try writeHelp(arena, &out.writer, found);
        },
        .list => |words| {
            const all = try callables(arena, state.runtime, state.host_tools);
            for (all) |found| {
                if (!namesHold(found.name(), words)) continue;
                try writeLine(&out.writer, found);
            }
        },
        .search => |text| {
            const query = lexical_relevance.prepare(text) catch |err| {
                return .{ .status = .failed, .bytes = try arena.print("fxtool can't search for that: {s}.", .{@errorName(err)}) };
            };
            const Scored = struct {
                tool: Callable,
                score: lexical_relevance.Score,

                fn better(_: void, a: @This(), b: @This()) bool {
                    return lexical_relevance.order(a.score, b.score) == .gt;
                }
            };
            var scored: std.ArrayList(Scored) = .empty;
            for (try callables(arena, state.runtime, state.host_tools)) |found| {
                const score = lexical_relevance.score(&query, &.{found.name()}, &.{found.name()}, &.{found.description()}) orelse continue;
                try scored.append(arena, .{ .tool = found, .score = score });
            }
            sort_utils.sort(Scored, scored.items, {}, Scored.better);
            for (scored.items[0..@min(scored.items.len, max_search_matches)]) |item| try writeLine(&out.writer, item.tool);
        },
    }
    return .{ .status = .ok, .bytes = out.written() };
}

/// Whether `name` holds every word of `words`, ignoring case. Empty words
/// match every name.
fn namesHold(name: []const u8, words: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, words, " \t,");
    while (it.next()) |word| {
        if (std.ascii.findIgnoreCase(name, word) == null) return false;
    }
    return true;
}

/// One tool's line in a list: its name, two spaces, and the first sentence of
/// its description.
fn writeLine(writer: *std.Io.Writer, tool: Callable) std.Io.Writer.Error!void {
    try writer.print("{f}", .{text_utils.terminalSafe(tool.name())});
    const line = toolbox.shortLine(tool.description(), line_description_bytes).text;
    if (line.len > 0) try writer.print("  {f}", .{text_utils.terminalSafe(line)});
    try writer.writeByte('\n');
}

/// A tool's help: its name, its description, and the JSON Schema of its
/// arguments, which a call's JSON must meet.
fn writeHelp(arena: Allocator, writer: *std.Io.Writer, tool: Callable) !void {
    try writer.print("{f}\n\n", .{text_utils.terminalSafe(tool.name())});
    const description = std.mem.trim(u8, tool.description(), &std.ascii.whitespace);
    if (description.len > 0) try writer.print("{f}\n\n", .{text_utils.terminalSafe(description)});
    try writer.writeAll("Arguments (JSON Schema):\n");
    switch (tool) {
        .builtin => |spec| try model_tool_schema.writeObjectSchema(arena, writer, spec.model_schema.input_schema),
        .host => |definition| try text_utils.writeJsonCompact(definition.input_schema, writer),
    }
    try writer.writeAll("\nCall: fxtool ");
    try writer.print("{f}", .{text_utils.terminalSafe(tool.name())});
    try writer.writeAll(" '<arguments as JSON>'\n");
}

const testing = std.testing;
const io_mod = @import("../shared/io.zig");
const host_tool_runtime = @import("host_tool_runtime.zig");

fn testOpen(arena: Allocator, built: BridgeContext) !capability.Capability {
    return openBridgeRequest(arena, built, .{ .agent_id = 1 });
}

test "fxtool lists, searches, and explains the tools a command may call, and none it may not" {
    var rt: tool_runtime.TestRuntime = .{};
    defer rt.deinit(testing.allocator);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cancel: std.atomic.Value(bool) = .init(false);
    const bridge = try testOpen(arena, .{ .ctx = rt.context() });

    const listed = try bridge.lookup(arena, .{ .list = "" }, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, listed.status);
    for ([_][]const u8{ "glob_files", "grep_files", "read_file", "write_file", "edit_file", "web_fetch", "install_skill" }) |name| {
        try testing.expect(std.mem.find(u8, listed.bytes, name) != null);
    }
    for ([_][]const u8{ "toolbox", "subagent", "ask_user_question", "read_tool_result", "shell" }) |name| {
        var lines = std.mem.splitScalar(u8, listed.bytes, '\n');
        while (lines.next()) |line| try testing.expect(!std.mem.startsWith(u8, line, name));
    }

    const filtered = try bridge.lookup(arena, .{ .list = "FILE read" }, &cancel);
    try testing.expect(std.mem.startsWith(u8, filtered.bytes, "read_file  "));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, filtered.bytes, "\n"));

    const found = try bridge.lookup(arena, .{ .search = "edit a file" }, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, found.status);
    try testing.expect(std.mem.find(u8, found.bytes, "edit_file") != null);

    const help = try bridge.lookup(arena, .{ .help = "read_file" }, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, help.status);
    try testing.expect(std.mem.startsWith(u8, help.bytes, "read_file\n\n"));
    try testing.expect(std.mem.find(u8, help.bytes, "Arguments (JSON Schema):\n{\"type\":\"object\"") != null);
    try testing.expect(std.mem.find(u8, help.bytes, "\"path\"") != null);

    const refused = try bridge.lookup(arena, .{ .help = "toolbox" }, &cancel);
    try testing.expectEqual(capability.CallStatus.failed, refused.status);
    try testing.expectEqualStrings("No tool named toolbox can be called from a command. Find tool names with fxtool list.", refused.bytes);

    cancel.store(true, .release);
    const cancelled = try bridge.lookup(arena, .{ .list = "" }, &cancel);
    try testing.expectEqual(capability.CallStatus.failed, cancelled.status);
}

test "an fxtool call runs as the agent's own call, with the check's authority, and a tool it may not call never runs" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var file = try tmp.dir.createFile(testing.io, "note.txt", .{});
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, "hello from a file\n");
    }
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    var rt: tool_runtime.TestRuntime = .{ .workspace_root = root, .permission_mode = .yolo };
    defer rt.deinit(alloc);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cancel: std.atomic.Value(bool) = .init(false);
    const bridge = try testOpen(arena, .{ .ctx = rt.context() });

    const allowed = try bridge.authorize(arena, "fxtool-1", "read_file", "{\"path\":\"note.txt\"}");
    try testing.expect(allowed == .allow);
    try testing.expect(allowed.allow.authority != null);
    const read = try bridge.call(arena, "fxtool-1", "read_file", "{\"path\":\"note.txt\"}", allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, read.status);
    try testing.expect(std.mem.find(u8, read.bytes, "hello from a file") != null);

    // The check refuses what a direct call's check refuses, in its words.
    const missing = try bridge.authorize(arena, "fxtool-2", "read_file", "{\"path\":\"absent.txt\"}");
    try testing.expect(missing == .deny);
    try testing.expectEqualStrings("Path not found: absent.txt", missing.deny);

    // A tool's own failure comes back as the tool's error, not the bridge's.
    const edit_arguments = "{\"path\":\"note.txt\",\"old_string\":\"not in the file\",\"new_string\":\"x\"}";
    const edit_allowed = try bridge.authorize(arena, "fxtool-6", "edit_file", edit_arguments);
    try testing.expect(edit_allowed == .allow);
    const edit = try bridge.call(arena, "fxtool-6", "edit_file", edit_arguments, edit_allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.tool_error, edit.status);
    try testing.expect(std.mem.find(u8, edit.bytes, "owners") == null);

    // A file mutation runs as a direct one does, and the file changes.
    const write_arguments = "{\"path\":\"made.txt\",\"content\":\"made by fxtool\\n\"}";
    const write_allowed = try bridge.authorize(arena, "fxtool-7", "write_file", write_arguments);
    try testing.expect(write_allowed == .allow);
    const wrote = try bridge.call(arena, "fxtool-7", "write_file", write_arguments, write_allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, wrote.status);
    const change_arguments = "{\"path\":\"note.txt\",\"old_string\":\"hello\",\"new_string\":\"edited\"}";
    const change_allowed = try bridge.authorize(arena, "fxtool-8", "edit_file", change_arguments);
    try testing.expect(change_allowed == .allow);
    const changed = try bridge.call(arena, "fxtool-8", "edit_file", change_arguments, change_allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, changed.status);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("made by fxtool\n", try tmp.dir.readFile(testing.io, "made.txt", &buf));
    try testing.expectEqualStrings("edited from a file\n", try tmp.dir.readFile(testing.io, "note.txt", &buf));

    // Shells, the toolbox, and names fx does not have are refused before any check.
    for ([_][]const u8{ "shell", "toolbox", "subagent", "no_such_tool" }) |name| {
        const denied = try bridge.authorize(arena, "fxtool-3", name, "{}");
        try testing.expect(denied == .deny);
    }

    // No call runs without what the check allowed.
    try testing.expectError(error.MissingToolExecutionAuthority, bridge.call(arena, "fxtool-4", "read_file", "{\"path\":\"note.txt\"}", .{}, &cancel));

    // A call cancelled before it starts runs nothing.
    cancel.store(true, .release);
    const cancelled = try bridge.call(arena, "fxtool-5", "read_file", "{\"path\":\"note.txt\"}", allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.failed, cancelled.status);
}

test "a write that needs a person waits for a turn where one can answer later, and is denied where none can" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    var rt: tool_runtime.TestRuntime = .{ .workspace_root = root, .permission_mode = .ask, .interactive = false };
    defer rt.deinit(alloc);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = "{\"path\":\"out.txt\",\"content\":\"x\"}";

    const later = try testOpen(arena, .{ .ctx = rt.context(), .prompt_later = true });
    try testing.expect((try later.authorize(arena, "fxtool-1", "write_file", arguments)) == .needs_turn);

    const now = try testOpen(arena, .{ .ctx = rt.context() });
    const denied = try now.authorize(arena, "fxtool-2", "write_file", arguments);
    try testing.expect(denied == .deny);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "out.txt", .{}));
}

test "a host's own tool is callable from a command with its definition, and lists with its description" {
    const alloc = testing.allocator;
    const Host = struct {
        calls: usize = 0,

        fn call(
            raw: *anyopaque,
            result_alloc: Allocator,
            name: []const u8,
            _: []const u8,
            arguments_json: []const u8,
            _: usize,
            _: ?*std.atomic.Value(bool),
        ) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.calls += 1;
            return .{ .success = try fmt(result_alloc, "{s} {s}", .{ name, arguments_json }) };
        }

        fn fmt(a: Allocator, comptime format: []const u8, args: anytype) tool_dispatch.DispatchError![]u8 {
            return std.fmt.allocPrint(a, format, args) catch error.OutOfMemory;
        }
    };
    const parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        \\[{"name":"lookup_sku","description":"Look up a product by SKU. Returns its price.","inputSchema":{"type":"object","properties":{"sku":{"type":"string"}}}}]
    ,
        .{},
    );
    defer parsed.deinit();
    var host_tools = try host_tool_runtime.Runtime.init(alloc, parsed.value);
    defer host_tools.deinit();
    var host: Host = .{};
    var rt: tool_runtime.TestRuntime = .{
        .tool_registry = host_tools.toolSet().registry,
        .host_tool_provider = .{ .context = @ptrCast(&host), .call_fn = Host.call },
        .advertised_dynamic_tool_names = &.{"lookup_sku"},
        .permission_mode = .yolo,
        .interactive = false,
    };
    defer rt.deinit(alloc);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cancel: std.atomic.Value(bool) = .init(false);

    // Without its definition the host's tool is not offered.
    const bare = try testOpen(arena, .{ .ctx = rt.context() });
    try testing.expectEqualStrings("", (try bare.lookup(arena, .{ .list = "" }, &cancel)).bytes);
    try testing.expect((try bare.authorize(arena, "fxtool-0", "lookup_sku", "{}")) == .deny);

    const bridge = try testOpen(arena, .{ .ctx = rt.context(), .host_tools = host_tools.dynamic_tools });
    try testing.expectEqualStrings("lookup_sku  Look up a product by SKU.\n", (try bridge.lookup(arena, .{ .list = "" }, &cancel)).bytes);
    const help = try bridge.lookup(arena, .{ .help = "lookup_sku" }, &cancel);
    try testing.expect(std.mem.find(u8, help.bytes, "{\"type\":\"object\",\"properties\":{\"sku\":{\"type\":\"string\"}}}") != null);

    const allowed = try bridge.authorize(arena, "fxtool-1", "lookup_sku", "{\"sku\":\"A1\"}");
    try testing.expect(allowed == .allow);
    const answer = try bridge.call(arena, "fxtool-1", "lookup_sku", "{\"sku\":\"A1\"}", allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, answer.status);
    try testing.expectEqualStrings("lookup_sku {\"sku\":\"A1\"}", answer.bytes);
    try testing.expectEqual(@as(usize, 1), host.calls);
}
