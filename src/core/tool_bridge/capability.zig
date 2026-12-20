//! fork(byok): what an agent lends the `fxtool` bridge
//! (`src/core/tool_bridge/bridge.zig`) for its whole life: a permission
//! check and a tool call built from the agent's state at the moment of each
//! request. A command's `fxtool` call therefore meets the same rules,
//! prompt, and automatic review as a direct call the same agent makes then,
//! a subagent included, whether or not a shell call follows the command or a
//! turn runs. Ported from upstream's `fx mcp call` capability.
//!
//! The surface that owns the agent (the terminal app, an ACP session,
//! `fx ask`, a subagent's run) makes its `AgentCapability`, and the bridge
//! opens one `Capability` for each request.
const std = @import("std");
const fmt_rt = @import("../shared/fmt_rt.zig");
const builtin = @import("builtin");
const types = @import("../shared/types.zig");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

/// Where the bridge exists. Elsewhere commands get no `fxtool`, and the
/// model is not told about it.
pub const supported = switch (builtin.target.os.tag) {
    // fork(byok): Windows over a loopback port (`sock.zig`).
    .linux, .macos, .windows => true,
    else => false,
};

/// The largest result a bridge call returns. One limit for the call: a
/// result within it comes whole, and one over it comes as `too_large`, never
/// cut.
pub const max_result_bytes: usize = 16 * 1024 * 1024;

pub const Authorization = union(enum) {
    /// The check allowed the call. `authority` is the capability's own record
    /// of what the check allowed, handed back to its `call`; it lives in the
    /// request's arena. `person_approved`: the check asked about this very
    /// call and an answer allowed it, rather than a rule, a grant, or
    /// automatic review. The answer is a person's, or, as fx counts it, a
    /// `PermissionRequest` hook's or a subagent's parent check's.
    allow: struct { authority: ?*const anyopaque = null, person_approved: bool = false },
    /// Why not, for the client: a denial, a held review, or an unknown tool.
    deny: []const u8,
    /// The check needs a person, and none can answer until a turn of the
    /// agent starts: an editor that asks only in a prompt turn, or a
    /// subagent whose parent answers only in the subagent's turn.
    needs_turn,
};

/// How a call ended. `busy`: the tool had no room for the call for all of
/// `roomWaitMs`, so it never ran.
/// `too_large`: the tool ran, and its answer was larger than fx takes from
/// one call (`max_result_bytes`); fx kept none of it.
pub const CallStatus = enum { ok, tool_error, failed, busy, too_large };

/// fork(byok): whether `fxtool NAME` reads `NAME` as one of its own verbs
/// rather than a tool, so a tool of that name is called as `fxtool call NAME`.
pub fn namedLikeVerb(name: []const u8) bool {
    const verbs = [_][]const u8{ "call", "list", "search", "help", "info", "-h", "--help" };
    for (verbs) |verb| if (std.mem.eql(u8, name, verb)) return true;
    return false;
}

/// fork(byok): the words a command runs to call the tool `tool`, written with
/// `{f}`: `fxtool NAME`, or `fxtool call NAME` for a tool named like a verb.
/// CodeMode's guidance and hints write their examples with it.
pub const Invocation = struct {
    tool: []const u8,

    pub fn format(self: Invocation, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll(if (namedLikeVerb(self.tool)) "fxtool call " else "fxtool ");
        try writer.writeAll(self.tool);
    }
};

/// How long a request may wait for room in the bridge's queue for a call in
/// flight.
pub const room_wait_ms: u32 = 120_000;

/// `room_wait_ms`, or a shorter wait that `FX_TEST_TOOL_BRIDGE_ROOM_WAIT_MS`
/// names in milliseconds, for a test.
pub fn roomWaitMs() u32 {
    return parseRoomWaitMs(io_mod.getenv("FX_TEST_TOOL_BRIDGE_ROOM_WAIT_MS"));
}

fn parseRoomWaitMs(text: ?[]const u8) u32 {
    const value = text orelse return room_wait_ms;
    const ms = std.fmt.parseInt(u32, value, 10) catch return room_wait_ms;
    return if (ms > 0) ms else room_wait_ms;
}

/// Says how long `ms` is: in minutes or seconds when it is a whole number of
/// them, else in milliseconds.
pub fn formatWait(ms: u32, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    if (ms % 60_000 == 0) return fmt_rt.print(writer, "{d} minute{s}", .{ ms / 60_000, if (ms == 60_000) "" else "s" });
    if (ms % 1000 == 0) return fmt_rt.print(writer, "{d} s", .{ms / 1000});
    return fmt_rt.print(writer, "{d} ms", .{ms});
}

pub const CallOutcome = struct {
    status: CallStatus,
    /// The tool's data for `ok` and `tool_error`, or what failed.
    bytes: []const u8,
};

/// A question about the tools themselves: `fxtool list`, `search`,
/// and `help`. It reads tool metadata only, as the agent's own toolbox
/// search does, so it needs no permission check; it sees only
/// the tools the agent may use.
pub const Lookup = union(enum) {
    /// The tools whose names hold these words, or every tool for "".
    list: []const u8,
    /// The tools that best match a query.
    search: []const u8,
    /// One tool's arguments and description.
    help: []const u8,
};

/// Where a call's row shows: the group of the shell call that follows its
/// command, as a direct call's row shows in its own. A call made while no
/// shell call follows shows no row.
pub const RowTarget = struct {
    shell_call: types.ToolLifecycleId,
    group: ?types.ToolPresentationGroupId = null,
};

var next_agent_id: std.atomic.Value(u32) = .init(1);

/// A new agent's id, unique in this process and never reused, so a turn of
/// an agent that ended can never wake another's requests.
pub fn nextAgentId() u32 {
    return next_agent_id.fetchAdd(1, .monotonic);
}

/// What an agent lends the bridge for its life. `context` outlives every
/// command the agent runs, and so every registration that holds this; an
/// agent that ends before its commands, such as an ACP session that closes,
/// fails each later open with `error.AgentEnded`.
pub const AgentCapability = struct {
    context: *anyopaque,
    /// From `nextAgentId`.
    id: u32,
    /// Builds the permission check and call one request uses, from the
    /// agent's state now. Valid until `arena` is freed. Allocates in `arena`.
    open_fn: *const fn (context: *anyopaque, arena: Allocator, opening: Opening) anyerror!Capability,

    pub fn open(self: AgentCapability, arena: Allocator, opening: Opening) anyerror!Capability {
        return self.open_fn(self.context, arena, opening);
    }
};

/// What one request's open is given besides the agent.
pub const Opening = struct {
    /// The agent's id, so an agent that serves several in turn, such as an
    /// ACP server's sessions, can tell an ended one.
    agent_id: u32,
    /// Where the call's row shows; null while no shell call follows.
    row: ?RowTarget = null,
    /// The user's requests as the turn that started the command saw them,
    /// which automatic review trusts as a direct call in that turn would.
    root_user_intent_context: []const u8 = "",
    /// Set when the agent ends (`bridge.agentEnded`): the check
    /// stops its automatic review and its prompt, so the agent's end, which
    /// waits for the request, does not wait for them.
    cancel: ?*std.atomic.Value(bool) = null,
    /// fork(byok): false for a check that must ask no one, as the bridge's
    /// recheck of a call that waited for room: a check that would need a
    /// person answers `needs_turn` instead of prompting.
    ask_person: bool = true,
};

/// The permission check and call of one request, as `AgentCapability.open`
/// built them.
pub const Capability = struct {
    context: *anyopaque,
    /// Decides `tool` with `arguments_json` as call `request_id`. May prompt
    /// the user and block until they answer, or answer `needs_turn` when no
    /// one can now. Allocates in `arena`.
    authorize_fn: *const fn (
        context: *anyopaque,
        arena: Allocator,
        request_id: []const u8,
        tool: []const u8,
        arguments_json: []const u8,
    ) anyerror!Authorization,
    /// Runs an allowed call. Setting `cancel` cancels it, and the call still
    /// returns. Allocates in `arena`.
    call_fn: *const fn (
        context: *anyopaque,
        arena: Allocator,
        request_id: []const u8,
        tool: []const u8,
        arguments_json: []const u8,
        allowed: @FieldType(Authorization, "allow"),
        cancel: *std.atomic.Value(bool),
    ) anyerror!CallOutcome,
    /// Answers a lookup with text for the command: `ok`, or `failed` with
    /// why. Setting `cancel` ends it early. Allocates in `arena`.
    lookup_fn: *const fn (
        context: *anyopaque,
        arena: Allocator,
        lookup: Lookup,
        cancel: *std.atomic.Value(bool),
    ) anyerror!CallOutcome,
    pub fn authorize(self: Capability, arena: Allocator, request_id: []const u8, tool: []const u8, arguments_json: []const u8) anyerror!Authorization {
        return self.authorize_fn(self.context, arena, request_id, tool, arguments_json);
    }

    pub fn call(self: Capability, arena: Allocator, request_id: []const u8, tool: []const u8, arguments_json: []const u8, allowed: @FieldType(Authorization, "allow"), cancel: *std.atomic.Value(bool)) anyerror!CallOutcome {
        return self.call_fn(self.context, arena, request_id, tool, arguments_json, allowed, cancel);
    }

    pub fn lookup(self: Capability, arena: Allocator, question: Lookup, cancel: *std.atomic.Value(bool)) anyerror!CallOutcome {
        return self.lookup_fn(self.context, arena, question, cancel);
    }
};

test "the room wait is 2 minutes unless a test names a positive one" {
    try std.testing.expectEqual(room_wait_ms, parseRoomWaitMs(null));
    try std.testing.expectEqual(@as(u32, 250), parseRoomWaitMs("250"));
    try std.testing.expectEqual(room_wait_ms, parseRoomWaitMs("0"));
    try std.testing.expectEqual(room_wait_ms, parseRoomWaitMs("soon"));
    var buffer: [32]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try formatWait(room_wait_ms, &writer);
    try std.testing.expectEqualStrings("2 minutes", writer.buffered());
}

test "fork(byok): a tool named like an fxtool verb is called through call" {
    try std.testing.expect(namedLikeVerb("search"));
    try std.testing.expect(namedLikeVerb("call"));
    try std.testing.expect(!namedLikeVerb("search_files"));
}
