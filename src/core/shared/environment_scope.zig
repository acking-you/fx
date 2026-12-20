//! Immutable, reference-counted environment snapshots for embedded runtimes.
//! Each worker inherits its parent's snapshot without changing the process
//! environment. The ordinary CLI path has no snapshot and no extra allocation.
const std = @import("std");
const builtin = @import("builtin");

/// Cross-thread envelopes use the C allocator where libc is linked.
const envelope_allocator = if (builtin.link_libc) std.heap.c_allocator else std.heap.page_allocator;

threadlocal var active: ?*Environment = null;
var original_vtable: *const std.Io.VTable = undefined;
var scoped_vtable: std.Io.VTable = undefined;
var installed = false;

/// Install once before embedded workers start. Default child processes inherit
/// the calling instance's environment; explicit child environments still win.
/// Tasks started with `async`, `concurrent`, or a group run in the starting
/// thread's environment too, though the pool's threads have none of their own.
pub fn wrapIo(io: std.Io) std.Io {
    if (installed) {
        // Every wrapped Io shares one table, so it must wrap the same one.
        std.debug.assert(original_vtable == io.vtable);
        return .{ .userdata = io.userdata, .vtable = &scoped_vtable };
    }
    installed = true;
    original_vtable = io.vtable;
    scoped_vtable = io.vtable.*;
    scoped_vtable.processSpawn = spawnProcess;
    scoped_vtable.async = scopedAsync;
    scoped_vtable.concurrent = scopedConcurrent;
    scoped_vtable.groupAsync = scopedGroupAsync;
    scoped_vtable.groupConcurrent = scopedGroupConcurrent;
    return .{ .userdata = io.userdata, .vtable = &scoped_vtable };
}

fn scopedOptions(options: std.process.SpawnOptions) std.process.SpawnOptions {
    var scoped = options;
    if (scoped.environ_map == null) scoped.environ_map = current();
    return scoped;
}

fn spawnProcess(userdata: ?*anyopaque, options: std.process.SpawnOptions) std.process.SpawnError!std.process.Child {
    return original_vtable.processSpawn(userdata, scopedOptions(options));
}

/// A task's context, behind the environment it runs in and its own start.
const TaskHeader = struct {
    environment: *Environment,
    start: *const anyopaque,
    context_offset: usize,

    fn context(self: *const TaskHeader) *const anyopaque {
        return @ptrFromInt(@intFromPtr(self) + self.context_offset);
    }
};

/// The context an Io implementation copies for a scoped task: a header that
/// holds a reference to `environment`, then the task's own context. The Io
/// copies it before the call returns, so the caller frees it after the call.
const PackedContext = struct {
    bytes: []u8,
    alignment: std.mem.Alignment,

    fn init(environment: *Environment, start: *const anyopaque, context: []const u8, context_alignment: std.mem.Alignment) ?PackedContext {
        const alignment = context_alignment.max(.of(TaskHeader));
        const offset = context_alignment.forward(@sizeOf(TaskHeader));
        const len = offset + context.len;
        const ptr = envelope_allocator.rawAlloc(len, alignment, @returnAddress()) orelse return null;
        const header: *TaskHeader = @ptrCast(@alignCast(ptr));
        header.* = .{ .environment = environment, .start = start, .context_offset = offset };
        @memcpy(ptr[offset..len], context);
        environment.retain();
        return .{ .bytes = ptr[0..len], .alignment = alignment };
    }

    fn deinit(self: PackedContext) void {
        envelope_allocator.rawFree(self.bytes, self.alignment, @returnAddress());
    }

    /// For a task its Io never started: the reference the task would release.
    fn releaseUnstarted(self: PackedContext) void {
        const header: *const TaskHeader = @ptrCast(@alignCast(self.bytes.ptr));
        header.environment.release();
    }
};

const ResultStart = *const fn (context: *const anyopaque, result: *anyopaque) void;
const GroupStart = *const fn (context: *const anyopaque) void;

fn runResultTask(context: *const anyopaque, result: *anyopaque) void {
    const header: *const TaskHeader = @ptrCast(@alignCast(context));
    defer header.environment.release();
    const guard = enter(header.environment);
    defer guard.leave();
    const start: ResultStart = @ptrCast(@alignCast(header.start));
    start(header.context(), result);
}

fn runGroupTask(context: *const anyopaque) void {
    const header: *const TaskHeader = @ptrCast(@alignCast(context));
    defer header.environment.release();
    const guard = enter(header.environment);
    defer guard.leave();
    const start: GroupStart = @ptrCast(@alignCast(header.start));
    start(header.context());
}

fn scopedAsync(
    userdata: ?*anyopaque,
    result: []u8,
    result_alignment: std.mem.Alignment,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: ResultStart,
) ?*std.Io.AnyFuture {
    const environment = active orelse return original_vtable.async(userdata, result, result_alignment, context, context_alignment, start);
    // fork(byok): without room for the envelope the task runs here, at once,
    // on this thread, which is inside the scope; it never runs unscoped.
    // `async` returning null means the result is already written.
    const envelope = PackedContext.init(environment, start, context, context_alignment) orelse {
        start(context.ptr, result.ptr);
        return null;
    };
    defer envelope.deinit();
    return original_vtable.async(userdata, result, result_alignment, envelope.bytes, envelope.alignment, runResultTask);
}

fn scopedConcurrent(
    userdata: ?*anyopaque,
    result_len: usize,
    result_alignment: std.mem.Alignment,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: ResultStart,
) std.Io.ConcurrentError!*std.Io.AnyFuture {
    const environment = active orelse return original_vtable.concurrent(userdata, result_len, result_alignment, context, context_alignment, start);
    const envelope = PackedContext.init(environment, start, context, context_alignment) orelse
        return error.ConcurrencyUnavailable;
    defer envelope.deinit();
    return original_vtable.concurrent(userdata, result_len, result_alignment, envelope.bytes, envelope.alignment, runResultTask) catch |err| {
        envelope.releaseUnstarted();
        return err;
    };
}

fn scopedGroupAsync(
    userdata: ?*anyopaque,
    group: *std.Io.Group,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: GroupStart,
) void {
    const environment = active orelse return original_vtable.groupAsync(userdata, group, context, context_alignment, start);
    // fork(byok): as in `scopedAsync`, a task the scope can't wrap runs here,
    // inside the scope, as std's `noGroupAsync` runs one.
    const envelope = PackedContext.init(environment, start, context, context_alignment) orelse
        return start(context.ptr);
    defer envelope.deinit();
    original_vtable.groupAsync(userdata, group, envelope.bytes, envelope.alignment, runGroupTask);
}

fn scopedGroupConcurrent(
    userdata: ?*anyopaque,
    group: *std.Io.Group,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: GroupStart,
) std.Io.ConcurrentError!void {
    const environment = active orelse return original_vtable.groupConcurrent(userdata, group, context, context_alignment, start);
    const envelope = PackedContext.init(environment, start, context, context_alignment) orelse
        return error.ConcurrencyUnavailable;
    defer envelope.deinit();
    original_vtable.groupConcurrent(userdata, group, envelope.bytes, envelope.alignment, runGroupTask) catch |err| {
        envelope.releaseUnstarted();
        return err;
    };
}

pub const Environment = struct {
    alloc: std.mem.Allocator,
    /// What a default child process inherits, and what fx reads for every
    /// name `own` lacks.
    values: std.process.Environ.Map,
    /// fork(byok): what only this instance's fx reads, looked up before
    /// `values` and never given to a child. Null for a one-map scope.
    own: ?std.process.Environ.Map = null,
    references: std.atomic.Value(usize) = .init(1),

    /// Takes ownership of `values` on success. The caller retains the initial
    /// reference and must release it after leaving its environment scope.
    pub fn create(alloc: std.mem.Allocator, values: std.process.Environ.Map) !*Environment {
        const self = try alloc.create(Environment);
        self.* = .{ .alloc = alloc, .values = values };
        return self;
    }

    /// fork(byok): as `create`, with values of fx's own that no child gets.
    /// Takes ownership of both maps on success.
    pub fn createSplit(alloc: std.mem.Allocator, values: std.process.Environ.Map, own: std.process.Environ.Map) !*Environment {
        const self = try alloc.create(Environment);
        self.* = .{ .alloc = alloc, .values = values, .own = own };
        return self;
    }

    pub fn release(self: *Environment) void {
        if (self.references.fetchSub(1, .acq_rel) != 1) return;
        wipe(&self.values);
        if (self.own) |*own| wipe(own);
        self.alloc.destroy(self);
    }

    fn retain(self: *Environment) void {
        _ = self.references.fetchAdd(1, .monotonic);
    }
};

/// Zeroes the values of `map`, then frees it.
fn wipe(map: *std.process.Environ.Map) void {
    var iterator = map.iterator();
    // Environ.Map owns duplicated strings, exposed through const slices.
    while (iterator.next()) |entry| std.crypto.secureZero(u8, @constCast(entry.value_ptr.*));
    map.deinit();
}

pub const Guard = struct {
    previous: ?*Environment,

    pub fn leave(self: Guard) void {
        active = self.previous;
    }
};

/// Borrows a reference held by the caller until `Guard.leave()`.
pub fn enter(environment: *Environment) Guard {
    const guard = Guard{ .previous = active };
    active = environment;
    return guard;
}

/// The active scope's inherited map: what a child process gets.
pub fn current() ?*const std.process.Environ.Map {
    return if (active) |environment| &environment.values else null;
}

/// fork(byok): the active scope's own map, which no child gets. Null outside
/// a scope and in a one-map scope.
pub fn currentOwn() ?*const std.process.Environ.Map {
    const environment = active orelse return null;
    return if (environment.own) |*own| own else null;
}

/// Test-only: a split scope whose inherited and own maps hold these name and
/// value pairs. The caller releases it.
pub fn createSplitForTest(
    alloc: std.mem.Allocator,
    inherited: []const [2][]const u8,
    own: []const [2][]const u8,
) !*Environment {
    if (comptime !builtin.is_test) @compileError("createSplitForTest is test-only");
    var maps: [2]std.process.Environ.Map = .{ .init(alloc), .init(alloc) };
    errdefer for (&maps) |*map| map.deinit();
    for (inherited) |pair| try maps[0].put(pair[0], pair[1]);
    for (own) |pair| try maps[1].put(pair[0], pair[1]);
    return Environment.createSplit(alloc, maps[0], maps[1]);
}

/// Cross-thread envelopes use the C allocator, like owned worker events. The
/// environment's own reference keeps its map alive even for detached workers.
pub fn spawn(config: std.Thread.SpawnConfig, comptime function: anytype, args: anytype) std.Thread.SpawnError!std.Thread {
    const environment = active orelse return std.Thread.spawn(config, function, args);
    const Payload = struct {
        environment: *Environment,
        args: @TypeOf(args),

        fn run(self: *@This()) @typeInfo(@TypeOf(function)).@"fn".return_type.? {
            defer envelope_allocator.destroy(self);
            defer self.environment.release();
            const guard = enter(self.environment);
            defer guard.leave();
            return @call(.auto, function, self.args);
        }
    };
    const payload = try envelope_allocator.create(Payload);
    errdefer envelope_allocator.destroy(payload);
    environment.retain();
    errdefer environment.release();
    payload.* = .{ .environment = environment, .args = args };
    return std.Thread.spawn(config, Payload.run, .{payload});
}

test "embedded environment is inherited by nested workers and restores its caller" {
    const alloc = std.testing.allocator;
    var values = std.process.Environ.Map.init(alloc);
    try values.put("FX_SCOPE_TEST", "instance-a");
    const environment = try Environment.create(alloc, values);
    defer environment.release();
    const guard = enter(environment);
    const Worker = struct {
        fn run(result: *bool) void {
            result.* = std.mem.eql(u8, current().?.get("FX_SCOPE_TEST").?, "instance-a");
        }

        fn parent(result: *bool) void {
            const child = spawn(.{}, run, .{result}) catch return;
            child.join();
        }
    };
    var observed = false;
    const worker = try spawn(.{}, Worker.parent, .{&observed});
    guard.leave();
    worker.join();
    try std.testing.expect(current() == null);
    try std.testing.expect(observed);
}

test "fork(byok): a child takes the inherited map, and a worker inherits both" {
    const alloc = std.testing.allocator;
    const environment = try createSplitForTest(alloc, &.{.{ "HOME", "/Users/example" }}, &.{.{ "HOME", "/state/a" }});
    defer environment.release();
    const Worker = struct {
        fn run(result: *bool) void {
            const inherited = current() orelse return;
            const own = currentOwn() orelse return;
            result.* = std.mem.eql(u8, inherited.get("HOME") orelse return, "/Users/example") and
                std.mem.eql(u8, own.get("HOME") orelse return, "/state/a");
        }

        fn parent(result: *bool) void {
            const child = spawn(.{}, run, .{result}) catch return;
            child.join();
        }
    };
    var observed = false;
    {
        const guard = enter(environment);
        defer guard.leave();
        const options = scopedOptions(.{ .argv = &.{"true"} });
        try std.testing.expect(options.environ_map.? == current().?);
        try std.testing.expectEqualStrings("/Users/example", options.environ_map.?.get("HOME").?);
        try std.testing.expectEqualStrings("/state/a", currentOwn().?.get("HOME").?);
        const worker = try spawn(.{}, Worker.parent, .{&observed});
        worker.join();
    }
    try std.testing.expect(observed);
    try std.testing.expect(current() == null);
    try std.testing.expect(currentOwn() == null);

    // A one-map scope has no values of fx's own.
    var values = std.process.Environ.Map.init(alloc);
    values.put("HOME", "/Users/example") catch |err| {
        values.deinit();
        return err;
    };
    const single = Environment.create(alloc, values) catch |err| {
        values.deinit();
        return err;
    };
    defer single.release();
    const guard = enter(single);
    defer guard.leave();
    try std.testing.expect(currentOwn() == null);
    try std.testing.expectEqualStrings("/Users/example", current().?.get("HOME").?);
}

test "tasks an embedded runtime starts run in its environment" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = wrapIo(threaded.io());
    var values = std.process.Environ.Map.init(alloc);
    try values.put("FX_SCOPE_TEST", "instance-b");
    const environment = try Environment.create(alloc, values);
    defer environment.release();
    const Task = struct {
        fn read(padding: [3]u64) bool {
            std.debug.assert(padding[2] == 7);
            const map = current() orelse return false;
            return std.mem.eql(u8, map.get("FX_SCOPE_TEST") orelse return false, "instance-b");
        }

        fn mark(seen: *std.atomic.Value(bool)) void {
            if (read(.{ 0, 0, 7 })) seen.store(true, .release);
        }
    };
    const guard = enter(environment);
    var concurrent = io.concurrent(Task.read, .{.{ 0, 0, 7 }}) catch |err| switch (err) {
        error.ConcurrencyUnavailable => {
            guard.leave();
            return error.SkipZigTest;
        },
    };
    var eager = io.async(Task.read, .{.{ 0, 0, 7 }});
    var seen: std.atomic.Value(bool) = .init(false);
    var group: std.Io.Group = .init;
    group.async(io, Task.mark, .{&seen});
    guard.leave();
    try std.testing.expect(concurrent.await(io));
    try std.testing.expect(eager.await(io));
    try group.await(io);
    try std.testing.expect(seen.load(.acquire));
    try std.testing.expect(current() == null);
}
