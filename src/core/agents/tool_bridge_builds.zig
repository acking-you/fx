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

    /// This agent's id in the bridge, the same for its whole life.
    pub fn agentId(self: *ToolBridgeBuilds) u32 {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.id == 0) self.id = capability_mod.nextAgentId();
        return self.id;
    }

    /// On a bridge thread: queues `build` for the app's thread and waits until
    /// it is built, or until the agent ends.
    pub fn request(self: *ToolBridgeBuilds, build: *Build) error{AgentEnded}!void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.ended) return error.AgentEnded;
        build.next = null;
        if (self.pending) |first| {
            var last = first;
            while (last.next) |next| last = next;
            last.next = build;
        } else self.pending = build;
        if (wake_loop.load(.acquire)) |wake| wake();
        while (!build.done and !self.ended) self.changed.waitUncancelable(io, &self.mutex);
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
            target.request(build) catch |err| {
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
    try std.testing.expectError(error.AgentEnded, agent.request(&late));
}
