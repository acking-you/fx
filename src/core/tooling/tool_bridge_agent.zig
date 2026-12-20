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
const tool_projection = @import("tool_projection.zig");
const host_tool_runtime = @import("host_tool_runtime.zig");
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
const tool_contracts = @import("../agent/runtime/tool_contracts.zig");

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
    /// A subagent's live authority as its direct call would resolve it when
    /// the request opened, in the request's arena: only its own tools and
    /// integrations are callable, and its rules, approvals, and mode decide.
    /// Null for an agent with no such limits.
    live_authority: ?tool_contracts.LiveToolAuthority = null,
    /// The session mode's read-only tool policy, when it has one, copied into
    /// the request's arena: a direct call outside it is refused before any
    /// check, so a command's is too.
    mode_policy: ?ModePolicy = null,
};

/// A mode's read-only tool policy (`mode_registry.toolPolicyDeniedJson`).
pub const ModePolicy = struct {
    /// The tools the mode leaves callable.
    allowed: []const []const u8,
    /// The tools the mode decides on. Any other name (a host's tool) is not
    /// the mode's to refuse.
    governed: []const []const u8,
    /// Why a call outside them is refused.
    denial: []const u8,

    fn allows(self: ModePolicy, name: []const u8) bool {
        if (!holds(self.governed, name)) return true;
        return holds(self.allowed, name);
    }

    fn holds(names: []const []const u8, name: []const u8) bool {
        for (names) |held| if (std.mem.eql(u8, held, name)) return true;
        return false;
    }
};

/// One request's check and call over `built`, in `arena`. The opening's
/// cancel, set when the agent ends, stops the check's automatic review and
/// prompt. A surface's `AgentCapability.open` returns it.
pub fn openBridgeRequest(arena: Allocator, built: BridgeContext, opening: capability.Opening) Allocator.Error!capability.Capability {
    const state = try arena.create(State);
    state.* = .{ .runtime = built.ctx, .prompt_later = built.prompt_later, .ask_person = opening.ask_person, .host_tools = built.host_tools, .live_authority = built.live_authority, .mode_policy = built.mode_policy };
    // A check that may ask no one has no prompter: one that would need a
    // person answers `needs_turn` (`authorize`).
    if (!opening.ask_person) state.runtime.permission_prompter = null;
    if (built.live_authority) |live| applyLiveAuthority(&state.runtime, live);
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
    ask_person: bool,
    host_tools: []const DynamicFunctionTool,
    live_authority: ?tool_contracts.LiveToolAuthority,
    mode_policy: ?ModePolicy,
};

/// Decides a subagent's request under its live authority, as
/// `executeToolCallAuthorized` runs its direct call.
fn applyLiveAuthority(ctx: *Context, live: tool_contracts.LiveToolAuthority) void {
    ctx.permission_mode = live.permission_mode;
    ctx.permission_grants = live.grants;
    ctx.session_grants = live.grants;
    ctx.permission_rules = live.rules;
    ctx.advertised_dynamic_tool_names = live.integrations;
    if (live.permission_state) |permission_state| ctx.permission_state_override = permission_state;
}

/// Whether the live authority, if any, holds `name` among its tools or
/// integrations, as a subagent's direct call needs.
fn liveAllows(live: ?tool_contracts.LiveToolAuthority, name: []const u8) bool {
    const authority = live orelse return true;
    for (authority.tools) |tool| if (std.mem.eql(u8, tool, name)) return true;
    for (authority.integrations) |tool| if (std.mem.eql(u8, tool, name)) return true;
    return false;
}

/// `callable` for this request: also within a subagent's own tools.
fn callableHere(state: *const State, name: []const u8) ?Callable {
    if (!liveAllows(state.live_authority, name)) return null;
    if (state.mode_policy) |policy| if (!policy.allows(name)) return null;
    return callable(state.runtime.tool_registry, state.host_tools, name);
}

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
pub fn callable(registry: tool_dispatch.Registry, host_tools: []const DynamicFunctionTool, name: []const u8) ?Callable {
    const tool = registry.lookup(name) orelse return null;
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

/// fork(byok): the host tools fx may tell the model to call again from a
/// command (CodeMode's just-in-time hints, `agent/runtime/code_mode_hint.zig`),
/// in `host_tools` order. A second run is safe by the host's own declaration
/// (`host_idempotent`, R3.3). A direct call needs no approval, so a command's
/// call of the tool goes to no review, where a person would be asked instead
/// (`docs/fork-port/code-mode.md`, Permissions). A host tool's name is
/// `[A-Za-z0-9_-]{1,128}` (`host_tool_runtime.validName`), so it needs no
/// quoting in a command. CodeMode's guidance names the same tools, each with
/// its `loopKey`. The names and keys are borrowed from `host_tools`; the
/// slice is `arena`'s.
pub fn rerunnableHostTools(
    arena: Allocator,
    registry: tool_dispatch.Registry,
    host_tools: []const DynamicFunctionTool,
) Allocator.Error![]const tool_projection.CodeModeTool {
    var tools: std.ArrayList(tool_projection.CodeModeTool) = .empty;
    for (host_tools) |definition| {
        const found = callable(registry, host_tools, definition.name) orelse continue;
        if (found != .host) continue;
        const tool = registry.lookup(definition.name) orelse continue;
        if (!tool.host_idempotent or tool.requires_approval) continue;
        try tools.append(arena, .{ .name = definition.name, .key = loopKey(definition.input_schema) });
    }
    return tools.items;
}

/// fork(byok): the argument CodeMode's guidance fills in its loop over many
/// inputs: the first name in the schema's `required` whose property is
/// `"type": "string"`. Null when there is none, or when that name would need
/// quoting in a command (the rule for a host tool's name). Borrowed from
/// `schema`.
fn loopKey(schema: std.json.Value) ?[]const u8 {
    if (schema != .object) return null;
    const required = schema.object.get("required") orelse return null;
    const properties = schema.object.get("properties") orelse return null;
    if (required != .array or properties != .object) return null;
    for (required.array.items) |name| {
        if (name != .string) continue;
        const property = properties.object.get(name.string) orelse continue;
        if (property != .object) continue;
        const kind = property.object.get("type") orelse continue;
        if (kind != .string or !std.mem.eql(u8, kind.string, "string")) continue;
        return if (host_tool_runtime.validName(name.string)) name.string else null;
    }
    return null;
}

/// Every tool this agent may call from a command, in registry order.
fn callables(arena: Allocator, state: *const State) Allocator.Error![]const Callable {
    var list: std.ArrayList(Callable) = .empty;
    for (state.runtime.tool_registry.tools) |*tool| {
        const found = callableHere(state, tool.name) orelse continue;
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
    if (state.mode_policy) |policy| if (!policy.allows(tool) and callable(ctx.tool_registry, state.host_tools, tool) != null) {
        return .{ .deny = try arena.print("{f}", .{text_utils.terminalSafe(policy.denial)}) };
    };
    if (callableHere(state, tool) == null) return .{ .deny = try unknownToolText(arena, tool) };
    const tool_call: types.ToolCall = .{ .id = request_id, .name = tool, .arguments_json = arguments_json };
    if (try tool_runtime.checkToolAvailability(ctx, arena, tool_call)) |why| {
        return .{ .deny = try arena.print("{f}", .{text_utils.terminalSafe(why)}) };
    }
    return switch (try tool_runtime.checkBridgeCall(ctx, arena, tool_call, !state.ask_person)) {
        .allow => |allowed| blk: {
            const kept = try arena.create(Allowed);
            kept.* = .{ .ctx = allowed.ctx, .authority = allowed.authority, .live_authority = state.live_authority };
            break :blk .{ .allow = .{ .authority = @ptrCast(kept), .person_approved = allowed.person_approved } };
        },
        .deny => |why| .{ .deny = why },
        .needs_person => |why| if (state.prompt_later or !state.ask_person) .needs_turn else .{ .deny = why },
    };
}

/// What `authorize` allowed, handed back to `call` through the bridge.
const Allowed = struct {
    ctx: Context,
    authority: command_admission.ToolExecutionAuthority,
    live_authority: ?tool_contracts.LiveToolAuthority,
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
        .live_authority = kept.live_authority,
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
    // fork(byok): an image (`read_file` on a picture) has no text a command
    // can print, and its text says it is attached, which it would not be.
    if (returnedImage(result)) {
        return .{ .status = .tool_error, .bytes = try arena.print("{f} returned an image, which a command cannot take. Call {f} directly to see it.", .{ text_utils.terminalSafe(tool), text_utils.terminalSafe(tool) }) };
    }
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

fn returnedImage(result: anytype) bool {
    const memory = result.tool_result_memory orelse return false;
    return memory.tool_images.len > 0 or memory.tool_image_handle != null;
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
            const found = callableHere(state, tool) orelse
                return .{ .status = .failed, .bytes = try unknownToolText(arena, tool) };
            try writeHelp(arena, &out.writer, found);
        },
        .list => |words| {
            const all = try callables(arena, state);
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
            for (try callables(arena, state)) |found| {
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
    // fork(byok): a tool named like one of fxtool's verbs runs only through `call`.
    if (capability.namedLikeVerb(tool.name())) try writer.writeAll("  (run with fxtool call)");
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
    // A tool named like one of fxtool's verbs is reached only through `call`.
    try writer.writeAll(if (capability.namedLikeVerb(tool.name())) "\nCall: fxtool call " else "\nCall: fxtool ");
    try writer.print("{f}", .{text_utils.terminalSafe(tool.name())});
    try writer.writeAll(" '<arguments as JSON>'\n");
}

const testing = std.testing;
const io_mod = @import("../shared/io.zig");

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

test "fork(byok): a picture read through fxtool is a tool error, not text that says it is attached" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        const png_base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";
        var png: [std.base64.standard.Decoder.calcSizeUpperBound(png_base64.len) catch unreachable]u8 = undefined;
        const len = try std.base64.standard.Decoder.calcSizeForSlice(png_base64);
        try std.base64.standard.Decoder.decode(png[0..len], png_base64);
        var file = try tmp.dir.createFile(testing.io, "dot.png", .{});
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, png[0..len]);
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
    const arguments = "{\"path\":\"dot.png\"}";
    const allowed = try bridge.authorize(arena, "fxtool-1", "read_file", arguments);
    try testing.expect(allowed == .allow);
    const read = try bridge.call(arena, "fxtool-1", "read_file", arguments, allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.tool_error, read.status);
    try testing.expect(std.mem.find(u8, read.bytes, "returned an image") != null);
    try testing.expect(std.mem.find(u8, read.bytes, "attached") == null);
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

test "a check that may ask no one never prompts, and an answer a person gave is marked as theirs" {
    const alloc = testing.allocator;
    const permission_request = @import("../permissions/permission_request.zig");
    const Asker = struct {
        asked: usize = 0,

        fn request(
            raw: *anyopaque,
            resp_alloc: Allocator,
            _: permission_request.PermissionRequest,
            _: types.ToolCall,
            _: ?*const @import("../output/diff.zig").FileReview,
            _: ?[]const types.PermissionGrant,
        ) anyerror!permission_request.OwnedPermissionResponse {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.asked += 1;
            return permission_request.OwnedPermissionResponse.init(resp_alloc, .once, null);
        }
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    var rt: tool_runtime.TestRuntime = .{ .workspace_root = root, .permission_mode = .ask, .interactive = true };
    defer rt.deinit(alloc);
    var asker: Asker = .{};
    var ctx = rt.context();
    ctx.permission_prompter = .{ .context = &asker, .request_fn = Asker.request };
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = "{\"path\":\"out.txt\",\"content\":\"x\"}";

    const asking = try openBridgeRequest(arena, .{ .ctx = ctx }, .{ .agent_id = 1 });
    const allowed = try asking.authorize(arena, "fxtool-1", "write_file", arguments);
    try testing.expect(allowed == .allow);
    try testing.expect(allowed.allow.person_approved);
    try testing.expectEqual(@as(usize, 1), asker.asked);

    const quiet = try openBridgeRequest(arena, .{ .ctx = ctx }, .{ .agent_id = 1, .ask_person = false });
    try testing.expect((try quiet.authorize(arena, "fxtool-1", "write_file", arguments)) == .needs_turn);
    try testing.expectEqual(@as(usize, 1), asker.asked);

    // A call no rule asks about is allowed without a person.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.txt", .data = "x" });
    const read = try quiet.authorize(arena, "fxtool-2", "read_file", "{\"path\":\"out.txt\"}");
    try testing.expect(read == .allow);
    try testing.expect(!read.allow.person_approved);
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
            return a.print(format, args) catch error.OutOfMemory;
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

test "fork(byok): only host tools that are safe to run again and need no approval may carry a CodeMode hint" {
    const alloc = testing.allocator;
    const parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        \\[{"name":"list_orders","description":"List","inputSchema":{"type":"object","properties":{"limit":{"type":"integer"},"month":{"type":"string"}},"required":["limit","month"]},"idempotent":true,"writes":false,"readOnly":true},
        \\ {"name":"refund_order","description":"Refund","inputSchema":{"type":"object","properties":{"order_id":{"type":"string"}},"required":["order_id"]},"readOnly":false},
        \\ {"name":"plain","description":"Plain","inputSchema":{"type":"object"}},
        \\ {"name":"get_order","description":"Get","inputSchema":{"type":"object","properties":{"order_id":{"type":"string"}}},"idempotent":true},
        \\ {"name":"approved_lookup","description":"Ask first","inputSchema":{"type":"object"},"idempotent":true,"readOnly":false}]
    ,
        .{},
    );
    defer parsed.deinit();
    var host_tools = try host_tool_runtime.Runtime.init(alloc, parsed.value);
    defer host_tools.deinit();
    try host_tools.combineWithNative(@import("../../builtins/tools.zig").advertisement_set);
    const registry = host_tools.toolSet().registry;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A built-in such as read_file is never listed: only a host says a tool
    // of its own is safe to run again. Each tool carries the string argument
    // a loop fills, when it requires one.
    const tools = try rerunnableHostTools(arena, registry, host_tools.dynamic_tools);
    try testing.expectEqual(@as(usize, 2), tools.len);
    try testing.expectEqualStrings("list_orders", tools[0].name);
    try testing.expectEqualStrings("month", tools[0].key.?);
    try testing.expectEqualStrings("get_order", tools[1].name);
    try testing.expectEqual(@as(?[]const u8, null), tools[1].key);

    // A tool the registry holds without its definition is not callable from
    // a command, so no hint names it.
    const without_get_order = try rerunnableHostTools(arena, registry, host_tools.dynamic_tools[0..3]);
    try testing.expectEqual(@as(usize, 1), without_get_order.len);
    try testing.expectEqualStrings("list_orders", without_get_order[0].name);
    try testing.expectEqual(@as(usize, 0), (try rerunnableHostTools(arena, registry, &.{})).len);
}

test "fork(byok): a loop's key is the first required string argument whose name needs no quoting" {
    const cases = [_]struct { schema: []const u8, key: ?[]const u8 }{
        .{ .schema = "{\"properties\":{\"n\":{\"type\":\"integer\"},\"sku\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"}},\"required\":[\"n\",\"missing\",\"sku\",\"id\"]}", .key = "sku" },
        .{ .schema = "{\"properties\":{\"id\":{\"type\":\"string\"}}}", .key = null },
        .{ .schema = "{\"properties\":{\"id\":{\"type\":[\"string\",\"null\"]}},\"required\":[\"id\"]}", .key = null },
        .{ .schema = "{\"properties\":{\"order id\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"}},\"required\":[\"order id\",\"id\"]}", .key = null },
        .{ .schema = "{\"properties\":{\"$x\":{\"type\":\"string\"}},\"required\":[\"$x\"]}", .key = null },
        .{ .schema = "[]", .key = null },
    };
    for (cases) |case| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, case.schema, .{});
        defer parsed.deinit();
        const key = loopKey(parsed.value);
        if (case.key) |expected| try testing.expectEqualStrings(expected, key.?) else try testing.expectEqual(@as(?[]const u8, null), key);
    }
}

test "fork(byok): a mode's read-only policy limits what a command may list and call" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    var rt: tool_runtime.TestRuntime = .{ .workspace_root = root, .permission_mode = .yolo };
    defer rt.deinit(alloc);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cancel: std.atomic.Value(bool) = .init(false);
    const bridge = try testOpen(arena, .{
        .ctx = rt.context(),
        .mode_policy = .{
            .allowed = &.{ "read_file", "grep_files" },
            .governed = &.{ "read_file", "grep_files", "write_file", "edit_file", "glob_files", "web_fetch", "install_skill" },
            .denial = "This mode only reads.",
        },
    });

    const listed = try bridge.lookup(arena, .{ .list = "" }, &cancel);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, listed.bytes, "\n"));
    try testing.expect(std.mem.find(u8, listed.bytes, "write_file") == null);

    const denied = try bridge.authorize(arena, "fxtool-1", "write_file", "{\"path\":\"x.txt\",\"content\":\"x\"}");
    try testing.expect(denied == .deny);
    try testing.expectEqualStrings("This mode only reads.", denied.deny);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "x.txt", .{}));

    // A name fx does not have reads as unknown, not as the mode's refusal.
    const unknown = try bridge.authorize(arena, "fxtool-2", "no_such_tool", "{}");
    try testing.expect(unknown == .deny);
    try testing.expect(std.mem.startsWith(u8, unknown.deny, "No tool named no_such_tool"));

    const allowed = try bridge.authorize(arena, "fxtool-3", "grep_files", "{\"pattern\":\"x\"}");
    try testing.expect(allowed == .allow);

    // A tool the mode does not decide on, such as a host's, stays callable,
    // as a direct call does.
    const policy: ModePolicy = .{ .allowed = &.{"read_file"}, .governed = &.{ "read_file", "write_file" }, .denial = "" };
    try testing.expect(policy.allows("lookup_sku"));
    try testing.expect(policy.allows("read_file"));
    try testing.expect(!policy.allows("write_file"));
}

test "fork(byok): a subagent's live authority limits a command to the subagent's own tools" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var file = try tmp.dir.createFile(testing.io, "note.txt", .{});
        defer file.close(testing.io);
        try file.writeStreamingAll(testing.io, "from the child\n");
    }
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    var rt: tool_runtime.TestRuntime = .{ .workspace_root = root, .permission_mode = .yolo };
    defer rt.deinit(alloc);
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cancel: std.atomic.Value(bool) = .init(false);
    const bridge = try testOpen(arena, .{
        .ctx = rt.context(),
        .live_authority = .{
            .generation = 1,
            .root_id = "root",
            .tools = &.{"read_file"},
            .integrations = &.{},
            .rules = .{},
            .grants = &.{},
            .permission_mode = .yolo,
        },
    });

    const listed = try bridge.lookup(arena, .{ .list = "" }, &cancel);
    try testing.expect(std.mem.startsWith(u8, listed.bytes, "read_file  "));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, listed.bytes, "\n"));

    const refused = try bridge.authorize(arena, "fxtool-1", "write_file", "{\"path\":\"x.txt\",\"content\":\"x\"}");
    try testing.expect(refused == .deny);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "x.txt", .{}));

    const allowed = try bridge.authorize(arena, "fxtool-2", "read_file", "{\"path\":\"note.txt\"}");
    try testing.expect(allowed == .allow);
    const read = try bridge.call(arena, "fxtool-2", "read_file", "{\"path\":\"note.txt\"}", allowed.allow, &cancel);
    try testing.expectEqual(capability.CallStatus.ok, read.status);
    try testing.expect(std.mem.find(u8, read.bytes, "from the child") != null);
}
