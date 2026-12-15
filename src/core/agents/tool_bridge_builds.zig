//! fork(byok): the terminal app's side of an agent's `fxtool` capability
//! (`src/core/tool_bridge/capability.zig`), ported from upstream's
//! `mcp_call_agent.zig`. A command's call can come at any moment, on a bridge
//! thread, but the agent's state belongs to the app's thread, which can change
//! or free it between turns, such as on a model switch. So a bridge thread asks
//! here for the tool context of one request, and the app builds it on its own
//! thread, in the request's memory, at its next pass
//! (`src/core/app/app_agent_runtime.zig` `serviceToolBridgeBuilds`).
const std = @import("std");
const io_mod = @import("../shared/io.zig");
const tool_bridge = @import("../tool_bridge/tool_bridge.zig");
const capability_mod = tool_bridge.capability;
const bridge_mod = tool_bridge.bridge;

const Allocator = std.mem.Allocator;

/// Wakes the app's loop from any thread, so a build waits for one pass of the
/// loop and not for its idle poll. Set once by the app.
var wake_loop: std.atomic.Value(?*const fn () void) = .init(null);

pub fn setWake(wake: *const fn () void) void {
    wake_loop.store(wake, .release);
}

/// One request's tool context, built by the app's thread.
pub const Build = struct {
    /// The request's memory, where the app builds the context.
    arena: Allocator,
    /// What the app built, typed by its builder, or why it could not.
    result: ?*const anyopaque = null,
    failure: ?anyerror = null,
    done: bool = false,
    next: ?*Build = null,
    /// The bridge agent id the request came with (`Opening.agent_id`): the
    /// chat whose command asks. Set by `request`.
    agent_id: u32 = 0,
};

pub const ToolBridgeBuilds = struct {
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    /// From `capability_mod.nextAgentId`, given on first use.
    id: u32 = 0,
    /// Builds the app has not taken yet, oldest first.
    pending: ?*Build = null,
    /// The agent ended: no build waits, and none starts.
    ended: bool = false,

    /// This agent's id in the bridge, the same for its chat's whole life: a
    /// new chat of the agent gets a new one (`endChat`).
    pub fn agentId(self: *ToolBridgeBuilds) u32 {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.id == 0) self.id = capability_mod.nextAgentId();
        return self.id;
    }

    /// On a bridge thread: queues `build` for the app's thread and waits until
    /// it is built, or until the agent or the chat of `agent_id` ends. A
    /// command of a chat that ended (`endChat`) is refused, so it never acts
    /// with a later chat's approvals or asks there.
    pub fn request(self: *ToolBridgeBuilds, build: *Build, agent_id: u32) error{AgentEnded}!void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.ended or agent_id != self.id) return error.AgentEnded;
        build.agent_id = agent_id;
        build.next = null;
        if (self.pending) |first| {
            var last = first;
            while (last.next) |next| last = next;
            last.next = build;
        } else self.pending = build;
        if (wake_loop.load(.acquire)) |wake| wake();
        // The app's thread takes and finishes a build in one pass, and ends a
        // chat or the agent only between passes, so a build left here was
        // never taken.
        while (!build.done and !self.ended and self.id == agent_id) self.changed.waitUncancelable(io, &self.mutex);
        if (!build.done) {
            self.removeLocked(build);
            return error.AgentEnded;
        }
    }

    /// Whether a build waits for the app's thread. The app visits a hidden
    /// agent with no other work for it, so its commands' calls never wait for
    /// the agent's next turn.
    pub fn hasPending(self: *ToolBridgeBuilds) bool {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.pending != null;
    }

    /// On the app's thread: takes the builds that wait, oldest first. The app
    /// builds each, then calls `finish` on it.
    pub fn take(self: *ToolBridgeBuilds) ?*Build {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const first = self.pending orelse return null;
        self.pending = null;
        return first;
    }

    /// On the app's thread: hands `build` back to the bridge thread that waits
    /// for it. The caller reads its `next` first, since the waiter may free it.
    pub fn finish(self: *ToolBridgeBuilds, build: *Build) void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        build.done = true;
        self.changed.broadcast(io);
    }

    /// At the agent's end, after its worker was told to stop and before its
    /// commands stop: every build that waits, and every later one, fails, so
    /// a request's check never waits on an app thread that is closing the
    /// agent. Then its commands' requests are let go and their checks stop,
    /// and this returns once none uses the agent, whose state the caller
    /// frees next (`bridge.agentEnded`).
    pub fn end(self: *ToolBridgeBuilds) void {
        const io = io_mod.getIo();
        const id = blk: {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.ended = true;
            self.changed.broadcast(io);
            break :blk self.id;
        };
        if (comptime bridge_mod.supported) if (id != 0) bridge_mod.agentEnded(id);
    }

    /// fork(byok): on the app's thread, when the agent's chat ends while the
    /// agent goes on, as at `/new`, `/clear`, or a resume. The commands the
    /// old chat started may still run, so its bridge agent id ends: a build
    /// that waits, and every later request of those commands, fails with
    /// `error.AgentEnded`, a question of theirs on `worker` is denied
    /// (`retireAnyTimeAskers`), and the bridge lets their requests go
    /// (`bridge.agentEnded`), which this waits for. The next chat's commands
    /// get a new id at their first use.
    pub fn endChat(self: *ToolBridgeBuilds, worker: anytype) void {
        const io = io_mod.getIo();
        const id = blk: {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            const old = self.id;
            self.id = 0;
            self.changed.broadcast(io);
            break :blk old;
        };
        if (id == 0) return;
        if (comptime @hasDecl(@TypeOf(worker.*), "retireAnyTimeAskers")) worker.retireAnyTimeAskers(id);
        if (comptime bridge_mod.supported) bridge_mod.agentEnded(id);
    }

    /// fork(byok): runs `retain` while the chat of `agent_id` is the agent's
    /// current one, holding the lock so `endChat` waits for it. Returns
    /// false, and runs nothing, for a chat that ended: an approval given for
    /// an ended chat's command is not the new chat's.
    pub fn retainForChat(self: *ToolBridgeBuilds, agent_id: u32, context: anytype, comptime retain: fn (@TypeOf(context)) anyerror!void) anyerror!bool {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.ended or agent_id != self.id) return false;
        try retain(context);
        return true;
    }

    fn removeLocked(self: *ToolBridgeBuilds, build: *Build) void {
        var link = &self.pending;
        while (link.*) |item| {
            if (item == build) {
                link.* = item.next;
                return;
            }
            link = &item.next;
        }
    }
};

/// Set when a build is queued: the app's wake, as a test sees it.
const TestWake = struct {
    var queued: std.Io.Event = .unset;

    fn signal() void {
        queued.set(io_mod.getIo());
    }
};

test "fork(byok): a build waits for the app's thread, and the agent's end fails it and every later one" {
    const io = io_mod.getIo();
    var agent: ToolBridgeBuilds = .{};
    try std.testing.expect(agent.agentId() != 0);
    try std.testing.expectEqual(agent.agentId(), agent.agentId());
    const previous_wake = wake_loop.load(.acquire);
    setWake(TestWake.signal);
    defer wake_loop.store(previous_wake, .release);

    const Requester = struct {
        fn run(target: *ToolBridgeBuilds, build: *Build, outcome: *?error{AgentEnded}) void {
            target.request(build, target.agentId()) catch |err| {
                outcome.* = err;
                return;
            };
        }
    };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var built: u32 = 7;
    var first: Build = .{ .arena = arena_state.allocator() };
    var first_outcome: ?error{AgentEnded} = null;
    TestWake.queued.reset();
    try std.testing.expect(!agent.hasPending());
    const thread = try std.Thread.spawn(.{}, Requester.run, .{ &agent, &first, &first_outcome });
    TestWake.queued.waitUncancelable(io);
    // The app sees it waits, so it visits the agent even when it is hidden
    // and has no other work.
    try std.testing.expect(agent.hasPending());
    const taken = agent.take();
    try std.testing.expect(!agent.hasPending());
    try std.testing.expectEqual(@as(?*Build, &first), taken);
    first.result = &built;
    agent.finish(&first);
    thread.join();
    try std.testing.expectEqual(@as(?error{AgentEnded}, null), first_outcome);
    try std.testing.expectEqual(@as(u32, 7), @as(*const u32, @ptrCast(@alignCast(first.result.?))).*);

    var second: Build = .{ .arena = arena_state.allocator() };
    var second_outcome: ?error{AgentEnded} = null;
    TestWake.queued.reset();
    const waiting = try std.Thread.spawn(.{}, Requester.run, .{ &agent, &second, &second_outcome });
    TestWake.queued.waitUncancelable(io);
    agent.end();
    waiting.join();
    try std.testing.expectEqual(@as(?error{AgentEnded}, error.AgentEnded), second_outcome);
    try std.testing.expectEqual(@as(?*Build, null), agent.take());
    var late: Build = .{ .arena = arena_state.allocator() };
    try std.testing.expectError(error.AgentEnded, agent.request(&late, agent.agentId()));
}

test "fork(byok): a chat's end refuses its commands' builds and approvals, and the next chat gets a new id" {
    const io = io_mod.getIo();
    var agent: ToolBridgeBuilds = .{};
    const old_id = agent.agentId();
    const previous_wake = wake_loop.load(.acquire);
    setWake(TestWake.signal);
    defer wake_loop.store(previous_wake, .release);

    const Requester = struct {
        fn run(target: *ToolBridgeBuilds, build: *Build, id: u32, outcome: *?error{AgentEnded}) void {
            target.request(build, id) catch |err| {
                outcome.* = err;
            };
        }
    };
    const Worker = struct {
        retired: u32 = 0,
        pub fn retireAnyTimeAskers(self: *@This(), through: u32) void {
            self.retired = through;
        }
    };
    const Kept = struct {
        count: usize = 0,
        fn add(self: *@This()) anyerror!void {
            self.count += 1;
        }
    };
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var waiting: Build = .{ .arena = arena_state.allocator() };
    var outcome: ?error{AgentEnded} = null;
    TestWake.queued.reset();
    const thread = try std.Thread.spawn(.{}, Requester.run, .{ &agent, &waiting, old_id, &outcome });
    TestWake.queued.waitUncancelable(io);

    var worker: Worker = .{};
    agent.endChat(&worker);
    thread.join();
    try std.testing.expectEqual(@as(?error{AgentEnded}, error.AgentEnded), outcome);
    try std.testing.expectEqual(old_id, worker.retired);
    try std.testing.expect(!agent.hasPending());

    // The old chat's later requests and approvals are refused; the next
    // chat's get through.
    var late: Build = .{ .arena = arena_state.allocator() };
    try std.testing.expectError(error.AgentEnded, agent.request(&late, old_id));
    var kept: Kept = .{};
    try std.testing.expect(!try agent.retainForChat(old_id, &kept, Kept.add));
    const new_id = agent.agentId();
    try std.testing.expect(new_id != old_id);
    try std.testing.expect(try agent.retainForChat(new_id, &kept, Kept.add));
    try std.testing.expectEqual(@as(usize, 1), kept.count);
}
