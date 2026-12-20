//! fork(byok): the `fxtool` bridge, ported from upstream vercel-labs/fx's
//! `fx mcp call` bridge with MCP taken out. It is the shell around the pure
//! core in `core.zig`. A command that fx's shell tool runs can call the
//! session's tools through it, built-in or a library host's own, so a large
//! result can go to a file instead of into the model's context.
//!
//! Each command the shell tool runs registers as an owner with its own token
//! for as long as it runs. The agent that ran the command lends the bridge
//! its permission check and tool call for the command's whole life
//! (`capability.zig`), built from the agent's state at
//! each request, so a call meets the same rules, prompt, review, and access
//! as a direct one by that agent at that moment, whether or not a shell call
//! follows the command and whether or not a turn runs. A running call never
//! holds the shell call that follows its command. A check that needs a person
//! when none can answer waits for the agent's next turn. The bridge listens on
//! one Unix socket in a private directory while any command is registered, and
//! closes it after the last one ends.
//!
//! The core decides everything: admission, the order of the permission
//! check and the call, the queue for room in flight, one call and one reply
//! per request, and what to let go and log when a client or owner leaves. This file only runs its
//! effects and reports their results as events, under one mutex, so the
//! core has one writer. Upstream's `tests/tla/mcp_call/` checks the core
//! against its model; the fork keeps the core unchanged so that check holds.
const std = @import("std");
const fmt_rt = @import("../shared/fmt_rt.zig");
const builtin = @import("builtin");
const io_mod = @import("../shared/io.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const sock = @import("sock.zig");
const text_utils = @import("../shared/text_utils.zig");
const command_runner = @import("../execution/command_runner.zig");
const process_group = @import("../shared/process_group.zig");
const capability_mod = @import("capability.zig");
const bridge_core = @import("core.zig");
const wire = @import("wire.zig");
const sweep = @import("sweep.zig");
const helper = @import("helper.zig");

const Allocator = std.mem.Allocator;
const posix = std.posix;

/// Bridge state lives for the process, so it uses the process allocator.
pub const supported = capability_mod.supported;

const gpa = std.heap.c_allocator;
/// Connections served at once: one for each request the core can hold. A
/// client past it waits in the listener's queue, in the order it came, until
/// one ends (`acceptLoop`).
const max_connections = bridge_core.max_entries;
const poll_ms = 100;
/// The longest a wait on a wake pipe sleeps when no wake byte comes. A stop or
/// a request's end always writes one, so this bounds only a wake that is lost.
const wake_safety_poll_ms = 1000;
/// How long a client may take to send its request line.
const request_deadline_ms: i64 = 10_000;
/// How long writing a reply may go without progress. Past it the reply is
/// lost, so a client that stops reading frees its call's room.
const reply_stall_ms: u32 = 30_000;

/// A test's turn-wait limit in milliseconds, or 0 for none. Atomic, because
/// serving tasks read it while the test sets it.
var test_turn_wait_ms: if (builtin.is_test) std.atomic.Value(u32) else void = if (builtin.is_test) .init(0) else {};
/// While set, a request whose call the core started holds before it runs the
/// call, so a test can let the request go first, as a client that leaves just
/// as room frees can.
var test_park_started_calls: if (builtin.is_test) std.atomic.Value(bool) else void = if (builtin.is_test) .init(false) else {};
/// A test's queue wait and reply stall limits in milliseconds, or 0 for none.
var test_room_wait_ms: if (builtin.is_test) std.atomic.Value(u32) else void = if (builtin.is_test) .init(0) else {};
var test_reply_stall_ms: if (builtin.is_test) std.atomic.Value(u32) else void = if (builtin.is_test) .init(0) else {};

/// How long an allowed request may wait in the queue for room.
fn roomWaitMs() u32 {
    if (builtin.is_test) {
        const ms = test_room_wait_ms.load(.acquire);
        if (ms > 0) return ms;
    }
    return capability_mod.roomWaitMs();
}

fn replyStallMs() u32 {
    if (builtin.is_test) {
        const ms = test_reply_stall_ms.load(.acquire);
        if (ms > 0) return ms;
    }
    return reply_stall_ms;
}

/// How long a request whose check needs a person may wait for a turn of its
/// agent: `bridge_core.turn_wait_ms`, or a shorter positive one that
/// `FX_TEST_TOOL_BRIDGE_TURN_WAIT_MS` names, for a test.
fn turnWaitMs() u32 {
    if (builtin.is_test) {
        const ms = test_turn_wait_ms.load(.acquire);
        if (ms > 0) return ms;
    }
    return parseTurnWaitMs(io_mod.getenv("FX_TEST_TOOL_BRIDGE_TURN_WAIT_MS"));
}

fn parseTurnWaitMs(text: ?[]const u8) u32 {
    const value = text orelse return bridge_core.turn_wait_ms;
    const ms = std.fmt.parseInt(u32, value, 10) catch return bridge_core.turn_wait_ms;
    return if (ms > 0) ms else bridge_core.turn_wait_ms;
}

/// What a command's `hello` and `info` requests answer about it, from the
/// shell that started it. `register` copies the strings it borrows;
/// `fx_version` must outlive the process.
pub const Facts = struct {
    /// The chat's id (`FX_SESSION_ID`), or null for a run with no chat.
    chat: ?[]const u8 = null,
    /// The subagent's name (`FX_AGENT`), or null for the chat's main agent.
    agent: ?[]const u8 = null,
    /// The folder the agent works in.
    workspace_root: ?[]const u8 = null,
    /// The version of the fx that runs the session.
    fx_version: []const u8 = "",
    /// Whether the session lends the command its tools, so `call`, `list`,
    /// `search`, and `help` can find one. CodeMode's shell sets it.
    tools: bool = false,
};

/// One running command, registered as an owner. It ends when the command
/// has ended, no shell call follows it, and no request uses it
/// (`finishLocked`, `endUnusedLocked`). Only a follower's `unfollow` waits,
/// and only for the command's cancelled calls.
pub const Registration = struct {
    owner: bridge_core.OwnerId,
    /// The agent that ran the command. It outlives the command, so it serves
    /// every request of the registration.
    agent: capability_mod.AgentCapability,
    /// Whether a shell call follows the command and holds this registration:
    /// from `register` or `follow` until `unfollow`. Guarded by the bridge mutex.
    followed: bool = true,
    /// Where the rows of calls show while a shell call follows the command.
    /// Guarded by the bridge mutex.
    row: ?capability_mod.RowTarget,
    /// Whether the command still runs, until `commandEnded`. Guarded by the
    /// bridge mutex.
    command_running: bool = true,
    /// Requests whose work uses the agent's capability. The registration ends
    /// only after they end. Guarded by the bridge mutex.
    in_use: u32 = 0,
    /// fork(byok): calls of this command that were answered with a result,
    /// which decides how much summary the next one prints (`summaryFor`).
    /// Guarded by the bridge mutex.
    answered_calls: u32 = 0,
    /// The user's requests as the shell call that started the command saw
    /// them, owned, for each check's automatic review.
    root_user_intent_context: []u8,
    /// One permission check of this command at a time, so a person answers
    /// its prompts in the order its calls came. Another command's checks,
    /// or another agent's, never wait for these.
    prompt: std.Io.Mutex = .init,
    token_hex: [wire.token_hex_len]u8,
    variables: [3]command_runner.EnvironmentVariable = undefined,
    /// fork(byok): the folder that holds `fxtool` (`Bridge.helper_dir_path`).
    helper_dir: []const u8 = "",
    /// fork(byok): `helper_dir` is the shared private folder, which goes
    /// first on `PATH`; a bridge's own folder goes last (`unified_exec`).
    helper_first: bool = false,
    /// What `hello` and `info` answer, with owned copies of the strings.
    facts: Facts = .{},

    /// The variables a command needs to reach the bridge as this owner.
    /// Valid while the command runs or a shell call follows it.
    pub fn environment(self: *const Registration) []const command_runner.EnvironmentVariable {
        return &self.variables;
    }

    /// fork(byok): the folder to put on the command's `PATH`, so it runs
    /// `fxtool` by name (`helper.zig`). Valid as `environment` is.
    pub fn helperDir(self: *const Registration) []const u8 {
        return self.helper_dir;
    }

    /// fork(byok): whether `helperDir` goes first on `PATH`: the shared
    /// folder, which no other user can change and which outlives commands,
    /// does; a bridge's own, removed when it stops, goes last.
    pub fn helperFirst(self: *const Registration) bool {
        return self.helper_first;
    }
};

/// A request being served, so the effects a step gives it reach it, whichever
/// task's step that was (`applyLocked`).
const Live = struct {
    id: bridge_core.RequestId,
    /// The request's command, which this request keeps (`in_use`).
    registration: *Registration,
    /// The agent of the request's command, whose end cancels the request.
    agent_id: u32,
    /// Its call runs, outside the bridge mutex. Guarded by the bridge mutex.
    running: bool = false,
    /// Set when the core cancels the request's running call, and when its
    /// agent ends, which also stops its check (`agentEnded`).
    cancel: std.atomic.Value(bool) = .init(false),
    /// The core started this request's call and it has not run yet. Guarded
    /// by the bridge mutex.
    call: bool = false,
    /// The core asks for this request's permission check again: a turn of its
    /// agent started while it waited for one. Guarded by the bridge mutex.
    recheck: bool = false,
    /// The reply the core owes this request, and the core event that led to
    /// it. Guarded by the bridge mutex.
    reply: ?bridge_core.ReplyOutcome = null,
    reply_event: []const u8 = "",
};

const Phase = enum { idle, running, stopping };

const Bridge = struct {
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    phase: Phase = .idle,
    dir_path: ?[]u8 = null,
    socket_path: ?[]u8 = null,
    /// The live file beside the socket and its open handle, which holds the
    /// file's exclusive lock while the bridge runs (`wire.live_file`).
    live_path: ?[]u8 = null,
    live_file: ?std.Io.File = null,
    /// fork(byok): the folder that holds `fxtool`, and the helper itself:
    /// the shared folder (`sharedHelper`), or `<dir>/bin` when
    /// `helper_owned`, which the bridge removes when it stops.
    helper_dir_path: ?[]u8 = null,
    helper_path: ?[]u8 = null,
    helper_owned: bool = false,
    /// fork(byok): the shared helper this process found running, kept across
    /// stops, so later starts neither write nor probe it again.
    shared_helper: ?SharedHelper = null,
    /// fork(byok): once no folder for the shared helper served, the awake
    /// clock's millisecond before which starts write their own instead of
    /// trying it again (`helperFor`), as one may serve later (a full disk).
    shared_helper_retry_ms: i64 = 0,
    /// fork(byok): the awake clock's millisecond when this process last
    /// marked the shared helper's folder used, so a bridge that runs for
    /// weeks keeps marking it as commands register (`markSharedHelperUsed`).
    shared_helper_marked_ms: std.atomic.Value(i64) = .init(0),
    /// fork(byok): the hash of the base in which a start's own `fxtool` last
    /// ran its probe, or 0, so later starts there skip it (`helperFor`).
    own_helper_ran_in: u64 = 0,
    /// fork(byok): set once no folder fx tried could run `fxtool`, as when
    /// every temporary folder is mounted noexec. Every later `register` then
    /// fails at once, and `usable` says so, so no start spawns the probe again.
    unusable: std.atomic.Value(bool) = .init(false),
    /// fork(byok): after a start fails for another reason (no Winsock, no
    /// room for a socket, a probe that timed out), the awake clock's
    /// millisecond before which no start is tried, so commands meanwhile do
    /// not pay for a failing start.
    failed_until_ms: std.atomic.Value(i64) = .init(0),
    /// fork(byok): starts that failed in a row, which lengthen the wait
    /// before the next (`startRetryMs`).
    start_failures: u8 = 0,
    listener: ?sock.Listener = null,
    /// The accept loop, awaited when the bridge stops.
    accept_task: ?std.Io.Future(void) = null,
    /// The task that stops the bridge after its last registration went
    /// (`stopLocked`), awaited by the next start or by the end of the
    /// bridge's owner (`leaveStopForExit`).
    closer: ?std.Io.Future(void) = null,
    /// Whether the bridge's owner has collected its stop (`leaveStopForExit`)
    /// since the last registration. A registration that ends after that
    /// starts no stop, since nothing would collect its task (`stopLocked`).
    /// The next registration clears it, and its owner collects at its own end.
    owner_ended: bool = false,
    /// One task per open connection, cancelled and awaited when the bridge
    /// stops. Only the accept loop adds to it.
    connection_tasks: std.Io.Group = .init,
    stop: std.atomic.Value(bool) = .init(false),
    registrations: std.ArrayList(*Registration) = .empty,
    /// The chat of each session the core knows, owned, by session id minus
    /// one; "" stands for a run with no chat. A stop clears it, since no
    /// command is left then.
    chats: std.ArrayList([]u8) = .empty,
    live: std.ArrayList(*Live) = .empty,
    next_owner: u32 = 0,
    connections: u32 = 0,
    /// The pipe that ends the accept loop's wait (`sock.Wake`). It lives as
    /// long as the listener, and `closeListenerLocked` closes it.
    wake: ?sock.Wake = null,
    /// Passes of the accept loop's wait in this run. A test waits for one.
    accept_waits: u32 = 0,
    /// Passes of a request-line wait in this run. A test waits for one.
    request_polls: u32 = 0,
    /// Where each request's memory comes from. A test counts it.
    request_allocator: Allocator = zeroing_gpa,
    /// Requests that started to wait for a turn in this run. A test waits for one.
    turn_waits: u32 = 0,
    /// Passes of `agentEnded`'s wait for the agent's requests in this run. A
    /// test waits for one.
    agent_end_waits: u32 = 0,
    /// Shell calls whose `unfollow` waited for their command's cancelled
    /// calls in this run. A test waits for one.
    follower_waits: u32 = 0,
    /// Core steps in this run. A test counts them.
    steps: u64 = 0,
};

var bridge: Bridge = .{};
// Stored separately with all-zero initial value so the 10 KiB owner/slot table
// lives in .bss instead of .data; `startLocked` sets `capacity` and `entry_limit` on first start.
var bridge_state: bridge_core.State = .{ .capacity = 0, .entry_limit = 0 };

/// Registers a command a shell call is about to start, starting the bridge
/// if this is the first, with that call as its follower and its calls' rows
/// in `row`'s group. `root_user_intent_context` is that call's, copied.
/// `chat` is the id of the chat the call runs in, null for a run with no
/// chat; the core keeps the command in that chat's session.
/// `agent.context` must stay until the agent's end calls `agentEnded`, which
/// waits for the requests that use it. The caller must `unfollow` when it
/// returns, and `commandEnded` must follow the command's end
/// (`managed_execution` `EndNotice`).
pub fn register(agent: capability_mod.AgentCapability, row: ?capability_mod.RowTarget, root_user_intent_context: []const u8, facts: Facts) !*Registration {
    const io = io_mod.getIo();
    const registration = blk: {
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        break :blk try registerLocked(io, agent, row, root_user_intent_context, facts);
    };
    // fork(byok): outside the lock, as a slow cache folder would hold every
    // request meanwhile; the registration keeps its folder's path alive.
    if (registration.helper_first) markSharedHelperUsedDaily(io, registration.helper_dir);
    return registration;
}

fn registerLocked(io: std.Io, agent: capability_mod.AgentCapability, row: ?capability_mod.RowTarget, root_user_intent_context: []const u8, facts: Facts) !*Registration {
    while (bridge.phase == .stopping) bridge.changed.waitUncancelable(io, &bridge.mutex);
    if (bridge.phase == .idle) try startLocked(io);
    // The core holds the bridge's own registration and its owners.
    if (bridge.registrations.items.len + 1 >= bridge_core.max_owners) return error.ToolBridgeFull;
    try bridge.registrations.ensureUnusedCapacity(gpa, 1);
    const intent = try gpa.dupe(u8, root_user_intent_context);
    errdefer gpa.free(intent);
    const owned = try ownFacts(facts);
    errdefer freeFacts(owned);
    const session = try sessionLocked(facts.chat orelse "");
    const registration = try gpa.create(Registration);
    // fork(byok): the token is all that stands between a local user and
    // the bridge on Windows, so it comes from the system's entropy.
    var token: bridge_core.Token = undefined;
    io.randomSecure(&token) catch |err| {
        gpa.destroy(registration);
        return err;
    };
    registration.* = .{
        .owner = nextOwnerLocked(),
        .agent = agent,
        .row = row,
        .root_user_intent_context = intent,
        .token_hex = wire.tokenHex(token),
        .facts = owned,
    };
    registration.variables = .{
        .{ .name = wire.socket_env, .value = bridge.socket_path.? },
        .{ .name = wire.token_env, .value = &registration.token_hex },
        .{ .name = wire.bin_env, .value = bridge.helper_path.? },
    };
    registration.helper_dir = bridge.helper_dir_path.?;
    registration.helper_first = !bridge.helper_owned;
    bridge.registrations.appendAssumeCapacity(registration);
    bridge.owner_ended = false;
    _ = step(.{ .owner_added = .{ .owner = registration.owner, .token = token, .agent = @fromBackingInt(agent.id), .session = session } });
    return registration;
}

fn ownFacts(facts: Facts) !Facts {
    var owned = facts;
    owned.chat = null;
    owned.agent = null;
    owned.workspace_root = null;
    errdefer freeFacts(owned);
    if (facts.chat) |text| owned.chat = try gpa.dupe(u8, text);
    if (facts.agent) |text| owned.agent = try gpa.dupe(u8, text);
    if (facts.workspace_root) |text| owned.workspace_root = try gpa.dupe(u8, text);
    return owned;
}

fn freeFacts(facts: Facts) void {
    for ([_]?[]const u8{ facts.chat, facts.agent, facts.workspace_root }) |text| {
        if (text) |owned| gpa.free(owned);
    }
}

/// The session id of `chat`: the same one each time while the bridge runs,
/// so two chats in one process, as in ACP, have two
/// (upstream vercel-labs/fx `tests/tla/mcp_call/spec/McpCall.tla` `ContextNamesOwnSession`).
fn sessionLocked(chat: []const u8) !bridge_core.SessionId {
    for (bridge.chats.items, 1..) |known, id| {
        if (std.mem.eql(u8, known, chat)) return @fromBackingInt(@intCast(id));
    }
    try bridge.chats.ensureUnusedCapacity(gpa, 1);
    bridge.chats.appendAssumeCapacity(try gpa.dupe(u8, chat));
    return @fromBackingInt(@intCast(bridge.chats.items.len));
}

/// The id `follow` and `commandEnded` take for `registration`'s command.
pub fn commandId(registration: *const Registration) u64 {
    return @backingInt(registration.owner);
}

/// Shows the rows of the calls of the command `id` names in `row`'s group
/// while a later shell call of agent `agent_id`, an `interact` on its session,
/// follows it. Its calls run whether or not one does. Returns null when the
/// command has ended, is not registered, another call follows it, or it is
/// another agent's. The caller must `unfollow` the registration it returns.
pub fn follow(id: u64, agent_id: u32, row: ?capability_mod.RowTarget) ?*Registration {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    const registration = findLocked(id) orelse return null;
    if (registration.followed or !registration.command_running) return null;
    if (registration.agent.id != agent_id) {
        debug_trace.logf("tool-bridge", "a shell call of another agent does not follow this command owner={d} owner_agent={d} caller_agent={d}", .{ id, registration.agent.id, agent_id });
        return null;
    }
    registration.followed = true;
    registration.row = row;
    debug_trace.logf("tool-bridge", "a shell call follows command owner={d}; its calls' rows show in its group", .{id});
    return registration;
}

/// Ends a shell call's following of its command: a running call goes on, and
/// later calls show no row. When the command has ended, its end cancelled
/// its running calls, whose rows show in this shell call's group, so this
/// waits for them, which end soon, and then ends the registration, or leaves
/// that to its last request. It never waits for a check, which can wait for
/// a person's answer (test "a shell call that stops following an ended
/// command returns at once while the command's request is in its check").
pub fn unfollow(registration: *Registration) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    registration.row = null;
    if (registration.command_running) {
        registration.followed = false;
        bridge.mutex.unlock(io);
        return;
    }
    // Still followed while this waits, so no request's end frees it first.
    var waited = false;
    while (callRunsLocked(registration)) {
        // Once, so two waiting followers never wake each other in turn.
        if (!waited) {
            waited = true;
            bridge.follower_waits += 1;
            bridge.changed.broadcast(io);
        }
        bridge.changed.waitUncancelable(io, &bridge.mutex);
    }
    registration.followed = false;
    finishLocked(io, registration);
}

/// Whether a call of `registration`'s command runs. Called with
/// `bridge.mutex` held.
fn callRunsLocked(registration: *Registration) bool {
    for (bridge.live.items) |live| {
        if (live.registration == registration and live.running) return true;
    }
    return false;
}

/// Records that a turn of agent `agent_id` started, so a person can answer
/// its prompts: its requests that wait for a turn are checked again.
pub fn turnStarted(agent_id: u32) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    _ = step(.{ .turn_started = @fromBackingInt(agent_id) });
}

/// Records that the turn of agent `agent_id` ended.
pub fn turnEnded(agent_id: u32) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    _ = step(.{ .turn_ended = @fromBackingInt(agent_id) });
}

/// Records that the command `id` names has ended: revokes its token at once,
/// and ends the registration once no shell call follows it and no request
/// uses it, stopping the bridge after the last one. It never waits for a
/// request, which can wait for a person's answer, so a terminal's end, a stop,
/// or fx's exit can call it (upstream's test "a stop of a tty command returns
/// at once while its fx mcp call waits for a review"). A duplicate call or one for a gone registration does nothing.
pub fn commandEnded(id: u64) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    const registration = findLocked(id) orelse {
        bridge.mutex.unlock(io);
        return;
    };
    if (!registration.command_running) {
        bridge.mutex.unlock(io);
        return;
    }
    registration.command_running = false;
    _ = step(.{ .owner_removed = registration.owner });
    bridge.changed.broadcast(io);
    if (registration.followed) {
        // The follower's `unfollow` calls `finishLocked`.
        bridge.mutex.unlock(io);
        return;
    }
    finishLocked(io, registration);
}

/// Records that agent `agent_id` ended while commands it ran may still run,
/// as an ACP session that closes leaves its commands running: each of their
/// registrations ends as at its command's end, so their waiting requests are
/// let go, a running call is cancelled, and later requests are refused. A
/// request in its check is cancelled too, which stops its automatic review
/// and its prompt. It returns once no request uses the agent, so the agent's
/// state can go: also a request of a command that ended before, whose
/// registration its last request or a follower's `unfollow` still ends. A
/// command's end never waits (`commandEnded`), so each agent's end calls
/// this before its state goes.
pub fn agentEnded(agent_id: u32) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    while (true) {
        const registration = for (bridge.registrations.items) |item| {
            if (item.agent.id == agent_id and item.command_running) break item;
        } else break;
        debug_trace.logf("tool-bridge", "agent={d} ended before its command owner={d}; its requests are let go", .{ agent_id, @backingInt(registration.owner) });
        registration.command_running = false;
        stepNamed(.{ .owner_removed = registration.owner }, "agent_ended");
        // The follower's `unfollow` frees a followed one; the wait below
        // covers its requests.
        if (registration.followed) continue;
        finishLocked(io, registration);
        bridge.mutex.lockUncancelable(io);
    }
    // A check can wait minutes for a review or a person; a running call's
    // cancel came with the step above.
    for (bridge.live.items) |live| {
        if (live.agent_id != agent_id or live.cancel.load(.acquire)) continue;
        debug_trace.logf("tool-bridge", "request={d} cancelled: its agent={d} ended", .{ @backingInt(live.id), agent_id });
        live.cancel.store(true, .release);
    }
    bridge.changed.broadcast(io);
    // The last request of an ended registration frees it (`endUnusedLocked`)
    // while this wait lets go of the mutex, so each pass reads the list again
    // and holds no registration across the wait.
    while (agentInUseLocked(agent_id)) {
        bridge.agent_end_waits += 1;
        bridge.changed.waitUncancelable(io, &bridge.mutex);
    }
    bridge.mutex.unlock(io);
}

/// How long a clean end with no exit deadline of its own, such as `fx ask`'s,
/// gives the bridge's stop (`leaveStopForExit`).
pub const clean_end_stop_ms: i64 = 2_000;

/// The end of the bridge's owner, after its agents ended (`agentEnded`) and
/// its commands' ends came: the terminal app's exit and `App.deinit`, the end
/// of `fx ask` and of an ACP server, and each test that registered a command.
/// Any end of a registration can stop the bridge after its last one, in a
/// task of the bridge's own (`stopLocked`), so this is the one place that
/// collects that task (RULES.md R3.9). It waits until every registration
/// whose command ended and that no shell call follows is gone, as its last
/// request ends it, and until a stop has closed the listener and removed the
/// socket, or until `deadline_ms` on the awake clock, then awaits the task,
/// which has ended. Returns false when the deadline came first: the stop is
/// left, the next start awaits it, and its sweep removes the folder
/// (`sweep.zig`). A bridge that still runs a command is left as it is, and
/// that command's end starts no stop (`owner_ended`): the bridge stays open
/// with no command until the next registration uses it or the process ends.
/// Never called on the terminal's input loop.
pub fn leaveStopForExit(deadline_ms: i64) bool {
    return collectStop(deadline_ms, .owner_end);
}

/// Whose end `collectStop` serves: the bridge's owner's, after which no end
/// starts a stop (`owner_ended`), or a test's wait for its command's end
/// (`settle`), after which the test can end another command.
const CollectFor = enum { owner_end, test_wait };

/// `leaveStopForExit`'s wait and collect, for `collect_for`.
fn collectStop(deadline_ms: i64, collect_for: CollectFor) bool {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    const owner_end = collect_for == .owner_end;
    const settled = while (true) {
        if (settledLocked()) break true;
        const remaining = deadline_ms - io_mod.awakeMilliTimestamp();
        if (remaining <= 0) break false;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => {
                if (owner_end) bridge.owner_ended = true;
                bridge.mutex.unlock(io);
                io.recancel();
                return false;
            },
        };
    };
    // A registration that ends from here on, such as a command whose thread
    // a bounded join at exit missed and the exit's stop of every child ends
    // later, starts no stop: its task would outlive its owner.
    if (owner_end) bridge.owner_ended = true;
    if (!settled) {
        bridge.mutex.unlock(io);
        debug_trace.logf("tool-bridge", "the bridge's stop did not end by its owner's deadline; the next start awaits it and removes its folder", .{});
        return false;
    }
    var closer = bridge.closer;
    bridge.closer = null;
    bridge.mutex.unlock(io);
    // The bridge is not stopping, so a closer has ended: the await only
    // collects it.
    if (closer) |*task| task.await(io);
    return true;
}

/// Whether the bridge's owner has nothing left to wait for: no registration
/// whose command ended and that no shell call follows, which its last
/// request still ends, and no stop in progress. Called with `bridge.mutex`
/// held.
fn settledLocked() bool {
    for (bridge.registrations.items) |item| {
        if (!item.command_running and !item.followed) return false;
    }
    return bridge.phase != .stopping;
}

/// Tests only: whether a stop's task is left for `leaveStopForExit` to
/// collect.
pub fn closerLeftForTest() bool {
    if (comptime !builtin.is_test) @compileError("closerLeftForTest is for tests");
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    return bridge.closer != null;
}

/// Whether a request of a command of agent `agent_id` still uses the agent's
/// capability. Called with `bridge.mutex` held.
fn agentInUseLocked(agent_id: u32) bool {
    for (bridge.registrations.items) |item| {
        if (item.agent.id == agent_id and item.in_use > 0) return true;
    }
    return false;
}

fn findLocked(id: u64) ?*Registration {
    for (bridge.registrations.items) |registration| {
        if (commandId(registration) == id) return registration;
    }
    return null;
}

/// Ends a registration whose command has ended and that no shell call follows.
/// With no request using it, it goes at once, and the bridge stops after the
/// last one. Otherwise the last of those requests ends it (`endUnusedLocked`
/// in `serve`): a request can wait for a person's answer, and no caller, such
/// as a terminal's end or a stop, waits for one. Called with `bridge.mutex`
/// held, which it releases.
fn finishLocked(io: std.Io, registration: *Registration) void {
    if (registration.in_use > 0) {
        debug_trace.logf("tool-bridge", "command owner={d} ended while {d} of its requests run; the last one ends it", .{ @backingInt(registration.owner), registration.in_use });
        bridge.mutex.unlock(io);
        return;
    }
    if (removeLocked(registration)) stopLocked(io);
    bridge.mutex.unlock(io);
}

/// Ends `registration` when its last request ends after its command ended
/// and no shell call follows it, and stops the bridge after the last one.
/// Called with `bridge.mutex` held.
fn endUnusedLocked(io: std.Io, registration: *Registration) void {
    if (removeLocked(registration)) stopLocked(io);
}

/// Stops the bridge after its last registration went, in a task of the
/// bridge's own (`closeBridge`) that the next start or its owner's end
/// (`leaveStopForExit`) awaits, since the stop waits for the accept loop and
/// every connection. No caller can wait for
/// them: a request's task is one of those connections, and an agent that
/// closes on the terminal's input loop ends its commands' registrations
/// there (`agentEnded`, RULES.md R2.1). When that task cannot start, or the
/// bridge's owner has collected its stop already (`owner_ended`), so nothing
/// would collect a new one, the bridge stays open with no command, and the
/// next registration uses it; a folder the process's end leaves is removed
/// by the next start's sweep (`sweep.zig`). Called with `bridge.mutex` held.
fn stopLocked(io: std.Io) void {
    if (bridge.owner_ended) {
        debug_trace.logf("tool-bridge", "the bridge stays open with no command: its owner has ended, so no task may stop it", .{});
        return;
    }
    const closer = std.Io.concurrent(io, closeBridge, .{}) catch |err| {
        debug_trace.logf("tool-bridge", "the bridge stays open with no command: its stop could not start err={s}", .{@errorName(err)});
        return;
    };
    std.debug.assert(bridge.closer == null);
    bridge.closer = closer;
    beginStopLocked(io);
}

/// Takes `registration` out of the bridge and frees it. Returns whether it
/// was the last one. Called with `bridge.mutex` held.
fn removeLocked(registration: *Registration) bool {
    for (bridge.registrations.items, 0..) |item, index| {
        if (item == registration) {
            _ = bridge.registrations.swapRemove(index);
            break;
        }
    }
    gpa.free(registration.root_user_intent_context);
    freeFacts(registration.facts);
    registration.* = undefined;
    gpa.destroy(registration);
    return bridge.registrations.items.len == 0;
}

/// Marks the bridge stopping after its last registration went. `register`
/// waits until `closeBridge` makes it idle. Called with `bridge.mutex` held.
fn beginStopLocked(io: std.Io) void {
    _ = step(.stopped);
    bridge.phase = .stopping;
    bridge.stop.store(true, .release);
    if (bridge.wake) |wake| writeWakeByte(wake);
    bridge.changed.broadcast(io);
}

/// The bridge's own task that stops a stopping bridge (`stopLocked`): its
/// accept loop, its connections, and its listener. The next start awaits it
/// (`startLocked`).
fn closeBridge() void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    var accept_task = bridge.accept_task;
    bridge.accept_task = null;
    bridge.mutex.unlock(io);
    // The wake byte ends the accept loop's wait at once; after it ends nothing adds
    // a connection. No owner is left, so the connections still open are
    // unadmitted ones, or a request's that is ending; cancelling ends their
    // wait for a request line.
    if (accept_task) |*task| task.await(io);
    bridge.connection_tasks.cancel(io);
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    closeListenerLocked(io);
    bridge.stop.store(false, .release);
    bridge.phase = .idle;
    bridge.changed.broadcast(io);
}

fn nextOwnerLocked() bridge_core.OwnerId {
    while (true) {
        const candidate = bridge.next_owner;
        bridge.next_owner +%= 1;
        if (candidate == 0) continue;
        const owner: bridge_core.OwnerId = @fromBackingInt(candidate);
        for (bridge.registrations.items) |registration| {
            if (registration.owner == owner) break;
        } else return owner;
    }
}

/// fork(byok): the path separator of the bridge's own paths.
const sep = std.Io.Dir.path.sep_str;

/// fork(byok): `mode` for a folder or file the bridge makes. Windows has no
/// mode bits, and its default rights in the user's own temporary folder
/// already keep other users out.
fn privatePermissions(comptime mode: u32) std.Io.File.Permissions {
    return if (comptime sock.is_windows) .default_file else .fromMode(mode);
}

fn startLocked(io: std.Io) !void {
    // The bridge is idle, so a closer has made it so and holds nothing more:
    // the await only collects it.
    if (bridge.closer) |*closer| {
        closer.await(io);
        bridge.closer = null;
    }
    if (!usable() or backingOff()) return error.ToolBridgeUnusable;
    startInBases(io) catch |err| {
        switch (err) {
            error.Canceled, error.ToolBridgeUnusable => {},
            else => {
                const wait_ms = startRetryMs(bridge.start_failures);
                bridge.start_failures +|= 1;
                bridge.failed_until_ms.store(io_mod.awakeMilliTimestamp() + wait_ms, .release);
                debug_trace.logf("tool-bridge", "the bridge did not start err={s}; no start is tried for {d} ms", .{ @errorName(err), wait_ms });
            },
        }
        return err;
    };
    bridge.start_failures = 0;
}

/// fork(byok): how long a start that failed for a passing reason keeps the
/// bridge off (`Bridge.failed_until_ms`): a minute, doubling with each
/// failure in a row up to half an hour, so a start that keeps failing, as a
/// probe that keeps timing out, costs its wait seldom.
const start_retry_ms: i64 = 60_000;
const start_retry_max_ms: i64 = 30 * 60_000;

fn startRetryMs(failures: u8) i64 {
    const shift: u6 = @intCast(@min(failures, 5));
    return @min(start_retry_max_ms, start_retry_ms << shift);
}

test "a start that keeps failing waits a minute, then twice as long each time, up to half an hour" {
    try std.testing.expectEqual(@as(i64, 60_000), startRetryMs(0));
    try std.testing.expectEqual(@as(i64, 120_000), startRetryMs(1));
    try std.testing.expectEqual(@as(i64, 960_000), startRetryMs(4));
    try std.testing.expectEqual(@as(i64, 30 * 60_000), startRetryMs(5));
    try std.testing.expectEqual(@as(i64, 30 * 60_000), startRetryMs(255));
}

fn startInBases(io: std.Io) !void {
    // fork(byok): a folder whose file system runs no programs leaves
    // `fxtool` unable to start, so the next folder is tried.
    var bases: [3][]const u8 = undefined;
    const count = baseCandidates(&bases);
    var ran_nowhere = false;
    var passing = false;
    for (bases[0..count]) |base| {
        // The helper's folder in it goes on a command's PATH, which this
        // would split.
        if (std.mem.findScalar(u8, base, std.Io.Dir.path.delimiter) != null) {
            debug_trace.logf("tool-bridge", "base not used: its path holds the PATH separator base={s}", .{base});
            continue;
        }
        if (startIn(io, base)) |_| return else |err| switch (err) {
            error.HelperNotRunnable => {
                ran_nowhere = true;
                debug_trace.logf("tool-bridge", "fxtool does not run under base={s}", .{base});
            },
            error.BaseUnusable => debug_trace.logf("tool-bridge", "no private folder of this user's under base={s}", .{base}),
            else => if (baseLocal(err)) {
                passing = true;
                debug_trace.logf("tool-bridge", "base not used now base={s} err={s}", .{ base, @errorName(err) });
            } else return err,
        }
    }
    // fork(byok): bases that only held no folder of this user's (missing, or
    // read-only for now) say nothing of whether fxtool runs, so the start is
    // tried again later.
    // A base that failed for a passing reason (a full disk) may serve later,
    // so code mode stays on and the start is tried again.
    if (!ran_nowhere or passing) return error.BaseUnusable;
    bridge.unusable.store(true, .release);
    debug_trace.logf("tool-bridge", "no folder runs fxtool; code mode is off for this process", .{});
    return error.ToolBridgeUnusable;
}

/// fork(byok): whether a start's error comes from its base's file system (a
/// full or read-only disk, a path too long for the socket), so the next base
/// may still serve.
fn baseLocal(err: anyerror) bool {
    const names = [_][]const u8{ "NoSpaceLeft", "DiskQuota", "ReadOnlyFileSystem", "AccessDenied", "PermissionDenied", "NameTooLong", "FileNotFound", "NotDir" };
    for (names) |name| if (std.mem.eql(u8, @errorName(err), name)) return true;
    return false;
}

/// fork(byok): whether the bridge can serve commands in this process: false
/// once no folder could run `fxtool` (`Bridge.unusable`). True before the
/// first start, and while a failed start waits to be tried again
/// (`backingOff`), so the setting and the model's guidance stay as they are
/// through a passing failure; a command then simply gets no `fxtool`.
pub fn usable() bool {
    return !bridge.unusable.load(.acquire);
}

/// fork(byok): whether a start that failed for a passing reason still keeps
/// starts off until its wait ends (`Bridge.failed_until_ms`,
/// `startRetryMs`); `usable` stays true.
pub fn startsPaused() bool {
    return backingOff();
}

fn backingOff() bool {
    const until = bridge.failed_until_ms.load(.acquire);
    return until != 0 and io_mod.awakeMilliTimestamp() < until;
}

/// fork(byok): the folders a start may make its folder in, in order:
/// `TMPDIR` (or /tmp), then `XDG_RUNTIME_DIR`, then /tmp. A path too long for
/// a socket, or one already listed, is left out. Returns how many it wrote.
/// On Windows: `TEMP`, then `TMP`, each when it is absolute.
fn baseCandidates(out: *[3][]const u8) usize {
    if (comptime sock.is_windows) return baseCandidatesWindows(windowsEnv("TEMP"), windowsEnv("TMP"), out);
    return baseCandidatesFrom(io_mod.getenv("TMPDIR"), io_mod.getenv("XDG_RUNTIME_DIR"), out);
}

/// fork(byok): a variable of fx's environment. A test binary installs none,
/// so a test reads the runner's own.
fn windowsEnv(name: []const u8) ?[]const u8 {
    if (io_mod.getenv(name)) |value| return value;
    if (comptime !builtin.is_test) return null;
    const Cache = struct {
        var map: ?std.process.Environ.Map = null;
    };
    if (Cache.map == null) Cache.map = std.process.Environ.createMap(std.testing.environ, std.heap.page_allocator) catch return null;
    return Cache.map.?.get(name);
}

/// fork(byok): Windows' temporary folders, which need no socket path limit.
/// None at all leaves the bridge unusable, as a folder that runs no program does.
fn baseCandidatesWindows(temp: ?[]const u8, tmp: ?[]const u8, out: *[3][]const u8) usize {
    var count: usize = 0;
    for ([_]?[]const u8{ temp, tmp }) |value| {
        const candidate = std.mem.trimEnd(u8, value orelse continue, "\\/");
        if (candidate.len == 0 or !std.Io.Dir.path.isAbsoluteWindows(candidate)) continue;
        for (out[0..count]) |listed| {
            if (std.ascii.eqlIgnoreCase(listed, candidate)) break;
        } else {
            out[count] = candidate;
            count += 1;
        }
    }
    return count;
}

/// fork(byok): the most a socket path adds to its base:
/// `/fx-<uid>-<8 hex>` (`userFolder`), `/fx-tool-<16 hex>`, `/s`.
const socket_suffix_max = "/fx-4294967295-01234567".len + 1 + sweep.folder_prefix.len + 16 + 1 + sweep.socket_name.len;

fn baseCandidatesFrom(tmpdir: ?[]const u8, runtime_dir: ?[]const u8, out: *[3][]const u8) usize {
    var count: usize = 0;
    const tmp = std.mem.trimEnd(u8, tmpdir orelse "/tmp", "/");
    const runtime = std.mem.trimEnd(u8, runtime_dir orelse "", "/");
    for ([_][]const u8{ tmp, runtime, "/tmp" }) |candidate| {
        // A Unix socket path is at most 103 bytes and its NUL on macOS.
        if (candidate.len == 0 or candidate[0] != '/' or candidate.len + socket_suffix_max > 103) continue;
        for (out[0..count]) |listed| {
            if (std.mem.eql(u8, listed, candidate)) break;
        } else {
            out[count] = candidate;
            count += 1;
        }
    }
    if (count == 0) {
        out[0] = "/tmp";
        count = 1;
    }
    return count;
}

/// Starts the bridge with its folder in `base`. Fails with
/// `HelperNotRunnable`, having removed what it made, when `fxtool` written
/// there does not run.
fn startIn(io: std.Io, shared_base: []const u8) !void {
    // fork(byok): drawn before anything is made, so a draw that fails (no
    // entropy) leaves nothing to undo under a running accept loop.
    var main_token: bridge_core.Token = undefined;
    try io.randomSecure(&main_token);
    var suffix: [8]u8 = undefined;
    io.random(&suffix);
    const hex = std.fmt.bytesToHex(suffix, .lower);
    var user_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const base = try userFolder(io, &user_buffer, shared_base);
    // Before its own folder, so a killed fx's folders do not pile up
    // (upstream `tests/tla/tool_bridge/SocketSweep.tla`). fork(byok): an
    // older fx's folders sit straight in the shared base.
    _ = sweep.sweep(io, base);
    if (base.ptr != shared_base.ptr) _ = sweep.sweep(io, shared_base);
    const dir_path = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ sweep.folder_prefix ++ "{s}", .{ base, &hex });
    errdefer gpa.free(dir_path);
    const socket_path = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ sweep.socket_name, .{dir_path});
    errdefer gpa.free(socket_path);
    try sock.createPrivateDir(gpa, io, dir_path);
    errdefer std.Io.Dir.cwd().deleteDir(io, dir_path) catch {};
    var live_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const live_path = try gpa.dupe(u8, wire.livePath(&live_buffer, socket_path) orelse return error.NameTooLong);
    errdefer gpa.free(live_path);
    // Locked before the socket exists, so a client never meets a socket without it (`wire.live_file`).
    const live_file = try std.Io.Dir.cwd().createFile(io, live_path, .{ .exclusive = true, .lock = .exclusive, .lock_nonblocking = true, .permissions = privatePermissions(0o600) });
    errdefer live_file.close(io);
    // Ignored: the start already fails with its own error.
    errdefer std.Io.Dir.cwd().deleteFile(io, live_path) catch {};
    // Ignored: listen may fail before the file exists, and the start already fails with its own error.
    errdefer std.Io.Dir.cwd().deleteFile(io, socket_path) catch {};
    var listener = try sock.Listener.listen(io, socket_path);
    errdefer listener.deinit(io);
    // fork(byok): `fxtool`, written after the socket exists, so a fx killed
    // at any point leaves a folder the sweep removes (a socket with a free
    // lock), and before any command gets the socket's path, which only
    // `register` hands out once this start returns.
    const helper_paths = try helperFor(io, dir_path);
    errdefer helper_paths.release(io);
    // Errdefers run in reverse: the helper goes, the listener closes, then the socket file goes, then the directory, which needs to be empty.
    // Passed to no child, so the commands fx starts do not inherit the wake pipe.
    const wake = try sock.Wake.open();
    errdefer wake.close();
    bridge.listener = listener;
    bridge.wake = wake;
    bridge.accept_waits = 0;
    bridge.request_polls = 0;
    bridge.turn_waits = 0;
    bridge.agent_end_waits = 0;
    bridge.follower_waits = 0;
    bridge.steps = 0;
    bridge.stop.store(false, .release);
    bridge.accept_task = std.Io.concurrent(io, acceptLoop, .{}) catch |err| {
        bridge.listener = null;
        bridge.wake = null;
        return err;
    };
    bridge.dir_path = dir_path;
    bridge.socket_path = socket_path;
    bridge.live_path = live_path;
    bridge.live_file = live_file;
    bridge.helper_dir_path = helper_paths.dir;
    bridge.helper_path = helper_paths.path;
    bridge.helper_owned = helper_paths.owned;
    // The bridge's own registration: no command ever receives this token, and
    // it acts for agent 0, which `nextAgentId` never gives out.
    if (bridge_state.capacity == 0) {
        bridge_state.capacity = bridge_core.default_capacity;
        bridge_state.entry_limit = bridge_core.max_entries;
    }
    _ = step(.{ .started = .{ .token = main_token, .agent = @fromBackingInt(0) } });
    bridge.phase = .running;
    debug_trace.logf("tool-bridge", "bridge listening socket={s}", .{socket_path});
}

/// fork(byok): on POSIX, this user's own folder in `shared_base`, where the
/// bridge makes its folder: `fx-<uid>`, made private if missing and never
/// removed. A bridge's folder goes when it stops; in a folder others may
/// write, as `/tmp`, another user could then make one at the same name, and a
/// program a command left running would run that user's `fxtool` or send
/// them its token. In a folder only this user can write, no one else can.
/// When another user holds `fx-<uid>` (or it is not private), a folder
/// `fx-<uid>-<8 hex>` of this user's is used, found or made, so no one can
/// keep code mode off by making that name first. Fails with `BaseUnusable`
/// when neither serves. Windows: `shared_base` itself, the user's own
/// temporary folder.
fn userFolder(io: std.Io, buffer: []u8, shared_base: []const u8) ![]const u8 {
    if (comptime sock.is_windows) {
        // `baseCandidatesWindows` lists no empty folder; the check keeps the
        // error set the same on every target.
        if (shared_base.len == 0) return error.BaseUnusable;
        return shared_base;
    }
    const uid = sweep.myUid();
    const plain = fmt_rt.bufPrint(buffer, "{s}/fx-{d}", .{ shared_base, uid }) catch return error.BaseUnusable;
    if (privateFolderAt(io, plain)) return plain;
    var prefix_buffer: [24]u8 = undefined;
    const prefix = fmt_rt.bufPrint(&prefix_buffer, "fx-{d}-", .{uid}) catch return error.BaseUnusable;
    if (foundSuffixedFolder(io, buffer, shared_base, prefix)) |found| return found;
    var suffix: [4]u8 = undefined;
    io.random(&suffix);
    const made = fmt_rt.bufPrint(buffer, "{s}/{s}{s}", .{ shared_base, prefix, &std.fmt.bytesToHex(suffix, .lower) }) catch return error.BaseUnusable;
    sock.createPrivateDir(gpa, io, made) catch |err| {
        debug_trace.logf("tool-bridge", "user folder not made path={s} err={s}", .{ made, @errorName(err) });
        return error.BaseUnusable;
    };
    if (privateFolderAt(io, made)) return made;
    // A file system that keeps no modes or owners: the folder just made is
    // no more private than the plain one, so it goes, and starts do not
    // leave one each.
    std.Io.Dir.cwd().deleteDir(io, made) catch {};
    return error.BaseUnusable;
}

/// Whether `path` is, or is made as, a folder of this user's alone, opened
/// through no link.
fn privateFolderAt(io: std.Io, path: []const u8) bool {
    sock.createPrivateDir(gpa, io, path) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => {
            debug_trace.logf("tool-bridge", "user folder not made path={s} err={s}", .{ path, @errorName(err) });
            return false;
        },
    };
    var folder = std.Io.Dir.cwd().openDir(io, path, .{ .follow_symlinks = false }) catch return false;
    defer folder.close(io);
    return sweep.ownPrivate(folder.handle);
}

/// A `<prefix><8 hex>` folder of this user's alone in `base`, its path
/// written in `buffer`.
fn foundSuffixedFolder(io: std.Io, buffer: []u8, base: []const u8, prefix: []const u8) ?[]const u8 {
    var base_dir = std.Io.Dir.cwd().openDir(io, base, .{ .iterate = true }) catch return null;
    defer base_dir.close(io);
    var entries = base_dir.iterate();
    while (entries.next(io) catch null) |entry| {
        if (entry.name.len != prefix.len + 8 or !std.mem.startsWith(u8, entry.name, prefix)) continue;
        var folder = base_dir.openDir(io, entry.name, .{ .follow_symlinks = false }) catch continue;
        defer folder.close(io);
        if (!sweep.ownPrivate(folder.handle)) continue;
        return fmt_rt.bufPrint(buffer, "{s}/{s}", .{ base, entry.name }) catch null;
    }
    return null;
}

/// fork(byok): whether `fxtool` at `helper_path` starts and answers
/// `--help`. False when its folder's file system runs no programs (noexec).
/// A spawn that meets the file still open for writing in a child another
/// thread forked (ETXTBSY) is tried again, so that window ends here too.
/// True for a build without the helper, which has nothing to run. Fails,
/// saying nothing of the folder, when fx is ending or has no room for a child.
fn helperRuns(io: std.Io, helper_path: []const u8) error{ Canceled, TooManyChildren, HelperProbeFailed }!bool {
    if (!helper.available()) return true;
    var tries: u8 = 0;
    while (true) : (tries += 1) {
        // A scan or a slow file system can hold a new program; the probe runs
        // with the bridge's lock held, so it waits no longer than this.
        const result = process_group.runChild(gpa, io, .{
            .argv = &.{ helper_path, "--help" },
            .timeout = .{ .duration = .{ .raw = .fromMilliseconds(probe_timeout_ms), .clock = .awake } },
        }) catch |err| switch (err) {
            error.FileBusy => {
                // Says nothing of whether the folder runs programs.
                if (tries >= 20) return probeFailed("still busy for writing");
                io_mod.sleep(5 * std.time.ns_per_ms);
                continue;
            },
            // fx is ending, or has no room for a child now: says nothing of the folder.
            error.Canceled, error.TooManyChildren => |e| return e,
            else => {
                debug_trace.logf("tool-bridge", "fxtool probe not started err={s}", .{@errorName(err)});
                // Only a refusal to run the file says the folder runs no
                // programs; a timeout or a lack of memory or descriptors
                // passes, so the start fails and is tried again later.
                return if (probeRefused(err)) false else error.HelperProbeFailed;
            },
        };
        defer gpa.free(result.stdout);
        defer gpa.free(result.stderr);
        // fork(byok): a probe that started but failed or was killed (a
        // signal from the out-of-memory killer or a filter) says nothing of
        // the folder either, so the start is tried again later.
        return switch (result.term) {
            .exited => |code| if (code == 0) true else probeFailed("exit"),
            else => probeFailed("signal"),
        };
    }
}

const probe_timeout_ms = 10_000;

fn probeFailed(how: []const u8) error{HelperProbeFailed} {
    debug_trace.logf("tool-bridge", "fxtool probe ended with {s}", .{how});
    return error.HelperProbeFailed;
}

fn probeRefused(err: anyerror) bool {
    return err == error.AccessDenied or err == error.PermissionDenied or err == error.InvalidExe or
        err == error.FileNotFound or err == error.NotDir or err == error.IsDir or err == error.BadPathName or
        err == error.InvalidName;
}

/// fork(byok): where a start found `fxtool`. Owned strings; `owned` says the
/// folder is the bridge's own `<dir>/bin`, which goes when the bridge stops.
const HelperPaths = struct {
    dir: []u8,
    path: []u8,
    owned: bool,

    fn release(self: HelperPaths, io: std.Io) void {
        if (self.owned) removeHelper(io, self.dir, self.path);
        gpa.free(self.path);
        gpa.free(self.dir);
    }
};

/// fork(byok): the shared helper folder this process found running.
const SharedHelper = struct {
    dir: []u8,
    path: []u8,
};

/// fork(byok): the shared helper folder's name starts so; its hex part is the
/// helper's own hash, so each fx build has its own.
const shared_helper_prefix = "fx-tool-bin-";

/// fork(byok): `fxtool` for a start whose bridge folder is `dir_path`. On
/// Linux and macOS it is one folder per user and fx build,
/// `fx-tool-bin-<hash>` in the user's cache folder (`$XDG_CACHE_HOME/fx`,
/// `~/.cache/fx`, `~/Library/Caches/fx`) or else `$XDG_RUNTIME_DIR`: folders
/// only this user can write, so no one can remove it and make it again with
/// other programs in it while a program a command left running still looks
/// there. In an embedded runtime `~` is the host user's home, not the
/// runtime's own (`cacheRoot`): the bridge is one per process and user, so
/// every runtime in the process and the fx CLI share the folder, and it does
/// not go away with the state folder of the runtime that started the bridge.
/// It is written and probed once per process. Where neither runs it,
/// and on Windows, whose folders this code cannot check, the bridge writes
/// its own `<dir>/bin`, removed when it stops, and probes it only the first
/// time in each base (`Bridge.own_helper_ran_in`). Commands put the shared folder
/// first on `PATH`, so an older `fxtool` elsewhere does not shadow it, and the
/// bridge's own folder last (`Registration.helper_first`, `unified_exec`).
fn helperFor(io: std.Io, dir_path: []const u8) !HelperPaths {
    if (comptime !sock.is_windows) {
        if (helper.available() and io_mod.awakeMilliTimestamp() >= bridge.shared_helper_retry_ms) {
            if (try sharedHelper(io)) |paths| return paths;
        }
    }
    const dir = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ helper_folder, .{dir_path});
    errdefer gpa.free(dir);
    const path = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ helper_name, .{dir});
    errdefer gpa.free(path);
    try writeHelper(io, dir, path);
    errdefer removeHelper(io, dir, path);
    // The same build's helper in the same base ran before in this process:
    // the base's file system runs programs, so the start spends no probe
    // (on Windows, and in the fallback, each start writes its own).
    const base_key = std.hash.Wyhash.hash(0, std.Io.Dir.path.dirname(dir_path) orelse dir_path);
    if (bridge.own_helper_ran_in != base_key) {
        if (!try helperRuns(io, path)) return error.HelperNotRunnable;
        bridge.own_helper_ran_in = base_key;
    }
    return .{ .dir = dir, .path = path, .owned = true };
}

/// The shared helper, or null once no folder for it serves (remembered, so
/// later starts go straight to their own folder).
fn sharedHelper(io: std.Io) !?HelperPaths {
    if (bridge.shared_helper) |known| {
        if (sharedHelperIntact(io, known.dir, true)) {
            // Each start marks it, so a long-running fx keeps its build's
            // folder from `pruneSharedHelpers`.
            markSharedHelperUsed(io, known.dir);
            const dir = try gpa.dupe(u8, known.dir);
            errdefer gpa.free(dir);
            return .{ .dir = dir, .path = try gpa.dupe(u8, known.path), .owned = false };
        }
    }
    var roots: [2]?[]u8 = .{ null, null };
    defer for (roots) |root| if (root) |value| gpa.free(value);
    roots[0] = try cacheRoot(io);
    if (io_mod.getenv("XDG_RUNTIME_DIR")) |runtime| {
        if (std.Io.Dir.path.isAbsolute(runtime)) roots[1] = try gpa.dupe(u8, runtime);
    }
    for (roots) |maybe_root| {
        const named = maybe_root orelse continue;
        // The folder as no link names it, every folder above which no other
        // user can replace (`sweep.trustedAncestry`).
        const root = std.Io.Dir.realPathFileAbsoluteAlloc(io, named, gpa) catch |err| {
            debug_trace.logf("tool-bridge", "shared fxtool folder not used under root={s} err={s}", .{ named, @errorName(err) });
            continue;
        };
        defer gpa.free(root);
        // Its folder goes on a command's PATH, which this would split.
        if (std.mem.findScalar(u8, root, std.Io.Dir.path.delimiter) != null) {
            debug_trace.logf("tool-bridge", "shared fxtool folder not used under root={s}: its path holds the PATH separator", .{root});
            continue;
        }
        if (!sweep.trustedAncestry(root)) {
            debug_trace.logf("tool-bridge", "shared fxtool folder not used under root={s}: another user can replace a folder above it", .{root});
            continue;
        }
        if (sharedHelperIn(io, root)) |paths| return paths else |err| switch (err) {
            error.Canceled, error.TooManyChildren, error.OutOfMemory => |e| return e,
            // A probe that timed out or failed spent its wait already; a
            // second root's probe would only add another, with the bridge's
            // lock held, so the start goes on to its own folder.
            error.HelperProbeFailed => {
                debug_trace.logf("tool-bridge", "shared fxtool probe failed under root={s}; using the bridge's own folder", .{root});
                break;
            },
            else => debug_trace.logf("tool-bridge", "shared fxtool folder not used under root={s} err={s}", .{ root, @errorName(err) }),
        }
    }
    bridge.shared_helper_retry_ms = io_mod.awakeMilliTimestamp() + shared_helper_retry_after_ms;
    return null;
}

/// fork(byok): how long starts use their own folder after no shared one
/// served (`Bridge.shared_helper_retry_ms`).
const shared_helper_retry_after_ms: i64 = 10 * 60_000;

/// `fx` in the user's cache folder, made private if missing; null where
/// there is no home to find it in. fork(byok): the home is the one a command
/// has (`io.childGetenv`), because the bridge and its helper belong to the
/// process and its user, not to the embedded runtime that started them.
fn cacheRoot(io: std.Io) !?[]u8 {
    const cache = if (io_mod.getenv("XDG_CACHE_HOME")) |value| (if (std.Io.Dir.path.isAbsolute(value)) try gpa.dupe(u8, value) else null) else null;
    const base = cache orelse blk: {
        const home = io_mod.childGetenv("HOME") orelse return null;
        if (!std.Io.Dir.path.isAbsolute(home)) return null;
        const below = if (comptime builtin.target.os.tag.isDarwin()) "Library/Caches" else ".cache";
        break :blk try fmt_rt.allocPrint(gpa, "{s}/{s}", .{ home, below });
    };
    defer gpa.free(base);
    // A run as another user that keeps this environment, as `sudo -E`,
    // makes nothing in this user's home.
    if (!sweep.nearestOwnedByMe(base)) {
        debug_trace.logf("tool-bridge", "cache folder for fxtool not used: not this user's", .{});
        return null;
    }
    std.Io.Dir.cwd().createDirPath(io, base) catch |err| {
        debug_trace.logf("tool-bridge", "no cache folder for fxtool err={s}", .{@errorName(err)});
        return null;
    };
    const root = try fmt_rt.allocPrint(gpa, "{s}/fx", .{base});
    errdefer gpa.free(root);
    sock.createPrivateDir(gpa, io, root) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => {
            gpa.free(root);
            return null;
        },
    };
    return root;
}

/// The shared helper under `root`, a folder that must be this user's alone.
fn sharedHelperIn(io: std.Io, root: []const u8) !HelperPaths {
    {
        var folder = std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false }) catch return error.SharedHelperNotPrivate;
        defer folder.close(io);
        if (!sweep.ownPrivate(folder.handle)) return error.SharedHelperNotPrivate;
    }
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(helper.bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest[0..8].*, .lower);
    const dir = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ shared_helper_prefix ++ "{s}", .{ root, &hex });
    errdefer gpa.free(dir);
    const path = try fmt_rt.allocPrint(gpa, "{s}" ++ sep ++ helper_name, .{dir});
    errdefer gpa.free(path);
    sock.createPrivateDir(gpa, io, dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
    if (!sharedHelperIntact(io, dir, true)) try replaceSharedHelper(io, dir);
    if (!sharedHelperIntact(io, dir, true)) return error.SharedHelperNotPrivate;
    if (!try helperRuns(io, path)) return error.HelperNotRunnable;
    try rememberSharedHelper(dir, path);
    markSharedHelperUsed(io, dir);
    pruneSharedHelpers(io, root, std.Io.Dir.path.basename(dir), shared_helper_unused_ms);
    return .{ .dir = dir, .path = path, .owned = false };
}

/// fork(byok): a shared helper folder no fx has started from for this long
/// is another build's that no fx runs any more, and goes.
const shared_helper_unused_ms: i64 = 30 * 24 * 60 * 60 * 1000;
const used_marker = ".used";

/// Moves the folder's modification time to now, which each start does, so
/// `pruneSharedHelpers` leaves a build in use.
/// `markSharedHelperUsed` at most once a day, for `register`.
/// Real time, as `pruneSharedHelpers` counts, so a machine that sleeps a lot
/// still marks it daily by that count.
fn markSharedHelperUsedDaily(io: std.Io, dir: []const u8) void {
    const now = std.Io.Timestamp.now(io, .real).toMilliseconds();
    const last = bridge.shared_helper_marked_ms.load(.acquire);
    if (last != 0 and now - last >= 0 and now - last < std.time.ms_per_day) return;
    markSharedHelperUsed(io, dir);
}

fn markSharedHelperUsed(io: std.Io, dir: []const u8) void {
    bridge.shared_helper_marked_ms.store(std.Io.Timestamp.now(io, .real).toMilliseconds(), .release);
    var folder = std.Io.Dir.cwd().openDir(io, dir, .{ .follow_symlinks = false }) catch return;
    defer folder.close(io);
    folder.deleteFile(io, used_marker) catch {};
    const marker = folder.createFile(io, used_marker, .{ .exclusive = true, .permissions = privatePermissions(0o600) }) catch return;
    marker.close(io);
    folder.deleteFile(io, used_marker) catch {};
}

/// Removes other builds' `fx-tool-bin-*` folders under `root` that no fx has
/// started from in `unused_ms`. A command an fx of that build
/// left running loses its `fxtool`; that fx's next start writes it again.
fn pruneSharedHelpers(io: std.Io, root: []const u8, keep: []const u8, unused_ms: i64) void {
    var folder = std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false, .iterate = true }) catch return;
    defer folder.close(io);
    const now_ms = std.Io.Timestamp.now(io, .real).toMilliseconds();
    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |name| gpa.free(name);
        names.deinit(gpa);
    }
    var entries = folder.iterate();
    while (entries.next(io) catch null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, shared_helper_prefix)) continue;
        if (std.mem.eql(u8, entry.name, keep)) continue;
        // The entry's own kind, as some file systems report none in a listing.
        const stat = folder.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
        if (stat.kind != .directory) continue;
        if (now_ms - stat.mtime.toMilliseconds() < unused_ms) continue;
        const name = gpa.dupe(u8, entry.name) catch return;
        names.append(gpa, name) catch {
            gpa.free(name);
            return;
        };
    }
    for (names.items) |name| {
        var old = folder.openDir(io, name, .{ .follow_symlinks = false }) catch continue;
        const own = sweep.ownPrivate(old.handle);
        if (own) deleteSharedHelperFiles(io, old);
        old.close(io);
        if (!own) continue;
        folder.deleteDir(io, name) catch |err| {
            debug_trace.logf("tool-bridge", "old fxtool folder left name={s} err={s}", .{ name, @errorName(err) });
            continue;
        };
        debug_trace.logf("tool-bridge", "old fxtool folder removed name={s}", .{name});
    }
}

/// Deletes what fx writes in a shared helper folder: `fxtool`, `.used`, and
/// any `fxtool.<hex>.new` an interrupted write left. Anything else stays, so
/// the folder's removal then fails and is logged.
fn deleteSharedHelperFiles(io: std.Io, folder: std.Io.Dir) void {
    folder.deleteFile(io, helper_name) catch {};
    folder.deleteFile(io, used_marker) catch {};
    var iterable = folder.openDir(io, ".", .{ .iterate = true }) catch return;
    defer iterable.close(io);
    var names: [8][64]u8 = undefined;
    var lens: [8]usize = undefined;
    var count: usize = 0;
    var entries = iterable.iterate();
    while (entries.next(io) catch null) |entry| {
        if (count == names.len) break;
        if (!isHelperLeftover(entry.name) or entry.name.len > names[0].len) continue;
        @memcpy(names[count][0..entry.name.len], entry.name);
        lens[count] = entry.name.len;
        count += 1;
    }
    for (names[0..count], lens[0..count]) |*name, len| iterable.deleteFile(io, name[0..len]) catch {};
}

/// A `fxtool.<hex>.new` that `replaceSharedHelper` left when it was cut short.
fn isHelperLeftover(name: []const u8) bool {
    return std.mem.startsWith(u8, name, helper_name ++ ".") and std.mem.endsWith(u8, name, ".new");
}

fn rememberSharedHelper(dir: []const u8, path: []const u8) !void {
    const owned_dir = try gpa.dupe(u8, dir);
    errdefer gpa.free(owned_dir);
    const owned_path = try gpa.dupe(u8, path);
    if (bridge.shared_helper) |old| {
        gpa.free(old.dir);
        gpa.free(old.path);
    }
    bridge.shared_helper = .{ .dir = owned_dir, .path = owned_path };
}

/// Whether `dir` and its `fxtool` are this user's alone, opened through no
/// link, the folder holds nothing else a command would find on `PATH`, and
/// the helper is this build's: its size, and with `compare` its bytes too.
fn sharedHelperIntact(io: std.Io, dir_path: []const u8, compare: bool) bool {
    var folder = std.Io.Dir.cwd().openDir(io, dir_path, .{ .follow_symlinks = false, .iterate = true }) catch return false;
    defer folder.close(io);
    if (!sweep.ownPrivate(folder.handle)) return false;
    if (!sharedHelperOnly(io, folder)) return false;
    const file = folder.openFile(io, helper_name, .{ .allow_directory = false, .follow_symlinks = false }) catch return false;
    defer file.close(io);
    if (!sweep.ownPrivate(file.handle)) return false;
    const stat = file.stat(io) catch return false;
    if (stat.kind != .file or stat.size != helper.bytes.len) return false;
    if (!compare) return true;
    var buffer: [16 * 1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var offset: usize = 0;
    while (offset < helper.bytes.len) {
        const chunk = reader.interface.take(@min(buffer.len, helper.bytes.len - offset)) catch return false;
        if (!std.mem.eql(u8, chunk, helper.bytes[offset..][0..chunk.len])) return false;
        offset += chunk.len;
    }
    return true;
}

/// Whether the shared folder holds only what fx writes there: `fxtool`, the
/// `.used` marker and a `fxtool.<hex>.new` a write left. The folder is first
/// on commands' `PATH` and outlives them, so a program a command left there
/// would shadow the user's own.
fn sharedHelperOnly(io: std.Io, folder: std.Io.Dir) bool {
    var entries = folder.iterate();
    while (entries.next(io) catch return false) |entry| {
        if (std.mem.eql(u8, entry.name, helper_name) or std.mem.eql(u8, entry.name, used_marker)) continue;
        if (isHelperLeftover(entry.name)) continue;
        debug_trace.logf("tool-bridge", "shared fxtool folder holds another entry name={s}", .{entry.name});
        return false;
    }
    return true;
}

/// Writes this build's `fxtool` under a new name in `dir` and moves it over
/// `fxtool`, so a command that runs the old one meanwhile sees a whole file.
fn replaceSharedHelper(io: std.Io, dir_path: []const u8) !void {
    var folder = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .follow_symlinks = false });
    defer folder.close(io);
    var suffix: [8]u8 = undefined;
    io.random(&suffix);
    var name_buffer: [64]u8 = undefined;
    const temp_name = try fmt_rt.bufPrint(&name_buffer, helper_name ++ ".{s}.new", .{&std.fmt.bytesToHex(suffix, .lower)});
    {
        const file = try folder.createFile(io, temp_name, .{ .exclusive = true, .permissions = .fromMode(0o700) });
        defer file.close(io);
        errdefer folder.deleteFile(io, temp_name) catch {};
        try file.writeStreamingAll(io, helper.bytes);
    }
    errdefer folder.deleteFile(io, temp_name) catch {};
    try folder.rename(temp_name, folder, helper_name, io);
}

/// fork(byok): the bridge folder's subfolder that holds `fxtool`.
pub const helper_folder = sweep.helper_folder;
pub const helper_name = sweep.helper_name;

/// fork(byok): writes `fxtool` (`helper.bytes`) as `helper_path` in a new
/// private folder `helper_dir_path`, runnable by this user only. A build
/// without the helper (`helper.available`) writes the folder alone, so a
/// command that runs `fxtool` hears that the shell has none.
fn writeHelper(io: std.Io, helper_dir_path: []const u8, helper_path: []const u8) !void {
    try std.Io.Dir.cwd().createDir(io, helper_dir_path, privatePermissions(0o700));
    errdefer std.Io.Dir.cwd().deleteDir(io, helper_dir_path) catch {};
    if (!helper.available()) return;
    const file = try std.Io.Dir.cwd().createFile(io, helper_path, .{ .exclusive = true, .permissions = privatePermissions(0o700) });
    defer file.close(io);
    errdefer std.Io.Dir.cwd().deleteFile(io, helper_path) catch {};
    try file.writeStreamingAll(io, helper.bytes);
}

/// fork(byok): removes what `writeHelper` wrote. A helper that is gone already
/// is fine; anything else is logged.
fn removeHelper(io: std.Io, helper_dir_path: []const u8, helper_path: []const u8) void {
    std.Io.Dir.cwd().deleteFile(io, helper_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => debug_trace.logf("tool-bridge", "fxtool not removed err={s}", .{@errorName(err)}),
    };
    std.Io.Dir.cwd().deleteDir(io, helper_dir_path) catch |err| debug_trace.logf("tool-bridge", "fxtool folder not removed err={s}", .{@errorName(err)});
}

/// Writes the byte that ends a wait on a wake pipe. Each pipe gets one byte, so
/// it never fills and the write does not block. A failed write leaves the wait
/// to its safety poll, so it is only logged, with the error's name.
fn writeWakeByte(wake: sock.Wake) void {
    const reason = wake.signal() orelse return;
    debug_trace.logf("tool-bridge", "bridge wake not written err={s}; the wait ends at its safety poll", .{reason});
}

fn closeListenerLocked(io: std.Io) void {
    if (bridge.listener) |*listener| listener.deinit(io);
    bridge.listener = null;
    if (bridge.wake) |wake| wake.close();
    bridge.wake = null;
    if (bridge.socket_path) |path| {
        std.Io.Dir.cwd().deleteFile(io, path) catch |err| debug_trace.logf("tool-bridge", "bridge socket not removed err={s}", .{@errorName(err)});
        gpa.free(path);
    }
    // After the socket, so a refused client that checks the lock meets no socket next.
    if (bridge.live_file) |file| file.close(io);
    bridge.live_file = null;
    if (bridge.live_path) |path| {
        std.Io.Dir.cwd().deleteFile(io, path) catch |err| debug_trace.logf("tool-bridge", "bridge live file not removed err={s}", .{@errorName(err)});
        gpa.free(path);
    }
    bridge.live_path = null;
    if (bridge.helper_dir_path) |folder| if (bridge.helper_path) |path| {
        (HelperPaths{ .dir = folder, .path = path, .owned = bridge.helper_owned }).release(io);
    };
    bridge.helper_path = null;
    bridge.helper_dir_path = null;
    bridge.helper_owned = false;
    if (bridge.dir_path) |path| {
        std.Io.Dir.cwd().deleteDir(io, path) catch |err| debug_trace.logf("tool-bridge", "bridge directory not removed err={s}", .{@errorName(err)});
        gpa.free(path);
    }
    bridge.socket_path = null;
    bridge.dir_path = null;
    for (bridge.chats.items) |chat| gpa.free(chat);
    bridge.chats.clearAndFree(gpa);
    debug_trace.logf("tool-bridge", "bridge closed", .{});
}

/// Takes the core's new state and runs its effects: cancels, withdrawals,
/// and logs here, and each call and reply handed to its request's serving
/// task. A step can start another request's queued call, let its waiting go,
/// drop it, or ask a waiting request's check again, so a step wakes the tasks
/// that wait on the bridge, unless it only refused or logged a stale answer,
/// which changes nothing.
/// `event` names the core event that led to the effects.
fn applyLocked(out: bridge_core.Output, event: []const u8) void {
    var changed = out.len == 0;
    for (out.effects()) |effect| switch (effect) {
        .refuse, .answer => {},
        .log => |log| if (log.drop != .stale) {
            changed = true;
        },
        else => changed = true,
    };
    for (out.effects()) |effect| switch (effect) {
        .cancel => |id| {
            debug_trace.logf("tool-bridge", "request={d} running call cancelled after {s}; its result is dropped", .{ @backingInt(id), event });
            if (liveLocked(id)) |live| live.cancel.store(true, .release);
        },
        .withdraw => |id| {
            debug_trace.logf("tool-bridge", "request={d} client or owner gone; its permission prompt stays until answered, and nothing runs", .{@backingInt(id)});
            // fork(byok): marked as a cancel is, so the answer that ends the
            // prompt keeps no session approval for a request nobody waits on.
            if (liveLocked(id)) |live| live.cancel.store(true, .release);
        },
        .log => |log| debug_trace.logf("tool-bridge", "request={d} dropped={s}", .{ @backingInt(log.id), @tagName(log.drop) }),
        .call => |work| if (liveLocked(work.id)) |live| {
            live.call = true;
        } else debug_trace.logf("tool-bridge", "request={d} call not run: no task serves it", .{@backingInt(work.id)}),
        .reply => |reply| if (liveLocked(reply.id)) |live| {
            live.reply = reply.outcome;
            live.reply_event = event;
        } else debug_trace.logf("tool-bridge", "request={d} reply not written: no task serves it", .{@backingInt(reply.id)}),
        // An admission's check is the admitting task's own; a check asked
        // again goes to the request's task, which waits for it.
        .authorize => |work| if (liveLocked(work.id)) |live| {
            live.recheck = true;
        },
        // The task that sent a refused request or a context request writes
        // its answer; no other task waits on it. The wire takes no context
        // request yet (upstream `tests/tla/mcp_call/design/FINISH.md` F3).
        .refuse, .answer => {},
    };
    if (changed) bridge.changed.broadcast(io_mod.getIo());
}

fn liveLocked(id: bridge_core.RequestId) ?*Live {
    for (bridge.live.items) |live| {
        if (live.id == id) return live;
    }
    return null;
}

fn step(event: bridge_core.Event) bridge_core.Output {
    bridge.steps += 1;
    const out = bridge_core.step(&bridge_state, event);
    applyLocked(out, @tagName(event));
    return out;
}

/// `step`, with the cause its replies name given as `cause` rather than the
/// event's name (`endedText`).
fn stepNamed(event: bridge_core.Event, cause: []const u8) void {
    bridge.steps += 1;
    applyLocked(bridge_core.step(&bridge_state, event), cause);
}

/// fork(byok): how long the accept loop waits after a failed poll or accept.
const accept_retry_ms: u32 = 100;

fn acceptLoop() void {
    const io = io_mod.getIo();
    const listener = &bridge.listener.?;
    const wake_read = bridge.wake.?.read_end;
    while (!bridge.stop.load(.acquire)) {
        bridge.mutex.lockUncancelable(io);
        // At the most connections, new clients wait in the listener's queue,
        // unaccepted and costing fx nothing, until a connection ends.
        while (bridge.connections >= max_connections and !bridge.stop.load(.acquire)) {
            bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(wake_safety_poll_ms), .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => {
                    bridge.mutex.unlock(io);
                    debug_trace.logf("tool-bridge", "bridge accept loop cancelled while full", .{});
                    return;
                },
            };
        }
        bridge.accept_waits += 1;
        bridge.changed.broadcast(io);
        bridge.mutex.unlock(io);
        if (bridge.stop.load(.acquire)) return;
        var fds = [_]sock.PollFd{ sock.pollFd(listener.handle(), sock.poll_in), sock.pollFd(wake_read, sock.poll_in) };
        // A failed poll is tried again after a pause: ending the loop would
        // leave the bridge reading as running with no one accepting.
        const ready = sock.poll(&fds, wake_safety_poll_ms) catch |err| {
            debug_trace.logf("tool-bridge", "bridge accept poll failed err={s}", .{@errorName(err)});
            io_mod.sleep(accept_retry_ms * std.time.ns_per_ms);
            continue;
        };
        if (fds[1].revents != 0) {
            if (fds[0].revents != 0) debug_trace.logf("tool-bridge", "bridge accept loop ends on stop; a connection that arrived with the stop is not accepted", .{});
            return;
        }
        if (ready == 0) continue;
        const stream = listener.accept(io) catch |err| {
            // A client that left between the poll and the accept leaves nothing to accept.
            if (err != error.WouldBlock) {
                // A lasting failure, as with no file descriptors left, would
                // report the same waiting connection at once: wait a little,
                // or until a stop, before trying again.
                debug_trace.logf("tool-bridge", "bridge accept failed err={s}", .{@errorName(err)});
                var wake_fd = [_]sock.PollFd{sock.pollFd(wake_read, sock.poll_in)};
                _ = sock.poll(&wake_fd, accept_retry_ms) catch io_mod.sleep(accept_retry_ms * std.time.ns_per_ms);
            }
            continue;
        };
        // Only this loop adds a connection, and it waited for room above.
        bridge.mutex.lockUncancelable(io);
        bridge.connections += 1;
        bridge.mutex.unlock(io);
        bridge.connection_tasks.concurrent(io, serve, .{ stream, wake_read }) catch |err| {
            debug_trace.logf("tool-bridge", "bridge connection dropped: no task err={s}", .{@errorName(err)});
            finishConnection(io, stream);
            continue;
        };
    }
}

fn finishConnection(io: std.Io, stream: sock.Conn) void {
    stream.close(io);
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    bridge.connections -= 1;
    bridge.changed.broadcast(io);
}

const ReadError = error{ TooLarge, Silent, Closed, ReadFailed, OutOfMemory, Canceled };

/// Reads one request line within the deadline, without its newline. Ends
/// with `error.Canceled` when the bridge stops first: the wake byte that
/// `beginStopLocked` writes ends the wait at once.
fn readRequestLine(arena: Allocator, fd: sock.Socket, wake_read: sock.Socket) ReadError![]const u8 {
    const io = io_mod.getIo();
    var line: std.ArrayList(u8) = .empty;
    const deadline = io_mod.milliTimestamp() + request_deadline_ms;
    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        try io.checkCancel();
        const remaining = deadline - io_mod.milliTimestamp();
        if (remaining <= 0) return error.Silent;
        bridge.mutex.lockUncancelable(io);
        bridge.request_polls += 1;
        bridge.changed.broadcast(io);
        bridge.mutex.unlock(io);
        var fds = [_]sock.PollFd{ sock.pollFd(fd, sock.poll_in), sock.pollFd(wake_read, sock.poll_in) };
        const outcome = sock.pollOnce(&fds, @min(remaining, wake_safety_poll_ms)) catch return error.ReadFailed;
        if (outcome == .interrupted) continue;
        if (fds[1].revents != 0) return error.Canceled;
        if (outcome == .timed_out or fds[0].revents == 0) continue;
        const n = switch (sock.recv(fd, &chunk)) {
            .bytes => |n| n,
            .again => continue,
            .closed => return error.Closed,
            .failed => return error.ReadFailed,
        };
        if (std.mem.findScalar(u8, chunk[0..n], '\n')) |end| {
            if (line.items.len + end > wire.max_request_bytes) return error.TooLarge;
            try line.appendSlice(arena, chunk[0..end]);
            return line.items;
        }
        if (line.items.len + n > wire.max_request_bytes) return error.TooLarge;
        try line.appendSlice(arena, chunk[0..n]);
    }
}

/// Writes one reply. Returns whether the client got all of it: false when
/// the client left, or when the write went `replyStallMs` without progress
/// (upstream vercel-labs/fx `tests/tla/mcp_call/spec/McpCall.tla` ReplyDone with `delivered` false).
fn writeReply(stream: sock.Conn, status: wire.Status, reason: ?wire.Reason, bytes: []const u8) bool {
    return writeReplyAs(stream, .{ .status = status, .reason = reason }, bytes);
}

/// A reply's header but its length, which its bytes give.
const ReplyHead = struct {
    status: wire.Status,
    reason: ?wire.Reason = null,
    too_large: bool = false,
    summary: wire.Summary = .full,
};

/// fork(byok): calls of one command whose result's summary the client
/// prints. A command that loops over many inputs gets these and no more, so
/// its own output is not lost among summary lines.
pub const summarized_calls: u32 = 3;

/// fork(byok): how much summary the client prints for a command's next
/// result, after `answered` earlier ones. The last one says that it is the
/// last. Pure.
fn summaryFor(answered: u32) wire.Summary {
    if (answered + 1 < summarized_calls) return .full;
    return if (answered + 1 == summarized_calls) .last else .none;
}

test "fork(byok): a command's first results get a summary, the last of them says so, and later ones none" {
    try std.testing.expectEqual(wire.Summary.full, summaryFor(0));
    try std.testing.expectEqual(wire.Summary.full, summaryFor(summarized_calls - 2));
    try std.testing.expectEqual(wire.Summary.last, summaryFor(summarized_calls - 1));
    try std.testing.expectEqual(wire.Summary.none, summaryFor(summarized_calls));
    try std.testing.expectEqual(wire.Summary.none, summaryFor(std.math.maxInt(u32) - 1));
}

/// `writeReply` with every header field.
fn writeReplyAs(stream: sock.Conn, head: ReplyHead, bytes: []const u8) bool {
    var buffer: [256]u8 = undefined;
    var header: std.Io.Writer = .fixed(&buffer);
    wire.writeHeader(&header, .{ .status = head.status, .reason = head.reason, .too_large = head.too_large, .summary = head.summary, .bytes = bytes.len }) catch return false;
    const fd = stream.handle();
    // macOS can block a large `send` on a Unix socket whose client does not
    // read, even with MSG_DONTWAIT, so the stall limit needs a non-blocking socket.
    sock.setNonBlocking(fd) catch |err| debug_trace.logf("tool-bridge", "reply write may block: the socket could not be made non-blocking err={s}", .{@errorName(err)});
    const stall_ms = replyStallMs();
    return sendAll(fd, header.buffered(), stall_ms) and sendAll(fd, bytes, stall_ms);
}

/// Sends all of `bytes` to `fd`. Gives up when the client left, or when
/// `stall_ms` pass with no byte taken. Uses `send` and `poll` directly,
/// because a socket writer that waits on its own cannot be given a limit.
fn sendAll(fd: sock.Socket, bytes: []const u8, stall_ms: u32) bool {
    var sent: usize = 0;
    var progress_ms = io_mod.awakeMilliTimestamp();
    while (sent < bytes.len) {
        switch (sock.sendNow(fd, bytes[sent..])) {
            .bytes => |n| {
                sent += n;
                progress_ms = io_mod.awakeMilliTimestamp();
                continue;
            },
            .again => {},
            .failed => |err| {
                debug_trace.logf("tool-bridge", "reply write ended after {d} of {d} bytes err={s}", .{ sent, bytes.len, err });
                return false;
            },
        }
        const left = @as(i64, stall_ms) - (io_mod.awakeMilliTimestamp() - progress_ms);
        if (left <= 0) {
            debug_trace.logf("tool-bridge", "reply write stalled for {d} ms after {d} of {d} bytes; the client stopped reading", .{ stall_ms, sent, bytes.len });
            return false;
        }
        var fds = [_]sock.PollFd{sock.pollFd(fd, sock.poll_out)};
        _ = sock.pollOnce(&fds, @min(left, wake_safety_poll_ms)) catch |err| {
            debug_trace.logf("tool-bridge", "reply write ended: poll failed err={s}", .{@errorName(err)});
            return false;
        };
    }
    return true;
}

fn refusalMessage(reason: wire.Reason) []const u8 {
    return switch (reason) {
        .closed => "The fx session that started this command has ended.",
        .unauthorized => "This command was not started by fx's shell tool, or it has ended.",
        .unsupported_version => "This fxtool is from another fx version than the running session. Run the fx that started the session, or restart the session with this one.",
        .busy => entries_full_text,
        .malformed => "The request was not an fxtool request. Send requests with the fx that started the session.",
        .too_large => "The request is over 1 MiB. Pass smaller arguments.",
    };
}

/// The core's busy refusal, past `max_entries` requests. Each request has its
/// connection and the bridge accepts no more than that, so a client meets it
/// only if that ever changes.
const entries_full_text = std.fmt.comptimePrint("fx already has {d} fxtool requests open in this process, the most it takes at once. Nothing ran; run it again when one finishes.", .{bridge_core.max_entries});

/// What a client the core refused is told.
fn refusalText(refusal: bridge_core.Refusal) []const u8 {
    return refusalMessage(wire.Reason.fromRefusal(refusal));
}

/// What a request whose check needed a person, and whose agent had no turn
/// in `wait_ms` to ask one, is told. It goes out as the wire reason
/// `unauthorized` with these words, since older clients read a reason they
/// do not know as a lost connection.
fn noTurnText(arena: Allocator, wait_ms: u32) []const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    text.writer.writeAll("This call needs a person's approval, and the agent that ran this command had no turn in ") catch return no_turn_fallback;
    capability_mod.formatWait(wait_ms, &text.writer) catch return no_turn_fallback;
    text.writer.writeAll(" to ask. Nothing ran; run it again while the agent works on a prompt.") catch return no_turn_fallback;
    return text.written();
}

/// fork(byok): the first pause between checks of a request that needs a
/// person while its agent's turn runs and can ask no one; each pause after
/// it doubles, up to the most.
const turn_recheck_pause_ms = 250;
const turn_recheck_pause_max_ms = 4_000;

/// fork(byok): whether request `id` still waits on its permission check: its
/// client has not left. Called with the bridge mutex held.
fn requestStillAsks(id: bridge_core.RequestId) bool {
    return bridge_core.stageOf(&bridge_state, id) == .authorizing;
}

const no_asker_text = "This call needs a person's approval, and no one could be asked while the agent worked. Nothing ran.";

const stopped_asking_text = "This call needs a person's approval, and fx stopped asking for it: its command or fx's tool bridge ended first. Nothing ran.";

const no_turn_fallback = "This call needs a person's approval, and the agent that ran this command had no turn to ask. Nothing ran.";

/// What a client socket shows after a poll.
const Peek = union(enum) {
    /// The client closed or reset its end.
    gone,
    /// Nothing to read.
    quiet,
    /// The client sent bytes after its request line.
    bytes,
    /// The peek itself failed; the error's name.
    failed: []const u8,
};

/// Peeks at client socket `fd`, given the events a poll reported on it.
fn peekClient(fd: sock.Socket, revents: i16) Peek {
    if ((revents & sock.poll_gone) != 0) return .gone;
    if ((revents & sock.poll_in) == 0) return .quiet;
    return switch (sock.peekByte(fd)) {
        .closed => .gone,
        .again => .quiet,
        .failed => |err| .{ .failed = err },
        .bytes => .bytes,
    };
}

/// Watches a served connection and reports its client leaving.
const Watch = struct {
    fd: sock.Socket,
    id: bridge_core.RequestId,
    /// The pipe that ends `run`. `serve` closes it.
    wake: sock.Wake,
    done: std.atomic.Value(bool) = .init(false),
    /// Set once the watch has logged why it cannot watch its client: bytes sent after the request line, or a failed peek. Each watch logs one such line.
    extra_logged: bool = false,

    fn run(self: *Watch) void {
        const io = io_mod.getIo();
        while (!self.done.load(.acquire)) {
            var fds = [_]sock.PollFd{ sock.pollFd(self.fd, sock.poll_in), sock.pollFd(self.wake.read_end, sock.poll_in) };
            const ready = sock.poll(&fds, wake_safety_poll_ms) catch |err| {
                debug_trace.logf("tool-bridge", "request={d} disconnect watch ended: poll failed err={s}", .{ @backingInt(self.id), @errorName(err) });
                return;
            };
            if (fds[1].revents != 0) return;
            if (ready == 0) continue;
            const seen = peekClient(self.fd, fds[0].revents);
            if (seen == .gone) {
                bridge.mutex.lockUncancelable(io);
                _ = step(.{ .client_gone = self.id });
                bridge.mutex.unlock(io);
                return;
            }
            // The client sent more than its one line: not ours to read. Log it once,
            // then wait on the wake byte alone, so the unread bytes do not spin this loop.
            if (!self.extra_logged and seen != .quiet) {
                self.extra_logged = true;
                switch (seen) {
                    .failed => |err| debug_trace.logf("tool-bridge", "request={d} disconnect watch could not peek the client err={s}; it checks again every 100 ms", .{ @backingInt(self.id), err }),
                    else => debug_trace.logf("tool-bridge", "request={d} client sent bytes after its request line; the watch leaves them unread", .{@backingInt(self.id)}),
                }
            }
            var wake_only = [_]sock.PollFd{sock.pollFd(self.wake.read_end, sock.poll_in)};
            _ = sock.poll(&wake_only, poll_ms) catch |err| {
                debug_trace.logf("tool-bridge", "request={d} disconnect watch ended: poll failed err={s}", .{ @backingInt(self.id), @errorName(err) });
                return;
            };
            if (wake_only[0].revents != 0) return;
        }
    }
};

/// A request the core admitted. `admit` returns it with `bridge.mutex` held
/// and room for its entry in `bridge.live`.
const Admitted = struct {
    work: bridge_core.Work,
    registration: *Registration,
};

/// Admits `request`. Returns with `bridge.mutex` held when the core admits
/// it. Otherwise it answers the client, releases the mutex, and returns null.
fn admit(io: std.Io, stream: sock.Conn, request: wire.Request) ?Admitted {
    const token: bridge_core.Token = request.token orelse @splat(0);
    bridge.mutex.lockUncancelable(io);
    // Room for the request's entry, taken in the same lock hold as its
    // admission, so a request served meanwhile cannot take it.
    bridge.live.ensureUnusedCapacity(gpa, 1) catch {
        bridge.mutex.unlock(io);
        debug_trace.logf("tool-bridge", "bridge request dropped op={s}: no memory for its entry", .{@tagName(request.operation)});
        _ = writeReply(stream, .failed, null, "fx could not take this request: out of memory.");
        return null;
    };
    const out = step(.{ .request = .{ .token = token, .version = request.version } });
    for (out.effects()) |effect| switch (effect) {
        .authorize => |work| {
            const registration = for (bridge.registrations.items) |item| {
                if (item.owner == work.owner) break item;
            } else unreachable; // the core admits only registered owners
            return .{ .work = work, .registration = registration };
        },
        .refuse => |refusal| {
            bridge.mutex.unlock(io);
            refuse(stream, request.operation, refusal);
            return null;
        },
        else => {},
    };
    bridge.mutex.unlock(io);
    debug_trace.logf("tool-bridge", "bridge request dropped op={s}: the core neither admitted nor refused it", .{@tagName(request.operation)});
    return null;
}

/// Answers a context request, `hello` or `info`, at once. The core checks it
/// as a request but takes no entry, so it never waits, takes no room, and
/// starts no check or call (upstream `tests/tla/mcp_call/spec/McpCall.tla`
/// ContextNeverWaits, ContextNeverActs), and the answer names the token's own
/// command (ContextNamesOwnSession).
fn answerContext(io: std.Io, arena: Allocator, stream: sock.Conn, request: wire.Request, op: bridge_core.ContextOp) void {
    const token: bridge_core.Token = request.token orelse @splat(0);
    bridge.mutex.lockUncancelable(io);
    const out = step(.{ .context_request = .{ .token = token, .version = request.version, .op = op } });
    for (out.effects()) |effect| switch (effect) {
        .refuse => |refusal| {
            bridge.mutex.unlock(io);
            refuse(stream, request.operation, refusal);
            return;
        },
        .answer => |answer| {
            const registration = registrationLocked(answer.owner) orelse {
                bridge.mutex.unlock(io);
                // Only the bridge's own owner has no registration, and no command holds its token.
                debug_trace.logf("tool-bridge", "bridge op={s} not answered: no command holds the token of owner={d}", .{ @tagName(op), @backingInt(answer.owner) });
                _ = writeReply(stream, .failed, null, "fx has no command for this token.");
                return;
            };
            const bytes = contextJson(arena, op, registration.facts) catch {
                bridge.mutex.unlock(io);
                debug_trace.logf("tool-bridge", "bridge op={s} not answered: no memory for the reply", .{@tagName(op)});
                _ = writeReply(stream, .failed, null, "fx could not answer: out of memory.");
                return;
            };
            bridge.mutex.unlock(io);
            debug_trace.logf("tool-bridge", "bridge answered op={s} owner={d}", .{ @tagName(op), @backingInt(answer.owner) });
            _ = writeReply(stream, .ok, null, bytes);
            return;
        },
        else => {},
    };
    bridge.mutex.unlock(io);
    debug_trace.logf("tool-bridge", "bridge op={s} dropped: the core neither answered nor refused it", .{@tagName(op)});
}

fn registrationLocked(owner: bridge_core.OwnerId) ?*Registration {
    for (bridge.registrations.items) |item| {
        if (item.owner == owner) return item;
    }
    return null;
}

/// The limits a command's requests meet, which `hello` reports.
const ContextLimits = struct { request_bytes: usize, calls_in_flight: u8, entries: u8 };

/// `hello`'s answer, and `info`'s with the command's own facts after it.
/// The result borrows nothing from `facts`.
fn contextJson(arena: Allocator, op: bridge_core.ContextOp, facts: Facts) Allocator.Error![]u8 {
    const all_ops = [_][]const u8{ "hello", "info", "call", "list", "search", "help" };
    const ops: []const []const u8 = if (facts.tools) &all_ops else all_ops[0..2];
    const limits: ContextLimits = .{ .request_bytes = wire.max_request_bytes, .calls_in_flight = bridge_state.capacity, .entries = bridge_state.entry_limit };
    var out: std.Io.Writer.Allocating = .init(arena);
    const options: std.json.Stringify.Options = .{ .emit_null_optional_fields = true };
    const written = switch (op) {
        .hello => std.json.Stringify.value(.{ .protocol = bridge_core.protocol_version, .fx_version = facts.fx_version, .ops = ops, .limits = limits }, options, &out.writer),
        .info, .status => std.json.Stringify.value(.{
            .protocol = bridge_core.protocol_version,
            .fx_version = facts.fx_version,
            .ops = ops,
            .limits = limits,
            .session_id = facts.chat,
            .agent = facts.agent,
            .workspace_root = facts.workspace_root,
        }, options, &out.writer),
    };
    written catch return error.OutOfMemory;
    return out.toOwnedSlice() catch error.OutOfMemory;
}

/// fork(byok): `gpa` that zeroes what it gives back. A request's memory
/// holds the agent's credentials, copied into its context for the call, and
/// the call's arguments and result, so none of it stays in freed memory.
const zeroing_gpa: Allocator = .{ .ptr = undefined, .vtable = &.{
    .alloc = zeroingAlloc,
    .resize = zeroingResize,
    .remap = zeroingRemap,
    .free = zeroingFree,
} };

fn zeroingAlloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    return gpa.rawAlloc(len, alignment, ret_addr);
}

fn zeroingResize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    if (!gpa.rawResize(memory, alignment, new_len, ret_addr)) return false;
    if (new_len < memory.len) std.crypto.secureZero(u8, memory[new_len..]);
    return true;
}

/// Never moves memory in place of the caller: a move would free the old
/// bytes unzeroed. The caller then allocates, copies, and frees here.
fn zeroingRemap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    return if (zeroingResize(undefined, memory, alignment, new_len, ret_addr)) memory.ptr else null;
}

fn zeroingFree(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    std.crypto.secureZero(u8, memory);
    gpa.rawFree(memory, alignment, ret_addr);
}

/// Answers a request the core refused, and logs why.
fn refuse(stream: sock.Conn, operation: wire.Operation, refusal: bridge_core.Refusal) void {
    debug_trace.logf("tool-bridge", "bridge refused op={s} reason={s}", .{ @tagName(operation), @tagName(refusal) });
    _ = writeReply(stream, .refused, wire.Reason.fromRefusal(refusal), refusalText(refusal));
}

/// fork(byok): whether `token` belongs to a registration now.
fn tokenInForce(io: std.Io, token: ?bridge_core.Token) bool {
    const value = token orelse return false;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    return bridge_core.ownerOf(&bridge_state, value) != null;
}

// `closeBridge` awaits this task before closeListenerLocked closes wake_read.
fn serve(stream: sock.Conn, wake_read: sock.Socket) void {
    const io = io_mod.getIo();
    defer finishConnection(io, stream);
    var arena_state = std.heap.ArenaAllocator.init(bridge.request_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const line = readRequestLine(arena, stream.handle(), wake_read) catch |err| {
        debug_trace.logf("tool-bridge", "bridge request not read err={s}", .{@errorName(err)});
        if (err == error.TooLarge) _ = writeReply(stream, .refused, .too_large, refusalMessage(.too_large));
        if (err == error.Silent) _ = writeReply(stream, .refused, .malformed, refusalMessage(.malformed));
        return;
    };
    // fork(byok): a sender that holds no token in force (on Windows, any
    // local user can reach the loopback port) gets no JSON built for its
    // line, which could take far more memory than the line itself.
    if (!tokenInForce(io, wire.peekToken(line))) {
        debug_trace.logf("tool-bridge", "bridge refused a request: no token in force at its start", .{});
        _ = writeReply(stream, .refused, wire.Reason.fromRefusal(.unauthorized), refusalText(.unauthorized));
        return;
    }
    const request = wire.parseRequest(arena, line) catch |err| {
        debug_trace.logf("tool-bridge", "bridge request malformed err={s}", .{@errorName(err)});
        _ = writeReply(stream, .refused, .malformed, refusalMessage(.malformed));
        return;
    };

    if (request.operation.context()) |op| return answerContext(io, arena, stream, request, op);
    const admitted = admit(io, stream, request) orelse return;
    const registration = admitted.registration;
    const work = admitted.work;
    var live: Live = .{ .id = work.id, .registration = registration, .agent_id = registration.agent.id };
    bridge.live.appendAssumeCapacity(&live);
    registration.in_use += 1;
    bridge.mutex.unlock(io);
    defer {
        bridge.mutex.lockUncancelable(io);
        for (bridge.live.items, 0..) |item, index| {
            if (item == &live) {
                _ = bridge.live.swapRemove(index);
                break;
            }
        }
        registration.in_use -= 1;
        bridge.changed.broadcast(io);
        // The command ended and no shell call follows it while this request
        // ran: the registration ends with its last request.
        if (registration.in_use == 0 and !registration.command_running and !registration.followed) endUnusedLocked(io, registration);
        bridge.mutex.unlock(io);
    }

    var watch: Watch = .{ .fd = stream.handle(), .id = work.id, .wake = undefined };
    var watcher: ?std.Io.Future(void) = null;
    if (sock.Wake.open()) |wake| {
        watch.wake = wake;
        watcher = std.Io.concurrent(io, Watch.run, .{&watch}) catch |err| blk: {
            debug_trace.logf("tool-bridge", "request={d} runs without a disconnect watch err={s}", .{ @backingInt(work.id), @errorName(err) });
            wake.close();
            break :blk null;
        };
    } else |err| {
        debug_trace.logf("tool-bridge", "request={d} runs without a disconnect watch: no wake pipe err={s}", .{ @backingInt(work.id), @errorName(err) });
    }
    defer if (watcher) |*task| {
        watch.done.store(true, .release);
        writeWakeByte(watch.wake);
        task.await(io);
        watch.wake.close();
    };

    const request_id = fmt_rt.allocPrint(arena, "fxtool-{d}", .{@backingInt(work.id)}) catch "fxtool";
    var kept: ?KeptOutcome = null;
    defer if (kept) |outcome| outcome.deinit();
    const wait_ms = roomWaitMs();
    const turn_wait_limit_ms = turnWaitMs();
    // Every period the request waits for a turn counts toward its limit.
    var turn_waited_ms: i64 = 0;
    // fork(byok): each check opens the agent anew; two arenas take turns, so
    // a request checked again and again keeps only the last two checks.
    var check_arenas: [2]std.heap.ArenaAllocator = .{ .init(arena), .init(arena) };
    defer for (&check_arenas) |*check_arena| check_arena.deinit();
    var check_index: usize = 0;
    var recheck_pause_ms: i64 = turn_recheck_pause_ms;
    var check = Check.run(check_arenas[0].allocator(), registration, request_id, request.operation, &live.cancel, true);
    bridge.mutex.lockUncancelable(io);
    // Each pass is one permission check, built from the agent's state now; a
    // turn of the agent that starts while the request waits for one asks for
    // it again (`applyLocked`).
    while (true) {
        live.recheck = false;
        _ = step(.{ .authorized = .{ .id = work.id, .decision = check.decision() } });
        if (check.authorization != .needs_turn) break;
        // A turn of the agent already runs: the core asked for the check again.
        if (!live.recheck) {
            // Gone: its client left during the check, so nothing ran and nothing is owed.
            if (bridge_core.stageOf(&bridge_state, work.id) != .awaiting_turn) break;
            bridge.turn_waits += 1;
            bridge.changed.broadcast(io);
            debug_trace.logf("tool-bridge", "request={d} needs a person and waits for a turn of its agent agent={d}", .{ @backingInt(work.id), registration.agent.id });
            const started_ms = io_mod.awakeMilliTimestamp();
            while (!live.recheck and live.reply == null and bridge_core.stageOf(&bridge_state, work.id) != null) {
                const waited_ms = turn_waited_ms + (io_mod.awakeMilliTimestamp() - started_ms);
                if (bridge_core.turnWaitOver(waited_ms, turn_wait_limit_ms)) {
                    debug_trace.logf("tool-bridge", "request={d} waited {d} ms for a turn of its agent; nothing ran", .{ @backingInt(work.id), waited_ms });
                    _ = step(.{ .turn_wait_timeout = work.id });
                    break;
                }
                const slice_ms = @min(@as(i64, turn_wait_limit_ms) - waited_ms, wake_safety_poll_ms);
                bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(slice_ms), .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {},
                    error.Canceled => {
                        debug_trace.logf("tool-bridge", "request={d} stopped waiting for a turn: the bridge stopped; nothing ran", .{@backingInt(work.id)});
                        _ = step(.{ .client_gone = work.id });
                        break;
                    },
                };
            }
            turn_waited_ms += io_mod.awakeMilliTimestamp() - started_ms;
            if (!live.recheck) break;
        } else {
            // fork(byok): a turn of the agent runs, yet its check still needs
            // a person no one can ask now (an ACP client that takes no
            // permission request): ask again after a pause, and stop once the
            // pauses add up to the turn wait.
            if (bridge_core.turnWaitOver(turn_waited_ms, turn_wait_limit_ms)) {
                debug_trace.logf("tool-bridge", "request={d} needed a person through {d} ms of its agent's turns; nothing ran", .{ @backingInt(work.id), turn_waited_ms });
                check.authorization = .{ .deny = no_asker_text };
                continue;
            }
            // The pause grows, and other requests' changes do not end it.
            const started_ms = io_mod.awakeMilliTimestamp();
            const until_ms = started_ms + @min(@as(i64, turn_wait_limit_ms) - turn_waited_ms, recheck_pause_ms);
            recheck_pause_ms = @min(recheck_pause_ms * 2, turn_recheck_pause_max_ms);
            var stopped = false;
            while (live.reply == null and !live.cancel.load(.acquire) and requestStillAsks(work.id)) {
                const left_ms = until_ms - io_mod.awakeMilliTimestamp();
                if (left_ms <= 0) break;
                bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(left_ms), .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {},
                    error.Canceled => {
                        stopped = true;
                        break;
                    },
                };
            }
            turn_waited_ms += io_mod.awakeMilliTimestamp() - started_ms;
            if (stopped or !requestStillAsks(work.id)) {
                debug_trace.logf("tool-bridge", "request={d} stopped asking again: its client left or the bridge stopped; nothing ran", .{@backingInt(work.id)});
                check.authorization = .{ .deny = stopped_asking_text };
                continue;
            }
        }
        bridge.mutex.unlock(io);
        check_index = 1 - check_index;
        _ = check_arenas[check_index].reset(.retain_capacity);
        check = Check.run(check_arenas[check_index].allocator(), registration, request_id, request.operation, &live.cancel, true);
        bridge.mutex.lockUncancelable(io);
    }
    const capability = check.capability;
    const authorization = check.authorization;
    // A reply owed already came while the request waited for a turn.
    const waited_for: Wait = if (live.reply != null) .turn else .room;
    const queued_ms = io_mod.awakeMilliTimestamp();
    if (live.reply == null and bridge_core.stageOf(&bridge_state, work.id) == .queued) {
        debug_trace.logf("tool-bridge", "request={d} waits for room", .{@backingInt(work.id)});
    }
    // fork(byok): set once the request has waited for room, so the call
    // checks the agent again before it runs (`runAfterRoomWait`).
    var waited_for_room = false;
    // The core starts the call when it has room, first in first out, or owes
    // a reply, or drops the request when its client leaves (`applyLocked`).
    while (live.reply == null) {
        if (live.call) {
            live.call = false;
            if (builtin.is_test) while (test_park_started_calls.load(.acquire)) bridge.changed.waitUncancelable(io, &bridge.mutex);
            // Another task's step started this call, and a later step let it go
            // before this task woke: nothing has run, so nothing is sent.
            if (bridge_core.stageOf(&bridge_state, work.id) != .calling) {
                debug_trace.logf("tool-bridge", "request={d} call not started: its client or command ended first; nothing ran", .{@backingInt(work.id)});
                _ = step(.{ .call_finished = .{ .id = work.id, .outcome = .failed } });
                break;
            }
            live.running = true;
            bridge.mutex.unlock(io);
            kept = if (waited_for_room)
                runAfterRoomWait(arena, registration, capability.?, request_id, request.operation, authorization.allow, &live.cancel)
            else
                runKeepingOutcome(capability.?, request_id, request.operation, authorization.allow, &live.cancel);
            bridge.mutex.lockUncancelable(io);
            live.running = false;
            // A follower's `unfollow` waits for this call.
            bridge.changed.broadcast(io);
            // A result too large holds no data, as a failed call's.
            _ = step(.{ .call_finished = .{ .id = work.id, .outcome = switch (kept.?.status) {
                .ok => .ok,
                .tool_error => .tool_error,
                .failed, .too_large => .failed,
                .busy => .busy,
            } } });
            // The core logs a dropped result unless the call ran nothing, as a
            // cancelled call does, so that drop is logged here.
            if (live.reply == null and (kept.?.status == .failed or kept.?.status == .too_large)) debug_trace.logf("tool-bridge", "request={d} failed result dropped: its client or command ended first", .{@backingInt(work.id)});
            break;
        }
        // Gone: its client left while it waited, so nothing ran and nothing is owed.
        if (bridge_core.stageOf(&bridge_state, work.id) == null) {
            debug_trace.logf("tool-bridge", "request={d} let go: its client left while it waited; nothing ran", .{@backingInt(work.id)});
            break;
        }
        const waited_ms = io_mod.awakeMilliTimestamp() - queued_ms;
        if (waited_ms >= wait_ms) {
            debug_trace.logf("tool-bridge", "request={d} waited {d} ms for room; nothing ran", .{ @backingInt(work.id), waited_ms });
            _ = step(.{ .queue_timeout = work.id });
            continue;
        }
        const slice_ms = @min(@as(i64, wait_ms) - waited_ms, wake_safety_poll_ms);
        waited_for_room = true;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(slice_ms), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => {
                debug_trace.logf("tool-bridge", "request={d} left the queue: the bridge stopped; nothing ran", .{@backingInt(work.id)});
                _ = step(.{ .client_gone = work.id });
                break;
            },
        };
    }
    const reply = live.reply;
    const reply_event = live.reply_event;
    // fork(byok): a result of a call counts toward the command's summaries.
    var summary: wire.Summary = .full;
    if (reply != null and reply.? == .ok and request.operation == .call) {
        summary = summaryFor(registration.answered_calls);
        registration.answered_calls +|= 1;
    }
    bridge.mutex.unlock(io);
    const outcome = reply orelse return;
    const answer: struct { status: wire.Status, reason: ?wire.Reason = null, too_large: bool = false, bytes: []const u8 } = switch (outcome) {
        .ok => .{ .status = .ok, .bytes = kept.?.bytes },
        .tool_error => .{ .status = .tool_error, .bytes = kept.?.bytes },
        // A client from before `too_large` reads it as a failure with these words.
        // fork(byok): a call its check denied after its wait for room ran
        // nothing, and is told so as any denied call is.
        .failed => if (kept.?.denied)
            .{ .status = .denied, .bytes = kept.?.bytes }
        else
            .{ .status = .failed, .too_large = kept.?.status == .too_large, .bytes = kept.?.bytes },
        .denied => .{ .status = .denied, .bytes = authorization.deny },
        // Its server had no room (the call's own words), or the queue's wait ran out.
        .busy => .{ .status = .refused, .reason = .busy, .bytes = if (kept) |value| value.bytes else queueFullText(arena, wait_ms) },
        .ended => .{ .status = .refused, .reason = .closed, .bytes = endedText(reply_event, waited_for) },
        .no_turn => .{ .status = .refused, .reason = .unauthorized, .bytes = noTurnText(arena, turn_wait_limit_ms) },
    };
    const delivered = writeReplyAs(stream, .{ .status = answer.status, .reason = answer.reason, .too_large = answer.too_large, .summary = summary }, answer.bytes);
    bridge.mutex.lockUncancelable(io);
    _ = step(.{ .reply_done = .{ .id = work.id, .delivery = if (delivered) .delivered else .lost } });
    bridge.mutex.unlock(io);
}

/// What a request that waited its full time in the queue is told.
fn queueFullText(arena: Allocator, wait_ms: u32) []const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    fmt_rt.print(&text.writer, "fx already runs {d} fxtool requests at once in this process, and this one waited ", .{bridge_core.default_capacity}) catch return queue_full_fallback;
    capability_mod.formatWait(wait_ms, &text.writer) catch return queue_full_fallback;
    text.writer.writeAll(" for one to finish. Nothing ran; run it again when they finish.") catch return queue_full_fallback;
    return text.written();
}

const queue_full_fallback = "fx already runs as many fxtool requests as it takes at once, and this one waited too long for room. Nothing ran.";

/// What a request is told when the agent that ran its command has ended: an
/// ACP session that closed, or a subagent's run outside the terminal app.
/// fork(byok): what a command's call reads once code mode was turned off.
const code_mode_off_text = "Code mode is off for this session now, so fx refuses calls from commands. Nothing ran.";
const agent_ended_text = "The session or run that started this command has ended, so fx can't check this call for it. Nothing ran.";

/// What a request let go while it waited for room or for a turn is told, by
/// the core event that let it go.
fn endedText(event: []const u8, wait: Wait) []const u8 {
    if (std.mem.eql(u8, event, "agent_ended")) return switch (wait) {
        .room => "The session or run that started this command ended while the call waited for room. Nothing ran.",
        .turn => "The session or run that started this command ended while the call waited for a turn of its agent. Nothing ran.",
    };
    const command_ended = std.mem.eql(u8, event, "owner_removed");
    return switch (wait) {
        .room => if (command_ended)
            "The command that ran this call ended while the call waited for room. Nothing ran."
        else
            "fx stopped serving fxtool while this call waited for room. Nothing ran.",
        .turn => if (command_ended)
            "The command that ran this call ended while the call waited for a turn of its agent. Nothing ran."
        else
            "fx stopped serving fxtool while this call waited for a turn of its agent. Nothing ran.",
    };
}

/// What a request waited for when it was let go.
const Wait = enum { room, turn };

/// One permission check of a request: the capability its agent opened for
/// it, and what the check decided.
const withdrawn_text = "The command's request ended before its check.";

const Check = struct {
    /// Null when the agent could not open one; the check then denies.
    capability: ?capability_mod.Capability,
    authorization: capability_mod.Authorization,

    /// Opens the agent's capability with the rows in the follower's group, if
    /// one follows the command, and checks the call. A lookup reads tool
    /// metadata only, like the agent's own toolbox search, so it has no
    /// check to wait for. `cancel` is the request's, which its agent's end
    /// sets to stop the check.
    /// `ask_person` false: the check asks no one (`Opening.ask_person`),
    /// so it neither waits for nor holds the agent's prompt.
    fn run(arena: Allocator, registration: *Registration, request_id: []const u8, operation: wire.Operation, cancel: *std.atomic.Value(bool), ask_person: bool) Check {
        const io = io_mod.getIo();
        bridge.mutex.lockUncancelable(io);
        const row = registration.row;
        bridge.mutex.unlock(io);
        const capability = registration.agent.open(arena, .{
            .agent_id = registration.agent.id,
            .row = row,
            .root_user_intent_context = registration.root_user_intent_context,
            .cancel = cancel,
            .ask_person = ask_person,
        }) catch |err| return .{
            .capability = null,
            .authorization = .{ .deny = if (err == error.AgentEnded)
                agent_ended_text
            else if (err == error.CodeModeOff)
                code_mode_off_text
            else
                fmt_rt.allocPrint(arena, "fx could not check this call for its agent: {s}", .{@errorName(err)}) catch "fx could not check this call for its agent." },
        };
        return .{
            .capability = capability,
            .authorization = switch (operation) {
                .call => |value| blk: {
                    if (ask_person) registration.prompt.lockUncancelable(io);
                    defer if (ask_person) registration.prompt.unlock(io);
                    // A request that went while it waited for the prompt
                    // (its command ended) asks no one: nothing reads its
                    // answer.
                    if (ask_person and cancel.load(.acquire)) break :blk .{ .deny = withdrawn_text };
                    break :blk capability.authorize(arena, request_id, value.tool, value.arguments_json) catch |err|
                        .{ .deny = arena.print("The permission check for {f} failed: {s}", .{ text_utils.terminalSafe(value.tool), @errorName(err) }) catch "The permission check failed." };
                },
                .list, .search, .help => .{ .allow = .{} },
                // `serve` answers a context request before it is admitted.
                .hello, .info => .{ .deny = "fx answers a question about the session without a check." },
            },
        };
    }

    fn decision(self: Check) bridge_core.Decision {
        return switch (self.authorization) {
            .allow => .allow,
            .deny => .deny,
            .needs_turn => .needs_turn,
        };
    }
};

/// fork(byok): runs a call that waited for room only if its agent still
/// allows it now. The check runs again without asking anyone (the agent,
/// CodeMode, its mode, rules and grants may have changed meanwhile): a call
/// it allows runs with what it allowed, and one it denies does not run. One
/// it would now ask a person about runs with the earlier allow only when a
/// person approved this very call then, so an "Allow once" is asked once;
/// otherwise nothing runs and the call fails with why. Called without the
/// bridge mutex.
fn runAfterRoomWait(
    arena: Allocator,
    registration: *Registration,
    capability: capability_mod.Capability,
    request_id: []const u8,
    operation: wire.Operation,
    allowed: @FieldType(capability_mod.Authorization, "allow"),
    cancel: *std.atomic.Value(bool),
) KeptOutcome {
    if (operation != .call) return runKeepingOutcome(capability, request_id, operation, allowed, cancel);
    const check = Check.run(arena, registration, request_id, operation, cancel, false);
    switch (check.authorization) {
        .allow => |now_allowed| return runKeepingOutcome(check.capability.?, request_id, operation, now_allowed, cancel),
        .deny => |why| {
            debug_trace.logf("tool-bridge", "request={s} not run after its wait for room: its check now denies it", .{request_id});
            return .{ .status = .failed, .bytes = why, .owned = false, .denied = true };
        },
        .needs_turn => {
            if (allowed.person_approved) return runKeepingOutcome(capability, request_id, operation, allowed, cancel);
            debug_trace.logf("tool-bridge", "request={s} not run after its wait for room: its check now needs a person", .{request_id});
            return .{ .status = .failed, .bytes = changed_while_waiting_text, .owned = false };
        },
    }
}

const changed_while_waiting_text = "This call waited for room, and meanwhile its agent's permissions changed so that it needs a person's approval. Nothing ran; run it again.";

const KeptOutcome = struct {
    status: capability_mod.CallStatus,
    bytes: []const u8,
    /// Whether `bytes` is `bridge.request_allocator`'s, rather than a fixed message.
    owned: bool,
    /// fork(byok): its check denied it after its wait for room, so it ran
    /// nothing and its client is told it was denied.
    denied: bool = false,

    fn deinit(self: KeptOutcome) void {
        if (self.owned) bridge.request_allocator.free(self.bytes);
    }
};

/// Runs an admitted request's work in an arena of its own, and keeps one
/// copy of its outcome's bytes. The arena goes before the reply is written,
/// so a reply that waits for a slow client holds the result and nothing else
/// of the call (test "a reply that waits for its client holds one copy of
/// its result, and nothing else of the call").
fn runKeepingOutcome(
    capability: capability_mod.Capability,
    request_id: []const u8,
    operation: wire.Operation,
    allowed: @FieldType(capability_mod.Authorization, "allow"),
    cancel: *std.atomic.Value(bool),
) KeptOutcome {
    var work_state = std.heap.ArenaAllocator.init(bridge.request_allocator);
    defer work_state.deinit();
    const work = work_state.allocator();
    const outcome = runOperation(work, capability, request_id, operation, allowed, cancel) catch |err|
        capability_mod.CallOutcome{ .status = .failed, .bytes = fmt_rt.allocPrint(work, "The tool call failed: {s}", .{@errorName(err)}) catch "The tool call failed." };
    const bytes = bridge.request_allocator.dupe(u8, outcome.bytes) catch {
        debug_trace.logf("tool-bridge", "request={s} dropped=result bytes={d} reason=no memory to keep it for the reply", .{ request_id, outcome.bytes.len });
        return .{ .status = .failed, .bytes = "fx could not keep the result: out of memory.", .owned = false };
    };
    return .{ .status = outcome.status, .bytes = bytes, .owned = true };
}

/// Runs an admitted request's work: its tool call, or its lookup.
fn runOperation(
    arena: Allocator,
    capability: capability_mod.Capability,
    request_id: []const u8,
    operation: wire.Operation,
    allowed: @FieldType(capability_mod.Authorization, "allow"),
    cancel: *std.atomic.Value(bool),
) anyerror!capability_mod.CallOutcome {
    if (operation.lookup()) |question| return capability.lookup(arena, question, cancel);
    return capability.call(arena, request_id, operation.call.tool, operation.call.arguments_json, allowed, cancel);
}

/// An agent whose permission check and call the test controls.
const FakeTool = struct {
    agent_id: u32 = 1,
    allow: bool = true,
    /// While set, the permission check answers that it needs a person whom
    /// no one can ask until a turn of the agent starts.
    needs_turn: std.atomic.Value(bool) = .init(false),
    /// Permission checks run, each on a capability opened for its request.
    checks: std.atomic.Value(u32) = .init(0),
    opens: std.atomic.Value(u32) = .init(0),
    /// The permission check ends in an error instead of a decision.
    fail: bool = false,
    /// While set, the permission check waits, as for a prompt.
    gate: std.atomic.Value(bool) = .init(false),
    /// When set, the check's wait ends at its cancel, as a review's does.
    cancel_stops_check: bool = false,
    /// The cancel of the check opened last, kept while `cancel_stops_check`.
    check_cancel: std.atomic.Value(?*std.atomic.Value(bool)) = .init(null),
    authorizing: std.atomic.Value(bool) = .init(false),
    calls: std.atomic.Value(u32) = .init(0),
    /// When above zero, a call answers with this many bytes, after it asks
    /// its arena for `work_bytes` more, as a real call's copies do.
    result_bytes: usize = 0,
    work_bytes: usize = 0,
    /// While set, a call runs until it is cancelled, as a long tool call does.
    long_call: std.atomic.Value(bool) = .init(false),
    /// While set, a cancelled call does not end yet, as one whose server
    /// answers its cancel late.
    linger: std.atomic.Value(bool) = .init(false),
    calling: std.atomic.Value(bool) = .init(false),
    /// While set, each call waits until it is cleared or the call is cancelled.
    hold: std.atomic.Value(bool) = .init(false),
    /// Calls running now, and the most that ran at once.
    running: std.atomic.Value(u32) = .init(0),
    most_running: std.atomic.Value(u32) = .init(0),
    /// Once set, the agent has ended, and every open fails.
    ended: std.atomic.Value(bool) = .init(false),
    /// Once set, the agent's code mode is off, and every open fails.
    code_mode_off: std.atomic.Value(bool) = .init(false),
    /// Once set, the permission check denies every call, as after a switch
    /// to a mode without the tool.
    forbids: std.atomic.Value(bool) = .init(false),
    /// While set, the permission check asks a person, who allows the call
    /// (`asked` counts them); a check that may ask no one answers
    /// `needs_turn` instead (`quiet_checks` counts them).
    asks_person: std.atomic.Value(bool) = .init(false),
    asked: std.atomic.Value(u32) = .init(0),
    quiet_checks: std.atomic.Value(u32) = .init(0),
    /// What the last open was given as the user's requests, kept by the
    /// test's thread only after the request ends.
    last_intent: [64]u8 = undefined,
    last_intent_len: std.atomic.Value(usize) = .init(0),

    fn agentCapability(self: *FakeTool) capability_mod.AgentCapability {
        return .{ .context = @ptrCast(self), .id = self.agent_id, .open_fn = open };
    }

    fn open(raw: *anyopaque, arena: Allocator, opening: capability_mod.Opening) anyerror!capability_mod.Capability {
        _ = arena;
        const self: *FakeTool = @ptrCast(@alignCast(raw));
        _ = self.opens.fetchAdd(1, .acq_rel);
        if (self.ended.load(.acquire)) return error.AgentEnded;
        if (self.code_mode_off.load(.acquire)) return error.CodeModeOff;
        if (self.cancel_stops_check) self.check_cancel.store(opening.cancel, .release);
        const intent = opening.root_user_intent_context[0..@min(opening.root_user_intent_context.len, self.last_intent.len)];
        @memcpy(self.last_intent[0..intent.len], intent);
        self.last_intent_len.store(intent.len, .release);
        const check_fn = if (opening.ask_person) &authorize else &authorizeAskingNoOne;
        return .{ .context = raw, .authorize_fn = check_fn, .call_fn = run, .lookup_fn = lookup };
    }

    fn authorizeAskingNoOne(raw: *anyopaque, arena: Allocator, request_id: []const u8, tool: []const u8, arguments_json: []const u8) anyerror!capability_mod.Authorization {
        const self: *FakeTool = @ptrCast(@alignCast(raw));
        if (!self.asks_person.load(.acquire)) return authorize(raw, arena, request_id, tool, arguments_json);
        _ = self.quiet_checks.fetchAdd(1, .acq_rel);
        return .needs_turn;
    }

    fn lookup(raw: *anyopaque, arena: Allocator, question: capability_mod.Lookup, cancel: *std.atomic.Value(bool)) anyerror!capability_mod.CallOutcome {
        _ = .{ raw, cancel };
        return switch (question) {
            .list, .search, .help => |text| .{ .status = .ok, .bytes = try fmt_rt.allocPrint(arena, "{s} {s}\n", .{ @tagName(question), text }) },
        };
    }

    fn authorize(raw: *anyopaque, arena: Allocator, request_id: []const u8, tool: []const u8, arguments_json: []const u8) anyerror!capability_mod.Authorization {
        _ = .{ arena, request_id, tool, arguments_json };
        const self: *FakeTool = @ptrCast(@alignCast(raw));
        self.authorizing.store(true, .release);
        while (self.gate.load(.acquire)) {
            if (self.check_cancel.load(.acquire)) |cancel| if (cancel.load(.acquire)) return error.Cancelled;
            io_mod.sleep(5 * std.time.ns_per_ms);
        }
        _ = self.checks.fetchAdd(1, .acq_rel);
        if (self.fail) return error.PermissionCheckFailed;
        if (self.needs_turn.load(.acquire)) return .needs_turn;
        if (self.forbids.load(.acquire)) return .{ .deny = "Denied by the test's mode." };
        if (self.asks_person.load(.acquire)) {
            _ = self.asked.fetchAdd(1, .acq_rel);
            return .{ .allow = .{ .person_approved = true } };
        }
        return if (self.allow) .{ .allow = .{} } else .{ .deny = "Denied by the test." };
    }

    fn run(raw: *anyopaque, arena: Allocator, request_id: []const u8, tool: []const u8, arguments_json: []const u8, allowed: @FieldType(capability_mod.Authorization, "allow"), cancel: *std.atomic.Value(bool)) anyerror!capability_mod.CallOutcome {
        _ = .{ request_id, allowed };
        const self: *FakeTool = @ptrCast(@alignCast(raw));
        _ = self.calls.fetchAdd(1, .acq_rel);
        self.calling.store(true, .release);
        _ = self.most_running.fetchMax(self.running.fetchAdd(1, .acq_rel) + 1, .acq_rel);
        defer _ = self.running.fetchSub(1, .acq_rel);
        {
            const io = io_mod.getIo();
            bridge.mutex.lockUncancelable(io);
            defer bridge.mutex.unlock(io);
            // Tells a test that waits for calls that one started.
            bridge.changed.broadcast(io);
            // `releaseHold` and a cancel each wake this wait (`applyLocked`).
            while (self.hold.load(.acquire) and !cancel.load(.acquire)) {
                bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(wake_safety_poll_ms), .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {},
                    error.Canceled => return err,
                };
            }
        }
        if (self.long_call.load(.acquire)) {
            const io = io_mod.getIo();
            bridge.mutex.lockUncancelable(io);
            defer bridge.mutex.unlock(io);
            // A cancel sets the flag under the bridge mutex and wakes this wait (`applyLocked`).
            while (!cancel.load(.acquire)) {
                bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(wake_safety_poll_ms), .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {},
                    error.Canceled => return err,
                };
            }
        }
        if (cancel.load(.acquire)) {
            const io = io_mod.getIo();
            bridge.mutex.lockUncancelable(io);
            defer bridge.mutex.unlock(io);
            // `releaseLinger` wakes this wait.
            while (self.linger.load(.acquire)) bridge.changed.waitUncancelable(io, &bridge.mutex);
            return .{ .status = .failed, .bytes = "Cancelled by the test." };
        }
        if (self.result_bytes > 0) {
            @memset(try arena.alloc(u8, self.work_bytes), 'w');
            const result = try arena.alloc(u8, self.result_bytes);
            @memset(result, 'r');
            return .{ .status = .ok, .bytes = result };
        }
        return .{ .status = .ok, .bytes = try fmt_rt.allocPrint(arena, "{s} {s}\n", .{ tool, arguments_json }) };
    }
};

fn waitFor(flag: *const std.atomic.Value(bool)) !void {
    var waited: u32 = 0;
    while (!flag.load(.acquire)) : (waited += 1) {
        if (waited > 1000) return error.TestTimedOut;
        io_mod.sleep(5 * std.time.ns_per_ms);
    }
}

const client = @import("client.zig");

/// Ends the command and its shell call's following, then settles the bridge.
fn endCommandAndUnfollow(registration: *Registration) void {
    commandEnded(commandId(registration));
    unfollow(registration);
    settle() catch |err| std.debug.panic("the bridge did not settle after a command's end: {t}", .{err});
}

/// The end of a test's command: waits, for at most 5 s, until the bridge
/// settles and collects the task that stopped it, as `leaveStopForExit`
/// does, so the next test starts with nothing of this one left. It is no
/// owner's end, since the test can end another command after it.
fn settle() !void {
    if (!collectStop(io_mod.awakeMilliTimestamp() + 5_000, .test_wait)) return error.TestTimedOut;
}

test "a shell call's command reaches its tool, and a forged token reaches nothing" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    try std.testing.expectEqualStrings(wire.socket_env, variables[0].name);
    const socket_path = variables[0].value;
    const token = wire.parseToken(variables[1].value).?;

    const reply = try client.call(arena, std.testing.io, socket_path, token, .{ .call = .{ .tool = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" } });
    try std.testing.expectEqual(wire.Status.ok, reply.header.status);
    try std.testing.expectEqualStrings("read_file {\"path\":\"a.txt\"}\n", reply.bytes);

    const forged = try client.call(arena, std.testing.io, socket_path, @splat(7), .{ .call = .{ .tool = "read_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.refused, forged.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, forged.header.reason.?);
    try std.testing.expectEqual(@as(u32, 1), tool.calls.load(.acquire));
}

/// The bytes an allocator holds now, counted from every thread that uses it.
const HeldBytes = struct {
    child: Allocator,
    held: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *HeldBytes) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn grew(self: *HeldBytes, from: usize, to: usize) void {
        if (to >= from) _ = self.held.fetchAdd(to - from, .acq_rel) else _ = self.held.fetchSub(from - to, .acq_rel);
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *HeldBytes = @ptrCast(@alignCast(context));
        const memory = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.grew(0, len);
        return memory;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *HeldBytes = @ptrCast(@alignCast(context));
        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        self.grew(memory.len, new_len);
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *HeldBytes = @ptrCast(@alignCast(context));
        const moved = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        self.grew(memory.len, new_len);
        return moved;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *HeldBytes = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, ret_addr);
        self.grew(memory.len, 0);
    }
};

test "a reply that waits for its client holds one copy of its result, and nothing else of the call" {
    if (!supported) return error.SkipZigTest;
    const result_bytes = 1024 * 1024;
    var counted: HeldBytes = .{ .child = std.heap.c_allocator };
    bridge.request_allocator = counted.allocator();
    defer bridge.request_allocator = gpa;
    var tool: FakeTool = .{ .result_bytes = result_bytes, .work_bytes = 8 * result_bytes };
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    const token = wire.parseToken(variables[1].value).?;

    const io = std.testing.io;
    const stream = try sock.connect(io, variables[0].value);
    defer stream.close(io);
    var write_buffer: [1024]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try wire.writeRequest(&writer.interface, token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    // The client reads the header and then stops: the reply now waits on it.
    var read_buffer: [wire.max_header_bytes]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    const header_line = (try reader.interface.takeDelimiter('\n')).?;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const header = try wire.parseHeader(arena_state.allocator(), header_line);
    try std.testing.expectEqual(wire.Status.ok, header.status);
    const held = counted.held.load(.acquire);
    // The reply's one copy, and the request's own few bytes.
    const request_bytes = 64 * 1024;
    if (held > result_bytes + request_bytes) {
        std.debug.print("a waiting reply holds {d} bytes, over {d}\n", .{ held, result_bytes + request_bytes });
        return error.TestHeldTooMuch;
    }
    const bytes = try reader.interface.readAllocAll(arena_state.allocator(), @intCast(header.bytes));
    try std.testing.expectEqual(@as(usize, result_bytes), bytes.len);
    try std.testing.expect(std.mem.allEqual(u8, bytes, 'r'));
}

test "a denied call does not run" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{ .allow = false };
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    const reply = try client.call(arena, std.testing.io, variables[0].value, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.denied, reply.header.status);
    try std.testing.expectEqualStrings("Denied by the test.", reply.bytes);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "a failed permission check names the tool as visible escapes, not raw bytes" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{ .fail = true };
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    // The name is a word from a command line, so it can hold any byte.
    const reply = try client.call(arena, std.testing.io, variables[0].value, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_\x1b]0;x\x07\x00t", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.denied, reply.header.status);
    try std.testing.expectEqualStrings("The permission check for edit_\\x1b]0;x\\x07\\x00t failed: PermissionCheckFailed", reply.bytes);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "a lookup answers without a permission check, and a forged token gets none" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A permission check would wait forever, and would deny.
    var tool: FakeTool = .{ .allow = false };
    tool.gate.store(true, .release);
    defer tool.gate.store(false, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    const token = wire.parseToken(variables[1].value).?;
    for ([_]wire.Operation{ .{ .list = "web" }, .{ .search = "open issues" }, .{ .help = "read_file" } }) |operation| {
        const reply = try client.call(arena, std.testing.io, variables[0].value, token, operation);
        try std.testing.expectEqual(wire.Status.ok, reply.header.status);
        try std.testing.expectEqualStrings(try arena.print("{s} {s}\n", .{ @tagName(operation), operation.subject() }), reply.bytes);
        const forged = try client.call(arena, std.testing.io, variables[0].value, @splat(7), operation);
        try std.testing.expectEqual(wire.Reason.unauthorized, forged.header.reason.?);
    }
    try std.testing.expect(!tool.authorizing.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "hello and info answer at once for the token's own command, with no check, and a forged token or an ended command gets none" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A permission check would wait forever, and would deny.
    var tool: FakeTool = .{ .allow = false };
    tool.gate.store(true, .release);
    defer tool.gate.store(false, .release);
    const main_chat = try register(tool.agentCapability(), null, "", .{ .chat = "chat-a", .workspace_root = "/w/a", .fx_version = "9.9.9", .tools = true });
    defer endCommandAndUnfollow(main_chat);
    const subagent = try register(tool.agentCapability(), null, "", .{ .chat = "chat-b", .agent = "reviewer", .fx_version = "9.9.9" });
    var subagent_running = true;
    defer if (subagent_running) endCommandAndUnfollow(subagent);
    const socket_path = try arena.dupe(u8, main_chat.environment()[0].value);
    const main_token = wire.parseToken(main_chat.environment()[1].value).?;
    const sub_token = wire.parseToken(subagent.environment()[1].value).?;
    const limits = try arena.print(",\"limits\":{{\"request_bytes\":{d},\"calls_in_flight\":{d},\"entries\":{d}}}", .{ wire.max_request_bytes, bridge_core.default_capacity, bridge_core.max_entries });

    // Each command hears about its own chat and agent, and only a session that lends its tools lists them.
    const info = try client.call(arena, std.testing.io, socket_path, main_token, .info);
    try std.testing.expectEqual(wire.Status.ok, info.header.status);
    try std.testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "{\"protocol\":1,\"fx_version\":\"9.9.9\",\"ops\":[\"hello\",\"info\",\"call\",\"list\",\"search\",\"help\"]", limits, ",\"session_id\":\"chat-a\",\"agent\":null,\"workspace_root\":\"/w/a\"}" }), info.bytes);
    const sub_info = try client.call(arena, std.testing.io, socket_path, sub_token, .info);
    try std.testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "{\"protocol\":1,\"fx_version\":\"9.9.9\",\"ops\":[\"hello\",\"info\"]", limits, ",\"session_id\":\"chat-b\",\"agent\":\"reviewer\",\"workspace_root\":null}" }), sub_info.bytes);
    const hello = try client.call(arena, std.testing.io, socket_path, sub_token, .hello);
    try std.testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "{\"protocol\":1,\"fx_version\":\"9.9.9\",\"ops\":[\"hello\",\"info\"]", limits, "}" }), hello.bytes);

    const forged = try client.call(arena, std.testing.io, socket_path, @splat(7), .info);
    try std.testing.expectEqual(wire.Status.refused, forged.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, forged.header.reason.?);
    try std.testing.expect(!tool.authorizing.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));

    // A command's end takes its token's answers with it.
    endCommandAndUnfollow(subagent);
    subagent_running = false;
    const ended = try client.call(arena, std.testing.io, socket_path, sub_token, .info);
    try std.testing.expectEqual(wire.Status.refused, ended.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, ended.header.reason.?);
}

/// The session the core keeps for `registration`'s command.
fn sessionOf(registration: *const Registration) !bridge_core.SessionId {
    const io = std.testing.io;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    const view = bridge_core.abstract(&bridge_state);
    for (view.owners()) |owner| {
        if (owner.id == registration.owner) return owner.session;
    }
    return error.TestUnexpectedResult;
}

test "two chats in one process get two sessions, and a chat keeps its own" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    const first = try register(tool.agentCapability(), null, "", .{ .chat = "chat-a" });
    defer endCommandAndUnfollow(first);
    const second = try register(tool.agentCapability(), null, "", .{ .chat = "chat-b" });
    defer endCommandAndUnfollow(second);
    const again = try register(tool.agentCapability(), null, "", .{ .chat = "chat-a" });
    defer endCommandAndUnfollow(again);
    try std.testing.expectEqual(try sessionOf(first), try sessionOf(again));
    try std.testing.expect(try sessionOf(first) != try sessionOf(second));
}

test "a bridge that stopped numbers the chats from 1 again" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    // A failed check must still end both commands, or the bridge stays open
    // and the test never returns.
    const first = try register(tool.agentCapability(), null, "", .{ .chat = "chat-a" });
    var first_running = true;
    defer if (first_running) endCommandAndUnfollow(first);
    const second = try register(tool.agentCapability(), null, "", .{ .chat = "chat-b" });
    var second_running = true;
    defer if (second_running) endCommandAndUnfollow(second);
    try std.testing.expectEqual(@as(u32, 2), @backingInt(try sessionOf(second)));
    endCommandAndUnfollow(first);
    first_running = false;
    // The last command's end stops the bridge, which forgets its chats.
    endCommandAndUnfollow(second);
    second_running = false;
    const later = try register(tool.agentCapability(), null, "", .{ .chat = "chat-b" });
    defer endCommandAndUnfollow(later);
    try std.testing.expectEqual(@as(u32, 1), @backingInt(try sessionOf(later)));
}

test "a call after its command ended says why" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    const first = try register(tool.agentCapability(), null, "", .{});
    const second = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(second);
    const socket_path = try arena.dupe(u8, first.environment()[0].value);
    const token = wire.parseToken(first.environment()[1].value).?;
    endCommandAndUnfollow(first);
    const reply = try client.call(arena, std.testing.io, socket_path, token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.refused, reply.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, reply.header.reason.?);
    try std.testing.expect(std.mem.find(u8, reply.bytes, "has ended") != null);
    try std.testing.expect(std.mem.find(u8, reply.bytes, "each check as its own shell call") == null);
}

test "fork(byok): a request's memory is zeroed as it is given back" {
    const bytes = try zeroing_gpa.alloc(u8, 64);
    @memset(bytes, 'k');
    try std.testing.expect(zeroing_gpa.resize(bytes, 16));
    // The bytes past the new end were zeroed: malloc keeps them usable.
    for (bytes.ptr[16..64]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    // A grow is left to the caller's alloc, copy, and free.
    const grown = try zeroing_gpa.realloc(bytes[0..16], 4096);
    try std.testing.expectEqualStrings("kkkkkkkkkkkkkkkk", grown[0..16]);
    zeroing_gpa.free(grown);
}

test "fork(byok): a call after code mode was turned off says so, and nothing runs" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const socket_path = try arena.dupe(u8, registration.environment()[0].value);
    const token = wire.parseToken(registration.environment()[1].value).?;
    tool.code_mode_off.store(true, .release);
    const reply = try client.call(arena, std.testing.io, socket_path, token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.denied, reply.header.status);
    try std.testing.expectEqualStrings(code_mode_off_text, reply.bytes);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "refusals explain why the call did not run without short-checks advice" {
    const refusals = [_]bridge_core.Refusal{ .closed, .unauthorized };
    for (refusals) |refusal| {
        const text = refusalText(refusal);
        try std.testing.expect(std.mem.find(u8, text, "each check as its own shell call") == null);
    }
    try std.testing.expectEqualStrings("The fx session that started this command has ended.", refusalText(.closed));
    try std.testing.expectEqualStrings("This command was not started by fx's shell tool, or it has ended.", refusalText(.unauthorized));
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectEqualStrings(
        "This call needs a person's approval, and the agent that ran this command had no turn in 2 minutes to ask. Nothing ran; run it again while the agent works on a prompt.",
        noTurnText(arena_state.allocator(), bridge_core.turn_wait_ms),
    );
}

test "a command that leaves while its call waits for permission runs nothing" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    tool.gate.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const variables = registration.environment();
    const stream = try sock.connect(io, variables[0].value);
    var buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    try waitFor(&tool.authorizing);
    stream.close(io);
    // The watcher notices within its poll interval; the prompt stays.
    io_mod.sleep(4 * poll_ms * std.time.ns_per_ms);
    tool.gate.store(false, .release);
    endCommandAndUnfollow(registration);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "the bridge removes its socket after the last command ends" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var tool: FakeTool = .{};
    const first = try register(tool.agentCapability(), null, "", .{});
    const second = try register(tool.agentCapability(), null, "", .{});
    const id1 = commandId(first);
    const id2 = commandId(second);
    const socket_path = try arena_state.allocator().dupe(u8, first.environment()[0].value);
    try std.testing.expectEqualStrings(socket_path, second.environment()[0].value);
    unfollow(first);
    unfollow(second);
    try std.Io.Dir.cwd().access(io, socket_path, .{});
    commandEnded(id1);
    try std.Io.Dir.cwd().access(io, socket_path, .{});
    commandEnded(id2);
    // The bridge's own task removes it.
    try settle();
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, socket_path, .{}));
}

test "a command that ends after its owner collected the bridge's stop starts no stop, and the next command uses the open bridge" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var tool: FakeTool = .{};
    // A command still runs at its owner's end, as one whose thread a bounded
    // join at exit missed.
    const late = try register(tool.agentCapability(), null, "", .{});
    const late_id = commandId(late);
    const socket_path = try arena_state.allocator().dupe(u8, late.environment()[0].value);
    unfollow(late);
    try std.testing.expect(leaveStopForExit(io_mod.awakeMilliTimestamp() + 5_000));
    // The exit's stop of every child ends it after the collect.
    commandEnded(late_id);
    try std.testing.expect(!closerLeftForTest());
    try std.Io.Dir.cwd().access(io, socket_path, .{});
    const next = try register(tool.agentCapability(), null, "", .{});
    try std.testing.expectEqualStrings(socket_path, next.environment()[0].value);
    endCommandAndUnfollow(next);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, socket_path, .{}));
}

/// Waits until a counter on the bridge has moved past zero, or fails after five
/// seconds. A timed wait on the bridge's condition, not a sleep.
fn waitForCount(io: std.Io, count: *const u32) !void {
    const deadline = io_mod.milliTimestamp() + 5_000;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    while (count.* == 0) {
        const remaining = deadline - io_mod.milliTimestamp();
        if (remaining <= 0) return error.TestTimedOut;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => |e| return e,
        };
    }
}

test "the bridge ends its accept loop when it stops, not at the loop's safety poll" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    // The stop below must be the one that would sit out a full safety poll,
    // so wait until the accept loop has begun its wait.
    waitForCount(io, &bridge.accept_waits) catch |err| {
        endCommandAndUnfollow(registration);
        return err;
    };
    const started = io_mod.milliTimestamp();
    endCommandAndUnfollow(registration);
    // Without the wake byte this stop waits out wake_safety_poll_ms (1000 ms),
    // so the bound is half of it.
    try std.testing.expect(io_mod.milliTimestamp() - started < 500);
}

test "the bridge stops at once, and ends a silent client's connection with it" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    const stream = try sock.connect(io, registration.environment()[0].value);
    defer stream.close(io);
    // The stop must find the connection inside its request-line wait, so wait
    // until the connection has begun one.
    waitForCount(io, &bridge.request_polls) catch |err| {
        endCommandAndUnfollow(registration);
        return err;
    };
    const started = io_mod.milliTimestamp();
    endCommandAndUnfollow(registration);
    // Without the wake byte this stop waits for the request poll's safety timeout (wake_safety_poll_ms).
    try std.testing.expect(io_mod.milliTimestamp() - started < 500);
    try std.testing.expectEqual(@as(u32, 0), bridge.connections);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "a client that stays connected after its lookup does not hold the bridge's stop" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    var stopped = false;
    errdefer if (!stopped) endCommandAndUnfollow(registration);
    const variables = registration.environment();
    const stream = try sock.connect(io, variables[0].value);
    defer stream.close(io);
    var write_buffer: [4096]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .help = "read_file" });
    try writer.interface.flush();
    // Read the whole reply and keep the socket open: the request's watch must end
    // without the client leaving.
    var read_buffer: [wire.max_header_bytes]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    const line = (try reader.interface.takeDelimiter('\n')) orelse return error.TestUnexpectedResult;
    const header = try wire.parseHeader(arena, line);
    try std.testing.expectEqual(wire.Status.ok, header.status);
    _ = try reader.interface.readAllocAll(arena, @intCast(header.bytes));
    const started = io_mod.milliTimestamp();
    stopped = true;
    endCommandAndUnfollow(registration);
    // endCommandAndUnfollow waits for this request's watch to end, which needs the watch's
    // wake byte. Without it the watch would wait out wake_safety_poll_ms (1000 ms).
    try std.testing.expect(io_mod.milliTimestamp() - started < 500);
    try std.testing.expectEqual(@as(u32, 0), bridge.connections);
}

const PendingCall = struct {
    arena_state: std.heap.ArenaAllocator,
    socket_path: []const u8,
    token: bridge_core.Token,
    reply: ?client.Reply = null,
    err: ?anyerror = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *PendingCall) void {
        defer {
            self.done.store(true, .release);
            // Wakes a test that waits on the bridge for a call to end.
            const io = io_mod.getIo();
            bridge.mutex.lockUncancelable(io);
            bridge.changed.broadcast(io);
            bridge.mutex.unlock(io);
        }
        self.reply = client.call(self.arena_state.allocator(), io_mod.getIo(), self.socket_path, self.token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } }) catch |err| {
            self.err = err;
            return;
        };
    }
};

fn waitForConnectionsZero(io: std.Io) !void {
    const deadline = io_mod.milliTimestamp() + 5_000;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    while (bridge.connections > 0) {
        const remaining = deadline - io_mod.milliTimestamp();
        if (remaining <= 0) return error.TestTimedOut;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => |e| return e,
        };
    }
}

test "a command's call runs after its shell call returns, and only a shell call of its own agent follows it" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    errdefer commandEnded(id);
    const socket_path = try arena.dupe(u8, registration.environment()[0].value);
    const token = wire.parseToken(registration.environment()[1].value).?;
    unfollow(registration);

    // No shell call follows the command, and no turn runs: the call runs (B13).
    const reply = try client.call(arena, std.testing.io, socket_path, token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.ok, reply.header.status);
    try std.testing.expectEqualStrings("edit_file {}\n", reply.bytes);
    try std.testing.expectEqual(@as(u32, 1), tool.calls.load(.acquire));

    try std.testing.expectEqual(@as(?*Registration, null), follow(id, tool.agent_id + 1, null));
    const followed = follow(id, tool.agent_id, null) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?*Registration, null), follow(id, tool.agent_id, null));
    unfollow(followed);
    commandEnded(id);
    try settle();
}

const Unfollower = struct {
    registration: *Registration,
    returned: std.atomic.Value(bool) = .init(false),

    fn run(self: *Unfollower) void {
        unfollow(self.registration);
        const io = io_mod.getIo();
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        self.returned.store(true, .release);
        bridge.changed.broadcast(io);
    }
};

test "a shell call that follows a command returns at once while the command's call runs, and the call still replies" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    try waitFor(&tool.calling);
    // The shell call yields, returns, or takes a steer while the call runs (B7).
    var unfollower: Unfollower = .{ .registration = registration };
    const returner = try std.Thread.spawn(.{}, Unfollower.run, .{&unfollower});
    const at_once = waitFor(&unfollower.returned);
    releaseHold(&tool);
    returner.join();
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    commandEnded(id);
    try settle();
    try at_once;
    try std.testing.expectEqual(@as(u32, 1), tool.calls.load(.acquire));
    try std.testing.expectEqual(wire.Status.ok, calls[0].reply.?.header.status);
}

fn requestStage(id: bridge_core.RequestId) ?bridge_core.Stage {
    return bridge_core.stageOf(&bridge_state, id);
}

/// The id of the one request the core holds.
fn onlyRequest() bridge_core.RequestId {
    const view = bridge_core.abstract(&bridge_state);
    std.debug.assert(view.entries().len == 1);
    return view.entries()[0].id;
}

test "a check that needs a person waits for a turn of its agent, and runs once that turn's check allows it" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    tool.needs_turn.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    unfollow(registration);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    try waitForCount(io, &bridge.turn_waits);
    {
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        try std.testing.expectEqual(bridge_core.Stage.awaiting_turn, requestStage(onlyRequest()).?);
    }
    // Another agent's turn wakes nothing.
    turnStarted(tool.agent_id + 1);
    {
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        try std.testing.expectEqual(bridge_core.Stage.awaiting_turn, requestStage(onlyRequest()).?);
    }
    turnEnded(tool.agent_id + 1);
    tool.needs_turn.store(false, .release);
    turnStarted(tool.agent_id);
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    turnEnded(tool.agent_id);
    commandEnded(id);
    try settle();
    try std.testing.expectEqual(wire.Status.ok, calls[0].reply.?.header.status);
    try std.testing.expectEqual(@as(u32, 1), tool.calls.load(.acquire));
    // The turn's check is a new one, on a capability opened for it.
    try std.testing.expectEqual(@as(u32, 2), tool.checks.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), tool.opens.load(.acquire));
}

test "a check that needs a person while its agent's turn runs, and can ask no one, pauses between checks and is denied once the turn wait runs out" {
    if (!supported) return error.SkipZigTest;
    const prev_limit = test_turn_wait_ms.load(.acquire);
    test_turn_wait_ms.store(600, .release);
    defer test_turn_wait_ms.store(prev_limit, .release);
    var tool: FakeTool = .{};
    tool.needs_turn.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    unfollow(registration);
    turnStarted(tool.agent_id);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    turnEnded(tool.agent_id);
    commandEnded(id);
    try settle();
    try std.testing.expectEqual(wire.Status.denied, calls[0].reply.?.header.status);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
    // About one check per pause, not one after another.
    const checks = tool.checks.load(.acquire);
    try std.testing.expect(checks >= 2 and checks <= 600 / turn_recheck_pause_ms + 2);
}

test "a request whose wait for a turn runs out hears that it needed a person, in words an fx v0.0.18 client reads, and runs nothing" {
    if (!supported) return error.SkipZigTest;
    const prev_limit = test_turn_wait_ms.load(.acquire);
    test_turn_wait_ms.store(50, .release);
    defer test_turn_wait_ms.store(prev_limit, .release);
    var tool: FakeTool = .{};
    tool.needs_turn.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    unfollow(registration);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    commandEnded(id);
    try settle();
    const reply = calls[0].reply.?;
    try std.testing.expectEqual(wire.Status.refused, reply.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, reply.header.reason.?);
    var known = false;
    for (v0_0_18_reasons) |name| known = known or std.mem.eql(u8, name, @tagName(reply.header.reason.?));
    try std.testing.expect(known);
    try std.testing.expectEqualStrings("This call needs a person's approval, and the agent that ran this command had no turn in 50 ms to ask. Nothing ran; run it again while the agent works on a prompt.", reply.bytes);
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

fn noRequests(_: void) bool {
    return bridge_core.abstract(&bridge_state).entries().len == 0;
}

test "a request that waits for a turn runs nothing when its command ends or its client leaves" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    tool.needs_turn.store(true, .release);

    const ending = try register(tool.agentCapability(), null, "", .{});
    unfollow(ending);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, ending);
    try waitForCount(io, &bridge.turn_waits);
    // The bridge stops with the last command, so a second one keeps it open.
    var other: FakeTool = .{ .agent_id = 2 };
    const keeper = try register(other.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(keeper);
    commandEnded(commandId(ending));
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    try std.testing.expectEqual(wire.Status.refused, calls[0].reply.?.header.status);
    try std.testing.expectEqual(wire.Reason.closed, calls[0].reply.?.header.reason.?);
    try std.testing.expectEqualStrings("The command that ran this call ended while the call waited for a turn of its agent. Nothing ran.", calls[0].reply.?.bytes);

    const leaving = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(leaving);
    const variables = leaving.environment();
    const stream = try sock.connect(io, variables[0].value);
    var buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    const before = bridge.turn_waits;
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    try waitOnBridge(before, struct {
        fn done(count: u32) bool {
            return bridge.turn_waits > count;
        }
    }.done);
    stream.close(io);
    try waitOnBridge({}, noRequests);
    const checks = tool.checks.load(.acquire);
    tool.needs_turn.store(false, .release);
    turnStarted(tool.agent_id);
    defer turnEnded(tool.agent_id);
    try std.testing.expectEqual(checks, tool.checks.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "an agent that ends before its commands lets their requests go, refuses later ones, and returns once none runs" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Two commands of one agent: one call waits for a turn, one runs.
    var waiting: FakeTool = .{ .agent_id = 7 };
    waiting.needs_turn.store(true, .release);
    var running: FakeTool = .{ .agent_id = 7 };
    running.long_call.store(true, .release);
    var other: FakeTool = .{ .agent_id = 8 };
    const keeper = try register(other.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(keeper);
    const first = try register(waiting.agentCapability(), null, "", .{});
    unfollow(first);
    const second = try register(running.agentCapability(), null, "", .{});
    unfollow(second);
    const first_id = commandId(first);
    const second_id = commandId(second);
    const socket_path = try arena.dupe(u8, first.environment()[0].value);
    const first_token = wire.parseToken(first.environment()[1].value).?;
    var calls: [2]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(calls[0..1], &threads, first);
    try startCalls(calls[1..2], &threads, second);
    try waitForCount(io, &bridge.turn_waits);
    try waitFor(&running.calling);

    waiting.ended.store(true, .release);
    running.ended.store(true, .release);
    agentEnded(7);
    // It returns only after the running call ended, so the agent can go.
    try std.testing.expectEqual(@as(u32, 0), running.running.load(.acquire));
    threads.await(io_mod.getIo()) catch {};
    defer for (&calls) |*pending| pending.arena_state.deinit();
    try std.testing.expectEqual(wire.Status.refused, calls[0].reply.?.header.status);
    try std.testing.expectEqual(wire.Reason.closed, calls[0].reply.?.header.reason.?);
    try std.testing.expectEqualStrings("The session or run that started this command ended while the call waited for a turn of its agent. Nothing ran.", calls[0].reply.?.bytes);
    // A running call that is let go owes no reply: its client hears that the
    // connection was lost, and that the call may have run.
    try std.testing.expect(calls[1].reply == null);
    try std.testing.expectEqual(@as(?anyerror, error.ConnectionLost), calls[1].err);

    // A later request of the ended agent's command is refused, and the
    // commands' own ends change nothing.
    const later = try client.call(arena, io, socket_path, first_token, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.refused, later.header.status);
    try std.testing.expectEqual(wire.Reason.unauthorized, later.header.reason.?);
    commandEnded(first_id);
    commandEnded(second_id);
    try std.testing.expectEqual(@as(u32, 0), waiting.calls.load(.acquire));

    // Another agent's command still runs its calls.
    const kept = try client.call(arena, io, socket_path, wire.parseToken(keeper.environment()[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.ok, kept.header.status);
}

/// Calls `commandEnded` on its own thread, so a test sees whether it waits.
const CommandEnder = struct {
    id: u64,
    returned: std.atomic.Value(bool) = .init(false),

    fn run(self: *CommandEnder) void {
        commandEnded(self.id);
        const io = io_mod.getIo();
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        self.returned.store(true, .release);
        bridge.changed.broadcast(io);
    }

    fn hasReturned(self: *CommandEnder) bool {
        return self.returned.load(.acquire);
    }
};

fn unfollowerReturned(self: *Unfollower) bool {
    return self.returned.load(.acquire);
}

test "a command that ends while its request is in its check returns at once, and that request's end ends the registration and stops the bridge" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var tool: FakeTool = .{};
    tool.gate.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    const socket_path = try arena_state.allocator().dupe(u8, registration.environment()[0].value);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    try waitFor(&tool.authorizing);
    // No shell call follows the command, as after its run returned. Its end,
    // such as a terminal's, comes while the request waits in its check.
    unfollow(registration);
    var ender: CommandEnder = .{ .id = id };
    const thread = try std.Thread.spawn(.{}, CommandEnder.run, .{&ender});
    const returned_at_once = waitOnBridge(&ender, CommandEnder.hasReturned);
    tool.gate.store(false, .release);
    thread.join();
    try returned_at_once;
    try settle();
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, socket_path, .{}));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "a shell call that stops following its ended command waits for the command's cancelled call, whose row is in its group, and then ends the registration" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var tool: FakeTool = .{};
    tool.long_call.store(true, .release);
    tool.linger.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const socket_path = try arena_state.allocator().dupe(u8, registration.environment()[0].value);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    try waitFor(&tool.calling);
    // The command ends while its shell call follows it, as when the user
    // cancels the turn: its end cancels the call.
    commandEnded(commandId(registration));
    var unfollower: Unfollower = .{ .registration = registration };
    const thread = try std.Thread.spawn(.{}, Unfollower.run, .{&unfollower});
    const waits = waitOnBridge({}, struct {
        fn done(_: void) bool {
            return bridge.follower_waits > 0;
        }
    }.done);
    const returned_early = unfollower.returned.load(.acquire);
    releaseLinger(&tool);
    thread.join();
    try waits;
    try settle();
    try std.testing.expect(!returned_early);
    try std.testing.expect(unfollower.returned.load(.acquire));
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, socket_path, .{}));
}

test "a shell call that stops following an ended command returns at once while the command's request is in its check" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var tool: FakeTool = .{};
    tool.gate.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const socket_path = try arena_state.allocator().dupe(u8, registration.environment()[0].value);
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    try waitFor(&tool.authorizing);
    commandEnded(commandId(registration));
    var unfollower: Unfollower = .{ .registration = registration };
    const thread = try std.Thread.spawn(.{}, Unfollower.run, .{&unfollower});
    const returned_at_once = waitOnBridge(&unfollower, unfollowerReturned);
    tool.gate.store(false, .release);
    thread.join();
    try returned_at_once;
    try settle();
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, socket_path, .{}));
}

const AgentEnder = struct {
    agent_id: u32,
    returned: std.atomic.Value(bool) = .init(false),

    fn run(self: *AgentEnder) void {
        agentEnded(self.agent_id);
        const io = io_mod.getIo();
        bridge.mutex.lockUncancelable(io);
        defer bridge.mutex.unlock(io);
        self.returned.store(true, .release);
        bridge.changed.broadcast(io);
    }

    fn returnedOrWaits(self: *AgentEnder) bool {
        return self.returned.load(.acquire) or bridge.agent_end_waits > 0;
    }

    /// Waits until it returned, for at most 5 s, and says whether it did.
    fn awaitReturn(self: *AgentEnder) bool {
        waitOnBridge(self, struct {
            fn done(ender: *AgentEnder) bool {
                return ender.returned.load(.acquire);
            }
        }.done) catch |err| {
            // A wait that times out leaves `returned` unset, which the caller
            // asserts; it then leaves the stuck thread unjoined.
            std.debug.assert(err == error.TestTimedOut or err == error.Canceled);
        };
        return self.returned.load(.acquire);
    }
};

test "an agent that ends while a request of its ended command is in its check returns only after that request ends" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{ .agent_id = 9 };
    tool.gate.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    try waitFor(&tool.authorizing);
    // The command ends while its shell call still follows it: its registration
    // stays, no longer running, with the request inside its check.
    commandEnded(commandId(registration));
    var ender: AgentEnder = .{ .agent_id = tool.agent_id };
    const thread = try std.Thread.spawn(.{}, AgentEnder.run, .{&ender});
    const seen = waitOnBridge(&ender, AgentEnder.returnedOrWaits);
    const returned_early = ender.returned.load(.acquire);
    tool.gate.store(false, .release);
    const returned = ender.awaitReturn();
    if (returned) thread.join();
    unfollow(registration);
    try settle();
    try seen;
    // It must not return while the request still uses the agent, whose state
    // its caller frees next.
    try std.testing.expect(!returned_early);
    try std.testing.expect(returned);
    try std.testing.expectEqual(@as(u32, 1), tool.checks.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
}

test "an agent that ends while its command's request waits in its review stops that review, and returns once the request ended" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{ .agent_id = 11, .cancel_stops_check = true };
    tool.gate.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    try waitFor(&tool.authorizing);
    // The shell call returned; the command still runs when its agent ends.
    unfollow(registration);
    var ender: AgentEnder = .{ .agent_id = tool.agent_id };
    const thread = try std.Thread.spawn(.{}, AgentEnder.run, .{&ender});
    // The gate stays shut, as a review that no answer ends: only the cancel
    // ends the check.
    const returned = ender.awaitReturn();
    tool.gate.store(false, .release);
    thread.join();
    try std.testing.expect(returned);
    try settle();
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.checks.load(.acquire));
}

test "an agent that ends while a shell call follows its command waits for the command's request without holding the registration the follower frees" {
    if (!supported) return error.SkipZigTest;
    // Which of the two waiters wakes first is the scheduler's choice, so the
    // race runs many times.
    for (0..20) |_| {
        var tool: FakeTool = .{ .agent_id = 10 };
        tool.gate.store(true, .release);
        const registration = try register(tool.agentCapability(), null, "", .{});
        var calls: [1]PendingCall = undefined;
        var threads: std.Io.Group = .init;
        try startCalls(&calls, &threads, registration);
        defer finishCalls(&calls, &threads);
        try waitFor(&tool.authorizing);
        var ender: AgentEnder = .{ .agent_id = tool.agent_id };
        const ending = try std.Thread.spawn(.{}, AgentEnder.run, .{&ender});
        // Under the mutex, a registration no longer running means `agentEnded`
        // waits: it holds the mutex from that change until its wait.
        try waitOnBridge(registration, struct {
            fn done(value: *Registration) bool {
                return !value.command_running;
            }
        }.done);
        var unfollower: Unfollower = .{ .registration = registration };
        const leaving = try std.Thread.spawn(.{}, Unfollower.run, .{&unfollower});
        // The follower's `unfollow` returns at once: once it no longer
        // follows, the request frees the registration when it ends.
        try waitOnBridge(registration, struct {
            fn done(value: *Registration) bool {
                return !value.followed;
            }
        }.done);
        tool.gate.store(false, .release);
        const returned = ender.awaitReturn();
        leaving.join();
        if (!returned) return error.TestUnexpectedResult;
        ending.join();
        try settle();
        try std.testing.expect(unfollower.returned.load(.acquire));
        try std.testing.expectEqual(@as(u32, 1), tool.checks.load(.acquire));
    }
}

test "each check of a command's request is given the user's requests that its shell call saw" {
    if (!supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tool: FakeTool = .{};
    var intent_buffer = "current_request: post the summary\n".*;
    const registration = try register(tool.agentCapability(), null, &intent_buffer, .{});
    defer endCommandAndUnfollow(registration);
    // The bridge keeps its own copy.
    @memset(&intent_buffer, 'x');
    const reply = try client.call(arena, std.testing.io, registration.environment()[0].value, wire.parseToken(registration.environment()[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(wire.Status.ok, reply.header.status);
    try std.testing.expectEqualStrings("current_request: post the summary\n", tool.last_intent[0..tool.last_intent_len.load(.acquire)]);
}

test "the turn-wait limit is two minutes unless a positive number of milliseconds is given" {
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs(null));
    try std.testing.expectEqual(@as(u32, 300), parseTurnWaitMs("300"));
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs("0"));
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs("-5"));
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs("abc"));
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs(""));
    try std.testing.expectEqual(bridge_core.turn_wait_ms, parseTurnWaitMs("99999999999"));
}

/// The refusal reasons that upstream's `fx mcp call` in fx v0.0.18 knows,
/// kept so `fxtool` reads the same reasons as that client. That client
/// reads a reply with any other reason as a lost connection that may have run
/// the call, and exits 1.
const v0_0_18_reasons = [_][]const u8{ "closed", "unauthorized", "unsupported_version", "busy", "malformed", "too_large" };

/// Starts one call per entry of `calls`, each in its own task of `threads`, as the
/// command of `registration`.
fn startCalls(calls: []PendingCall, threads: *std.Io.Group, registration: *Registration) !void {
    for (calls) |*pending| pending.* = .{
        .arena_state = .init(std.testing.allocator),
        .socket_path = registration.environment()[0].value,
        .token = wire.parseToken(registration.environment()[1].value).?,
    };
    for (calls) |*pending| try threads.concurrent(io_mod.getIo(), PendingCall.run, .{pending});
}

fn finishCalls(calls: []PendingCall, threads: *std.Io.Group) void {
    threads.await(io_mod.getIo()) catch {};
    for (calls) |*pending| pending.arena_state.deinit();
}

/// Waits on `bridge.changed` until `done` holds, for at most 5 s. `done`
/// runs with the bridge mutex held.
fn waitOnBridge(context: anytype, comptime done: fn (@TypeOf(context)) bool) !void {
    const io = io_mod.getIo();
    const deadline = io_mod.milliTimestamp() + 5_000;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    while (!done(context)) {
        const remaining = deadline - io_mod.milliTimestamp();
        if (remaining <= 0) return error.TestTimedOut;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => |e| return e,
        };
    }
}

/// Lets `tool`'s cancelled calls end, and wakes them.
fn releaseLinger(tool: *FakeTool) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    tool.linger.store(false, .release);
    bridge.changed.broadcast(io);
}

/// Ends the hold on `tool`'s calls and wakes them.
fn releaseHold(tool: *FakeTool) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    tool.hold.store(false, .release);
    bridge.changed.broadcast(io);
}

fn waitForAtLeast(value: *const std.atomic.Value(u32), want: u32) !void {
    const Context = struct { value: *const std.atomic.Value(u32), want: u32 };
    try waitOnBridge(Context{ .value = value, .want = want }, struct {
        fn done(context: Context) bool {
            return context.value.load(.acquire) >= context.want;
        }
    }.done);
}

/// The requests the core holds now in `stage`. Called with the bridge mutex held.
fn entriesInLocked(stage: bridge_core.Stage) usize {
    const view = bridge_core.abstract(&bridge_state);
    var count: usize = 0;
    for (view.entries()) |entry| count += @intFromBool(entry.stage == stage);
    return count;
}

fn waitForEntriesIn(stage: bridge_core.Stage, want: usize) !void {
    const Context = struct { stage: bridge_core.Stage, want: usize };
    try waitOnBridge(Context{ .stage = stage, .want = want }, struct {
        fn done(context: Context) bool {
            return entriesInLocked(context.stage) == context.want;
        }
    }.done);
}

fn waitForConnections(io: std.Io, want: u32) !void {
    const deadline = io_mod.milliTimestamp() + 5_000;
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    while (bridge.connections != want) {
        const remaining = deadline - io_mod.milliTimestamp();
        if (remaining <= 0) return error.TestTimedOut;
        bridge.changed.waitTimeout(io, &bridge.mutex, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } }) catch |err| switch (err) {
            error.Timeout => {},
            error.Canceled => |e| return e,
        };
    }
}

test "an allowed request past the calls in flight waits its turn and runs when one ends" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    errdefer releaseHold(&tool);

    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
    try waitForEntriesIn(.queued, 1);
    // A fixed window is the point: no event announces a refusal or a call that never comes.
    io_mod.sleep(100 * std.time.ns_per_ms);
    // The seventeenth waits: no refusal, and no seventeenth call.
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
    for (&calls) |*pending| try std.testing.expect(!pending.done.load(.acquire));

    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    for (&calls) |*pending| {
        try std.testing.expectEqual(@as(?anyerror, null), pending.err);
        try std.testing.expectEqual(wire.Status.ok, pending.reply.?.header.status);
    }
    try std.testing.expectEqual(@as(u32, calls.len), tool.calls.load(.acquire));
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.most_running.load(.acquire));
}

test "a call that waited for room runs nothing once its agent's tools no longer hold it" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    errdefer releaseHold(&tool);

    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
    try waitForEntriesIn(.queued, 1);
    // The agent's mode changes while the last call waits for room.
    tool.forbids.store(true, .release);
    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    var denied: usize = 0;
    for (&calls) |*pending| {
        try std.testing.expectEqual(@as(?anyerror, null), pending.err);
        // Told it was denied, as a call its first check denies is.
        if (pending.reply.?.header.status == .denied) denied += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), denied);
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
}

test "a call a person allowed once that waited for room runs without asking again" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.asks_person.store(true, .release);
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    errdefer releaseHold(&tool);

    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
    try waitForEntriesIn(.queued, 1);
    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    for (&calls) |*pending| {
        try std.testing.expectEqual(@as(?anyerror, null), pending.err);
        try std.testing.expectEqual(wire.Status.ok, pending.reply.?.header.status);
    }
    // One question for each call, and the waiting call's recheck asked no one.
    try std.testing.expectEqual(@as(u32, calls.len), tool.asked.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), tool.quiet_checks.load(.acquire));
    try std.testing.expectEqual(@as(u32, calls.len), tool.calls.load(.acquire));
}

test "a call no person allowed that waited for room runs nothing once its check would ask one" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    errdefer releaseHold(&tool);

    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
    try waitForEntriesIn(.queued, 1);
    // A rule now asks a person about the tool while the last call waits.
    tool.asks_person.store(true, .release);
    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    var failed: usize = 0;
    for (&calls) |*pending| {
        try std.testing.expectEqual(@as(?anyerror, null), pending.err);
        if (pending.reply.?.header.status == .failed) {
            failed += 1;
            try std.testing.expectEqualStrings(changed_while_waiting_text, pending.reply.?.bytes);
        }
    }
    try std.testing.expectEqual(@as(usize, 1), failed);
    try std.testing.expectEqual(@as(u32, 0), tool.asked.load(.acquire));
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
}

test "a request that waits past the queue's limit hears busy, with the limit, and runs nothing" {
    if (!supported) return error.SkipZigTest;
    const prev_limit = test_room_wait_ms.load(.acquire);
    test_room_wait_ms.store(150, .release);
    defer test_room_wait_ms.store(prev_limit, .release);
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    defer releaseHold(&tool);

    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
    // One request waited out its limit; find its reply.
    try waitOnBridge(@as([]PendingCall, &calls), struct {
        fn done(context: []PendingCall) bool {
            for (context) |*pending| if (pending.done.load(.acquire)) return true;
            return false;
        }
    }.done);
    const refused = for (&calls) |*pending| {
        if (pending.done.load(.acquire)) break pending;
    } else unreachable;
    const reply = refused.reply orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(wire.Status.refused, reply.header.status);
    try std.testing.expectEqual(wire.Reason.busy, reply.header.reason.?);
    try std.testing.expect(std.mem.find(u8, reply.bytes, "16 fxtool requests at once") != null);
    try std.testing.expect(std.mem.find(u8, reply.bytes, "waited 150 ms") != null);
    try std.testing.expect(std.mem.find(u8, reply.bytes, "Nothing ran") != null);
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
}

test "a client past the most connections the bridge serves waits until one ends, then runs" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    // Silent clients take every connection while they wait to send.
    var silent: [max_connections]std.Io.net.Stream = undefined;
    var opened: usize = 0;
    defer for (silent[0..opened]) |stream| stream.close(io);
    while (opened < silent.len) : (opened += 1) silent[opened] = try sock.connect(io, variables[0].value);
    try waitForConnections(io, max_connections);

    var calls: [1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    // A fixed window is the point: no event announces an accept that never comes.
    io_mod.sleep(200 * std.time.ns_per_ms);
    // It waits, unaccepted: not refused, and not run.
    try std.testing.expect(!calls[0].done.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tool.calls.load(.acquire));

    opened -= 1;
    silent[opened].close(io);
    try waitFor(&calls[0].done);
    try std.testing.expectEqual(@as(?anyerror, null), calls[0].err);
    try std.testing.expectEqual(wire.Status.ok, calls[0].reply.?.header.status);
    try std.testing.expectEqual(@as(u32, 1), tool.calls.load(.acquire));
}

test "a reply its client stops reading is given up after the stall limit, and frees its room" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    const prev_stall = test_reply_stall_ms.load(.acquire);
    test_reply_stall_ms.store(150, .release);
    defer test_reply_stall_ms.store(prev_stall, .release);
    var tool: FakeTool = .{ .result_bytes = 8 * 1024 * 1024 };
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    const stream = try sock.connect(io, variables[0].value);
    defer stream.close(io);
    var buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    // The client never reads. The write stalls, and its connection ends while the client still holds it.
    try waitForAtLeast(&tool.calls, 1);
    try waitForConnections(io, 0);
    try std.testing.expectEqual(@as(usize, 0), bridge_core.abstract(&bridge_state).entries().len);
}

test "a queued request its command's end lets go hears that it ended, and runs nothing" {
    if (!supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    const id = commandId(registration);
    var calls: [bridge_core.default_capacity + 1]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    {
        errdefer {
            releaseHold(&tool);
            endCommandAndUnfollow(registration);
        }
        try waitForAtLeast(&tool.calls, bridge_core.default_capacity);
        try waitForEntriesIn(.queued, 1);
    }

    commandEnded(id);
    {
        errdefer unfollow(registration);
        for (&calls) |*pending| try waitFor(&pending.done);
    }
    unfollow(registration);
    try settle();
    var ended: usize = 0;
    for (&calls) |*pending| {
        const reply = pending.reply orelse continue;
        if (reply.header.status != .refused) continue;
        try std.testing.expectEqual(wire.Reason.closed, reply.header.reason.?);
        try std.testing.expect(std.mem.find(u8, reply.bytes, "ended while the call waited for room. Nothing ran.") != null);
        ended += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), ended);
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
}

test "a queued request whose client leaves gives up its place and never runs" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    defer releaseHold(&tool);
    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);

    const variables = registration.environment();
    const stream = try sock.connect(io, variables[0].value);
    var buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    try waitForEntriesIn(.queued, 1);
    stream.close(io);
    try waitForEntriesIn(.queued, 0);

    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    try waitForConnections(io, 0);
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
}

fn parkStartedCalls(park: bool) void {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    test_park_started_calls.store(park, .release);
    bridge.changed.broadcast(io);
}

test "a queued call let go after the core starts it, but before its task runs it, sends nothing" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    tool.hold.store(true, .release);
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    var calls: [bridge_core.default_capacity]PendingCall = undefined;
    var threads: std.Io.Group = .init;
    try startCalls(&calls, &threads, registration);
    defer finishCalls(&calls, &threads);
    defer releaseHold(&tool);
    try waitForAtLeast(&tool.calls, bridge_core.default_capacity);

    const variables = registration.environment();
    const stream = try sock.connect(io, variables[0].value);
    var open = true;
    defer if (open) stream.close(io);
    var buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &buffer);
    try wire.writeRequest(&writer.interface, wire.parseToken(variables[1].value).?, .{ .call = .{ .tool = "edit_file", .arguments_json = "{}" } });
    try writer.interface.flush();
    try waitForEntriesIn(.queued, 1);

    // Room frees: the core starts the seventeenth call, and its task holds before it runs it.
    parkStartedCalls(true);
    defer parkStartedCalls(false);
    releaseHold(&tool);
    for (&calls) |*pending| try waitFor(&pending.done);
    try waitForEntriesIn(.calling, 1);
    // Its client leaves first, so the core lets the call go.
    stream.close(io);
    open = false;
    try waitForEntriesIn(.abandoned_call, 1);

    parkStartedCalls(false);
    try waitForConnections(io, 0);
    try std.testing.expectEqual(@as(u32, bridge_core.default_capacity), tool.calls.load(.acquire));
    try std.testing.expectEqual(@as(usize, 0), bridge_core.abstract(&bridge_state).entries().len);
}

test "the bridge holds the lock on its live file while it runs, and removes the file when it stops" {
    if (!supported) return error.SkipZigTest;
    const io = std.testing.io;
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    var ended = false;
    defer if (!ended) endCommandAndUnfollow(registration);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const live_path = wire.livePath(&path_buffer, registration.environment()[0].value).?;
    const live = try std.Io.Dir.cwd().openFile(io, live_path, .{});
    defer live.close(io);
    // A client's shared lock fails while fx runs.
    try std.testing.expect(!(try live.tryLock(io, .shared)));

    endCommandAndUnfollow(registration);
    ended = true;
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, live_path, .{}));
}

fn stepsNow() u64 {
    const io = io_mod.getIo();
    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    return bridge.steps;
}

fn waitForWaitingFollows(want: u32) !void {
    try waitOnBridge(want, struct {
        fn done(context: u32) bool {
            return bridge.waiting_follows >= context;
        }
    }.done);
}

test "a start tries TMPDIR, then XDG_RUNTIME_DIR, then /tmp, each once and each short enough for a socket" {
    var out: [3][]const u8 = undefined;
    var count = baseCandidatesFrom("/var/tmp/", "/run/user/1000", &out);
    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expectEqualStrings("/var/tmp", out[0]);
    try std.testing.expectEqualStrings("/run/user/1000", out[1]);
    try std.testing.expectEqualStrings("/tmp", out[2]);

    count = baseCandidatesFrom(null, null, &out);
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqualStrings("/tmp", out[0]);

    // macOS's own temporary folder fits, with this user's folder in it.
    const mac_tmp = "/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/T";
    count = baseCandidatesFrom(mac_tmp, null, &out);
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqualStrings(mac_tmp, out[0]);

    // Too long for a socket path, or not absolute: left out.
    const long = "/tmp/a-folder-name-that-is-far-too-long-to-hold-a-unix-socket-path-on-macos-at-all";
    count = baseCandidatesFrom(long, "relative/dir", &out);
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqualStrings("/tmp", out[0]);
}

test "fork(byok): a bridge folder sits in this user's own private folder, which no one else can take" {
    if (comptime !supported or sock.is_windows) return error.SkipZigTest;
    const io = std.testing.io;
    var suffix: [4]u8 = undefined;
    io.random(&suffix);
    var base_buffer: [64]u8 = undefined;
    const base = try fmt_rt.bufPrint(&base_buffer, "/tmp/fxuf-{x}", .{suffix});
    try std.Io.Dir.cwd().createDir(io, base, .fromMode(0o700));
    defer std.Io.Dir.cwd().deleteTree(io, base) catch {};

    var first_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const first = try userFolder(io, &first_buffer, base);
    var plain_buffer: [96]u8 = undefined;
    try std.testing.expectEqualStrings(try fmt_rt.bufPrint(&plain_buffer, "{s}/fx-{d}", .{ base, sweep.myUid() }), first);
    var again_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    try std.testing.expectEqualStrings(first, try userFolder(io, &again_buffer, base));

    // A folder at that name others may use (as one another user made would
    // be) is passed over for one of this user's own, found again later.
    {
        var plain = try std.Io.Dir.cwd().openDir(io, first, .{ .iterate = true });
        defer plain.close(io);
        try plain.setPermissions(io, .fromMode(0o755));
    }
    var other_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const other = try userFolder(io, &other_buffer, base);
    try std.testing.expect(!std.mem.eql(u8, first, other));
    try std.testing.expect(std.mem.startsWith(u8, other, first));
    {
        var folder = try std.Io.Dir.cwd().openDir(io, other, .{ .follow_symlinks = false });
        defer folder.close(io);
        try std.testing.expect(sweep.ownPrivate(folder.handle));
    }
    var found_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    try std.testing.expectEqualStrings(other, try userFolder(io, &found_buffer, base));
}

test "a Windows start tries TEMP, then TMP, each once and each absolute" {
    var out: [3][]const u8 = undefined;
    var count = baseCandidatesWindows("C:\\Users\\a\\AppData\\Local\\Temp\\", "c:\\users\\a\\appdata\\local\\temp", &out);
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqualStrings("C:\\Users\\a\\AppData\\Local\\Temp", out[0]);
    count = baseCandidatesWindows("relative", "D:/tmp/", &out);
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqualStrings("D:/tmp", out[0]);
    try std.testing.expectEqual(@as(usize, 0), baseCandidatesWindows(null, null, &out));
}

test "the fxtool probe runs the helper the start wrote, and fails on a file that cannot run" {
    // Windows runs any file named .exe that it can read, so it has no noexec to stand in for.
    if (comptime !supported or sock.is_windows) return error.SkipZigTest;
    if (!helper.available()) return error.SkipZigTest;
    const io = std.testing.io;
    var suffix: [4]u8 = undefined;
    io.random(&suffix);
    var dir_buffer: [64]u8 = undefined;
    const dir = try fmt_rt.bufPrint(&dir_buffer, "/tmp/fxpr-{x}", .{suffix});
    try std.Io.Dir.cwd().createDir(io, dir, .fromMode(0o700));
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};
    var folder_buffer: [80]u8 = undefined;
    const folder = try fmt_rt.bufPrint(&folder_buffer, "{s}/bin", .{dir});
    var path_buffer: [96]u8 = undefined;
    const path = try fmt_rt.bufPrint(&path_buffer, "{s}/fxtool", .{folder});
    try writeHelper(io, folder, path);
    try std.testing.expect(try helperRuns(io, path));
    // The same bytes without the right to run them stand for a noexec mount.
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    try file.setPermissions(io, .fromMode(0o600));
    file.close(io);
    try std.testing.expect(!try helperRuns(io, path));
}

test "starts share one fxtool folder per build, which is rewritten when changed and refused when others may write it" {
    // Windows keeps fxtool in each bridge's own folder (`helperFor`).
    if (comptime !supported or sock.is_windows) return error.SkipZigTest;
    if (!helper.available()) return error.SkipZigTest;
    const io = std.testing.io;
    var suffix: [4]u8 = undefined;
    io.random(&suffix);
    var root_buffer: [64]u8 = undefined;
    const root = try fmt_rt.bufPrint(&root_buffer, "/tmp/fxsh-{x}", .{suffix});
    try std.Io.Dir.cwd().createDir(io, root, .fromMode(0o700));
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    bridge.mutex.lockUncancelable(io);
    defer bridge.mutex.unlock(io);
    // The process's remembered folder comes back after, so later tests do
    // not start from this test's removed one.
    const remembered = bridge.shared_helper;
    bridge.shared_helper = null;
    defer {
        if (bridge.shared_helper) |made| {
            gpa.free(made.dir);
            gpa.free(made.path);
        }
        bridge.shared_helper = remembered;
    }
    const first = try sharedHelperIn(io, root);
    defer first.release(io);
    try std.testing.expect(!first.owned);
    try std.testing.expect(std.mem.startsWith(u8, first.dir, root));
    try std.testing.expect(std.mem.startsWith(u8, std.Io.Dir.path.basename(first.dir), shared_helper_prefix));
    const second = try sharedHelperIn(io, root);
    defer second.release(io);
    try std.testing.expectEqualStrings(first.path, second.path);
    try std.testing.expect(sharedHelperIntact(io, first.dir, true));

    // Another build's folder no fx started from lately goes; one others may
    // write is left alone, and so is this build's.
    var root_dir = try std.Io.Dir.cwd().openDir(io, root, .{});
    defer root_dir.close(io);
    const old_name = shared_helper_prefix ++ "0000000000000000";
    const foreign_name = shared_helper_prefix ++ "1111111111111111";
    try root_dir.createDir(io, old_name, .fromMode(0o700));
    try root_dir.writeFile(io, .{ .sub_path = old_name ++ "/" ++ helper_name, .data = "old" });
    try root_dir.writeFile(io, .{ .sub_path = old_name ++ "/" ++ helper_name ++ ".0011223344556677.new", .data = "cut short" });
    try root_dir.createDir(io, foreign_name, .fromMode(0o755));
    {
        // Under a umask of 077 the folder is made private, which prune removes.
        var foreign = try root_dir.openDir(io, foreign_name, .{ .iterate = true });
        defer foreign.close(io);
        try foreign.setPermissions(io, .fromMode(0o755));
    }
    pruneSharedHelpers(io, root, std.Io.Dir.path.basename(first.dir), 0);
    try std.testing.expectError(error.FileNotFound, root_dir.access(io, old_name, .{}));
    try root_dir.access(io, foreign_name, .{});
    try std.testing.expect(sharedHelperIntact(io, first.dir, true));
    // Folders used within the limit stay.
    try root_dir.createDir(io, old_name, .fromMode(0o700));
    pruneSharedHelpers(io, root, std.Io.Dir.path.basename(first.dir), shared_helper_unused_ms);
    try root_dir.access(io, old_name, .{});

    // Other bytes at its name are replaced by this build's helper.
    {
        const file = try std.Io.Dir.cwd().createFile(io, first.path, .{ .truncate = true, .permissions = .fromMode(0o700) });
        defer file.close(io);
        try file.writeStreamingAll(io, "#!/bin/sh\n");
    }
    const mended = try sharedHelperIn(io, root);
    defer mended.release(io);
    try std.testing.expectEqualStrings(first.path, mended.path);
    try std.testing.expect(sharedHelperIntact(io, first.dir, true));

    // A folder that holds anything else a command would find on PATH is
    // refused.
    var stray_buffer: [256]u8 = undefined;
    const stray = try fmt_rt.bufPrint(&stray_buffer, "{s}/git", .{first.dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = stray, .data = "#!/bin/sh\n" });
    try std.testing.expect(!sharedHelperIntact(io, first.dir, false));
    try std.testing.expectError(error.SharedHelperNotPrivate, sharedHelperIn(io, root));
    try std.Io.Dir.cwd().deleteFile(io, stray);

    // A folder others may write is refused, and so is a root others may write.
    {
        var folder = try std.Io.Dir.cwd().openDir(io, first.dir, .{ .iterate = true });
        defer folder.close(io);
        try folder.setPermissions(io, .fromMode(0o770));
    }
    try std.testing.expectError(error.SharedHelperNotPrivate, sharedHelperIn(io, root));
    {
        var folder = try std.Io.Dir.cwd().openDir(io, first.dir, .{ .iterate = true });
        defer folder.close(io);
        try folder.setPermissions(io, .fromMode(0o700));
    }
    {
        var folder = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
        defer folder.close(io);
        try folder.setPermissions(io, .fromMode(0o755));
    }
    try std.testing.expectError(error.SharedHelperNotPrivate, sharedHelperIn(io, root));
}

test "fork(byok): an embedded runtime keeps the shared fxtool in the host user's cache folder, not in its own home" {
    // Windows keeps fxtool in each bridge's own folder (`helperFor`).
    if (comptime !supported or sock.is_windows) return error.SkipZigTest;
    const environment_scope = @import("../shared/environment_scope.zig");
    const io = std.testing.io;
    var suffix: [4]u8 = undefined;
    io.random(&suffix);
    var base_buffer: [64]u8 = undefined;
    const base = try fmt_rt.bufPrint(&base_buffer, "/tmp/fxch-{x}", .{suffix});
    try std.Io.Dir.cwd().createDir(io, base, .fromMode(0o700));
    // A folder left behind in /tmp fails no test.
    defer std.Io.Dir.cwd().deleteTree(io, base) catch {};
    var host_buffer: [80]u8 = undefined;
    const host_home = try fmt_rt.bufPrint(&host_buffer, "{s}/host", .{base});
    var state_buffer: [80]u8 = undefined;
    const state_home = try fmt_rt.bufPrint(&state_buffer, "{s}/state", .{base});

    const environment = try environment_scope.createSplitForTest(std.testing.allocator, &.{.{ "HOME", host_home }}, &.{.{ "HOME", state_home }});
    defer environment.release();
    const guard = environment_scope.enter(environment);
    defer guard.leave();
    const root = (try cacheRoot(io)).?;
    defer gpa.free(root);
    const below = if (comptime builtin.target.os.tag.isDarwin()) "Library/Caches" else ".cache";
    var expected_buffer: [128]u8 = undefined;
    try std.testing.expectEqualStrings(try fmt_rt.bufPrint(&expected_buffer, "{s}/{s}/fx", .{ host_home, below }), root);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, state_home, .{}));
}

test "a registered command gets fxtool's absolute path and its token" {
    if (comptime !supported) return error.SkipZigTest;
    var tool: FakeTool = .{};
    const registration = try register(tool.agentCapability(), null, "", .{});
    defer endCommandAndUnfollow(registration);
    const variables = registration.environment();
    try std.testing.expectEqual(@as(usize, 3), variables.len);
    try std.testing.expectEqualStrings(wire.bin_env, variables[2].name);
    try std.testing.expect(std.mem.startsWith(u8, variables[2].value, registration.helperDir()));
    try std.testing.expect(std.mem.endsWith(u8, variables[2].value, sep ++ helper_name));
    try std.testing.expect(usable());
}
