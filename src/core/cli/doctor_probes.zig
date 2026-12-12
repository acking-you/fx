//! fx doctor's network and process checks, under one deadline.
//!
//! The provider catalog request runs as a `std.Io` task and writes only its
//! own slot, then sets `done` with release. In a repository, `gh repo view
//! --json url` runs as a child in its own process group. One `std.Io` task
//! per child reaps it, and then kills whatever the child left in its group.
//!
//! `wait` stops and joins all of it before it returns. At the deadline, or
//! when an ending signal arrives, it notes which probes finished in time,
//! cancels the catalog request and awaits it, kills every child still running
//! together with every process it started (also those in groups of their
//! own), and joins
//! every waiter. The signal handler only records the signal; doctor's own
//! thread does the stopping and then ends by the signal. The caller reads
//! each result once, and a probe that finished after the deadline counts as
//! not finished (`tests/tla/doctor/Doctor.tla` NoTornReport,
//! NoChildAfterExit, NoTaskAfterReport, NoStartAfterSignalSeen, Reports).
//!
//! Probes are allocated with `std.heap.c_allocator` and left to the process
//! exit, which follows the report.
const std = @import("std");
const builtin = @import("builtin");
const doctor_areas = @import("doctor_areas.zig");
const model_catalog = @import("../gateway/model_catalog.zig");
const gateway_provider = @import("../gateway/gateway_provider.zig");
const credentials = @import("../auth/credentials.zig");
const model_provider = @import("../config/model_provider.zig");
const process_tree = @import("../execution/process_tree.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const fmt_rt = @import("../shared/fmt_rt.zig");
const io_mod = @import("../shared/io.zig");
const console_ctrl = @import("../shared/console_ctrl.zig");
const process_group = @import("../shared/process_group.zig");
const signal_disposition = @import("../shared/signal_disposition.zig");
const terminal_hangup = @import("../shared/terminal_hangup.zig");
const testing_close_hold = @import("../shared/testing_close_hold.zig");
const testing_pid = @import("../shared/testing_pid.zig");
const windows_process = @import("../shared/windows_process.zig");
const doctor_runtime = @import("doctor_runtime.zig");

const Allocator = std.mem.Allocator;
const is_windows = builtin.target.os.tag == .windows;
/// A check's process id. Windows: its process id, and the check runs in a
/// kill-on-close job object instead of a process group (`process_group`).
const Pid = if (is_windows) u32 else std.posix.pid_t;
const Check = doctor_runtime.Check;
const CheckStatus = doctor_runtime.CheckStatus;
const appendCheck = doctor_runtime.appendCheckOwnedFix;
const appendStaticFix = doctor_runtime.appendCheckOwnedStaticFix;

const default_deadline_ms: i64 = 5_000;
const max_test_deadline_ms: i64 = 60_000;
/// After the deadline kills the children still running, how long their
/// waiters get to reap them before `wait` cancels the ones still blocked.
const reap_grace_ms: i64 = 1_000;
/// How long the stops of the checks still running get, all together, to
/// land before doctor looks at what each one started.
const stop_land_ms: i64 = 100;
/// How often `wait` looks at the done flags and the stop signal.
const poll_ms: u64 = 5;
/// gh's exit code for a command that needs a sign-in (`gh help exit-codes`).
const gh_auth_required: u8 = 4;

/// The one deadline for every probe. `FX_TEST_DOCTOR_DEADLINE_MS` shortens it
/// for tests; 0 ends it at once, so a test sees every check the limit cuts.
pub fn deadlineMs() i64 {
    return parseDeadlineMs(io_mod.getenv("FX_TEST_DOCTOR_DEADLINE_MS"));
}

fn parseDeadlineMs(raw: ?[]const u8) i64 {
    const value = std.fmt.parseInt(i64, raw orelse return default_deadline_ms, 10) catch return default_deadline_ms;
    if (value < 0 or value > max_test_deadline_ms) return default_deadline_ms;
    return value;
}

pub const CatalogOutcome = union(enum) {
    loaded: struct {
        has_model: bool,
        refused_key: bool,
        /// Why only the public list loaded; null when the provider answered
        /// for the credential.
        public_only: ?credentials.CatalogPublicOnlyReason,
    },
    failed: model_catalog.FailureCategory,
};

pub const CatalogProbe = struct {
    provider: gateway_provider.CliModelCatalogProvider,
    access: credentials.CatalogAccess,
    endpoint: []const u8,
    model: []const u8,
    cancel: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Whether the request finished by the deadline, as `wait` saw it. A
    /// result that came later is dropped.
    in_time: bool = false,
    /// Why no task could run the request; the probe is then done at once.
    start_error: ?anyerror = null,
    outcome: CatalogOutcome = .{ .failed = .runtime },
    task: ?std.Io.Future(void) = null,

    fn run(self: *CatalogProbe) void {
        const result = self.provider.fetch(std.heap.c_allocator, .{
            .access = self.access,
            .endpoint = self.endpoint,
            .cancel_flag = &self.cancel,
        });
        self.outcome = switch (result) {
            .loaded => |loaded| .{ .loaded = .{
                .has_model = contains(loaded.ids.items, self.model),
                .refused_key = if (loaded.provenance.fallback_failure) |f| f.category == .authentication else false,
                .public_only = loaded.provenance.access.public_only_reason,
            } },
            .failure => |failed| .{ .failed = failed.failure.category },
        };
        self.done.store(true, .release);
    }

    /// Starts the request as a `std.Io` task, which `wait` awaits or
    /// cancels. `self` and everything it borrows must outlive `wait`.
    pub fn start(self: *CatalogProbe) void {
        self.task = io_mod.getIo().concurrent(run, .{self}) catch |err| {
            debug_trace.logf("doctor", "provider check could not start err={s}", .{@errorName(err)});
            self.start_error = err;
            self.done.store(true, .release);
            return;
        };
    }

    /// At the deadline: notes whether the request finished in time, and if
    /// not, cancels it. Either way, joins its task.
    fn finish(self: *CatalogProbe, io: std.Io) void {
        self.in_time = self.done.load(.acquire);
        var task = self.task orelse return;
        self.task = null;
        if (self.in_time) return task.await(io);
        // The fetch polls the flag; the Io cancel also ends a read or a
        // connect that is blocked.
        self.cancel.store(true, .release);
        task.cancel(io);
        debug_trace.logf("doctor", "provider check did not finish by the deadline; its late result is dropped", .{});
    }
};

fn contains(ids: []const []u8, model: []const u8) bool {
    for (ids) |id| if (std.mem.eql(u8, id, model)) return true;
    return false;
}

/// One child process, in its own process group, whose exit doctor reads
/// after reaping it.
pub const ProcessProbe = struct {
    name: []const u8,
    /// What `spawn` runs. `spawn` drops it once it has tried the start, so
    /// `argv` may point into a frame that ends after the start.
    argv: []const []const u8 = &.{},
    child: std.process.Child = undefined,
    /// The child's entry in the process door's list, which `spawn` sets
    /// once it starts.
    slot: process_group.Slot = undefined,
    /// Taken at spawn, before the waiter can reap the child. It is also the
    /// id of the child's process group.
    pid: Pid = 0,
    /// Windows: the job the check and everything it starts run in, which
    /// `stopTrees` and the waiter end. Left open to the process exit, like
    /// the probe itself, so neither can end a closed handle.
    job: if (is_windows) ?windows_process.Job else void = if (is_windows) null else {},
    spawn_error: ?anyerror = null,
    /// Killed at the deadline or at an ending signal, so it did not finish
    /// in time.
    stopped: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    term: ?std.process.Child.Term = null,
    /// The SIGSTOP `stopTrees` sent has landed. Doctor's own thread only.
    stop_landed: bool = false,
    /// When `spawn` started it, and, once `wait` has stopped it, how long it
    /// had run by then. Doctor's own thread only.
    started_at: i64 = 0,
    stopped_after_ms: i64 = 0,

    /// A check of `argv` that has not started. The caller adds it to the
    /// list `wait` stops before it spawns it.
    fn create(alloc: Allocator, name: []const u8, argv: []const []const u8) !*ProcessProbe {
        const probe = try alloc.create(ProcessProbe);
        probe.* = .{ .name = name, .argv = argv };
        return probe;
    }

    /// Spawns `argv` in a new process group, with `environ_map` or doctor's
    /// own environment, then reaps it in a task of `waiters`. Its stdout and
    /// stderr go nowhere and are never read. A spawn that fails, or a child
    /// no task can wait for, is done at once with `spawn_error` set.
    fn spawn(self: *ProcessProbe, waiters: *std.Io.Group, environ_map: ?*const std.process.Environ.Map) void {
        // The start copies `argv`, and nothing reads it after.
        defer self.argv = &.{};
        // Before the first child exists, so a signal never ends doctor while
        // a child it started is left running.
        installStopHandler();
        debug_trace.logf("doctor", "starting check {s}", .{self.name});
        const io = io_mod.getIo();
        self.started_at = io_mod.milliTimestamp();
        const spawned = process_group.spawn(io, .{
            .argv = self.argv,
            .environ_map = environ_map,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .pgid = process_group.new_group,
        }, .{ .windows_job = is_windows }) catch |err| {
            self.spawn_error = err;
            self.done.store(true, .release);
            return;
        };
        self.child = spawned.child;
        self.slot = spawned.slot;
        if (comptime is_windows) {
            self.job = spawned.job;
            self.pid = windows_process.processId(self.child.id.?);
        } else {
            self.pid = self.child.id.?;
        }
        waiters.concurrent(io, waitForExit, .{self}) catch |err| {
            // Nothing would read or reap it, so it stops now.
            debug_trace.logf("doctor", "check {s} has no task to wait for it err={s}; killing it with what it started", .{ self.name, @errorName(err) });
            stopTrees(&.{self});
            process_group.release(self.slot);
            self.child.kill(io);
            self.spawn_error = err;
            self.done.store(true, .release);
        };
    }

    fn waitForExit(self: *ProcessProbe) void {
        const io = io_mod.getIo();
        // `wait` cancels this task only after it killed the child, so the
        // reap ends at once; it must not be cut short, or the child stays a
        // zombie.
        const protection = io.swapCancelProtection(.blocked);
        self.term = self.child.wait(io) catch null;
        _ = io.swapCancelProtection(protection);
        process_group.release(self.slot);
        // Whatever the child started in its group goes with it. The group id
        // stays taken while any member lives, so this reaches only them.
        // Windows: its job holds the same.
        if (comptime is_windows) {
            if (self.job) |job| job.terminate();
        } else {
            std.posix.kill(-self.pid, .KILL) catch {};
        }
        self.done.store(true, .release);
    }
};

/// Kills each check in `probes` that is still running, with everything it
/// started, in three steps over all of them: every check's group is
/// stopped, so none starts anything more; doctor waits, `stop_land_ms` in
/// all, until each stop has landed or the check has exited, since kill(2)
/// only queues a SIGSTOP and a check still running could start a server
/// after doctor looked; then each tree is walked and killed. Their waiters
/// then reap them.
fn stopTrees(probes: []const *ProcessProbe) void {
    if (comptime is_windows) return stopJobs(probes);
    for (probes) |p| if (!p.done.load(.acquire) and p.pid != 0) std.posix.kill(-p.pid, .STOP) catch {};
    const limit = io_mod.milliTimestamp() + stop_land_ms;
    while (true) {
        var waiting = false;
        for (probes) |p| {
            if (p.stop_landed or p.pid == 0) continue;
            // A check that has exited can start nothing, so it counts as stopped.
            if (p.done.load(.acquire) or (process_tree.processIsStopped(std.heap.c_allocator, p.pid) catch false)) {
                p.stop_landed = true;
            } else {
                waiting = true;
            }
        }
        if (!waiting or io_mod.milliTimestamp() >= limit) break;
        io_mod.sleep(std.time.ns_per_ms);
    }
    for (probes) |p| {
        if (p.done.load(.acquire) or p.pid == 0) continue;
        if (!p.stop_landed) debug_trace.logf("doctor", "check {s} did not stop within {d} ms; killing it with what it started anyway", .{ p.name, stop_land_ms });
        killTree(p.pid);
    }
}

/// Windows: ends the job of each check still running, which ends the check
/// and everything it started at once, so nothing needs stopping first. A
/// check with no job (the job could not be made) is ended by itself.
fn stopJobs(probes: []const *ProcessProbe) void {
    for (probes) |p| {
        if (p.done.load(.acquire) or p.pid == 0) continue;
        p.stop_landed = true;
        if (p.job) |job| job.terminate() else _ = windows_process.terminatePid(p.pid);
    }
}

/// Test builds only. The test "stopping a check that keeps starting processes
/// in groups of their own leaves none of them" sets it to run, with the pid of
/// the check, once `killTree` has listed what the check started and before it
/// stops them: the moment a stop path that left the check running loses what
/// the check starts next.
var test_after_listing: if (builtin.is_test) ?*const fn (root: std.posix.pid_t) void else void = if (builtin.is_test) null else {};

/// Test builds only. The test "a process a check started whose stop lands
/// late leaves none of what it starts" sets it to run, with the pid of the
/// check, right after `killTree` has sent a stop to each process it found:
/// the moment a stop that has not landed yet lets a process start more.
var test_after_stop: if (builtin.is_test) ?*const fn (root: std.posix.pid_t) void else void = if (builtin.is_test) null else {};

/// Test builds only. The same test sets it to run, with the pid of the check,
/// each time `killTree` has listed the check's tree again after a stop and
/// before it decides whether it has everything: the moment a stop path that
/// listed before its stops landed loses what a process starts next.
var test_after_relisting: if (builtin.is_test) ?*const fn (root: std.posix.pid_t) void else void = if (builtin.is_test) null else {};

/// Test builds only. The test "a process whose state cannot be read counts as
/// running until the stop wait ends" sets it to answer for
/// `process_tree.processIsStopped` in `waitForStops`.
var test_stop_probe: if (builtin.is_test) ?*const fn (pid: std.posix.pid_t) anyerror!bool else void = if (builtin.is_test) null else {};

/// The most times `killTree` stops what it found and looks again before it
/// kills what it has. Each look after the first finds only what a process
/// started before its stop landed, so a few are enough.
const max_stop_rounds: usize = 8;

/// Kills the process group of `pid`, which `stopTrees` has stopped, and
/// every process `pid` started outside it, in groups of their own, and their
/// helper. A group kill alone would leave a process the child had started
/// but not yet told its helper about. A child that started nothing is only killed. Any
/// other tree is stopped, looked at again until no process in it is new
/// (`stopUntilNoneNew`), and killed whole, and a process the kill skipped is
/// resumed (`process_tree.Tracker`). Only for a child not yet reaped, so its
/// id cannot have been reused.
fn killTree(pid: std.posix.pid_t) void {
    var tree = process_tree.Tracker.init(std.heap.c_allocator) catch return killGroup(pid);
    defer tree.deinit();
    tree.refresh(pid) catch |err| debug_trace.logf("doctor", "check {d}: could not list the processes it started err={s}", .{ pid, @errorName(err) });
    if (builtin.is_test) if (test_after_listing) |hook| hook(pid);
    const outside_group = tree.processes.items.len > 0;
    if (outside_group) _ = stopUntilNoneNew(&tree, pid);
    // The group goes first, so the pass below, which resumes what it
    // stopped and did not kill, cannot let the child run again.
    killGroup(pid);
    if (!outside_group) return;
    const outside = tree.signalOutsideProcessGroupChecked(.KILL, pid);
    if (outside.incomplete) debug_trace.logf("doctor", "check {d}: some processes it started outside its group could not be killed", .{pid});
}

fn killGroup(pid: std.posix.pid_t) void {
    std.posix.kill(-pid, .KILL) catch std.posix.kill(pid, .KILL) catch {};
}

/// Stops every process `tree` lists, waits until each stop has landed, and
/// lists the tree of the check `pid` again, until a listing finds no process
/// it did not have (`process_tree.Tracker.stopUntilNoneNew`). A process the
/// check started outside its group, such as a helper in a session of its
/// own, can start one more after a listing that
/// came before its stop landed. Each round waits at most `stop_land_ms`, as
/// `stopTrees` does, and after `max_stop_rounds` doctor kills what it has.
/// Says whether a listing found nothing new.
fn stopUntilNoneNew(tree: *process_tree.Tracker, pid: std.posix.pid_t) StopRounds {
    var subject_buf: [32]u8 = undefined;
    return tree.stopUntilNoneNew(pid, .{
        .trace_scope = "doctor",
        .subject = std.mem.print(&subject_buf, "check {d}", .{pid}) catch "check",
        .max_rounds = max_stop_rounds,
        .land_ms = stop_land_ms,
        .after_stop = if (builtin.is_test) test_after_stop else null,
        .after_relisting = if (builtin.is_test) test_after_relisting else null,
        .stop_probe = if (builtin.is_test) test_stop_probe else null,
    });
}

const StopRounds = process_tree.Tracker.StopRounds;

/// Waits, `stop_land_ms` at most, until every process `tree` lists has
/// stopped, exited, or is gone, and returns how many still ran when it
/// stopped waiting (`process_tree.Tracker.waitForStops`).
fn waitForStops(tree: *const process_tree.Tracker) usize {
    return tree.waitForStops(stop_land_ms, if (builtin.is_test) test_stop_probe else null);
}

/// The signals that end doctor early. Each child is in its own group, so the
/// terminal's Ctrl-C reaches only doctor, which then stops the children.
/// Windows: the console's control events stand for them (`console_ctrl`).
const ending_signals = if (is_windows) [_]std.posix.SIG{ .INT, .TERM, .BREAK } else [_]std.posix.SIG{ .INT, .TERM, .HUP };
/// The first ending signal, or 0. The handler only records it. Doctor's own
/// thread looks at it after each child it starts and in `wait`, stops every
/// check, and then ends by it with the handler removed.
var stop_signal: std.atomic.Value(@typeInfo(std.posix.SIG).@"enum".tag_type) = .init(0);
/// Null for a signal doctor was started to ignore, which stays ignored (`signal_disposition.zig`).
var previous_actions: if (is_windows) ?console_ctrl.Action else [ending_signals.len]?std.posix.Sigaction = if (is_windows) null else @splat(null);
var handles_ending_signals = false;

/// Only doctor's own thread calls this, before it starts a child.
fn installStopHandler() void {
    if (handles_ending_signals or builtin.is_test) return;
    handles_ending_signals = true;
    if (comptime is_windows) {
        previous_actions = console_ctrl.current();
        _ = console_ctrl.install(recordStopSignal);
        return;
    }
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = recordStopSignal },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    for (ending_signals, &previous_actions) |sig, *previous| previous.* = signal_disposition.installUnlessIgnored(sig, &action);
}

fn restoreSignalActions() void {
    if (!handles_ending_signals) return;
    handles_ending_signals = false;
    if (comptime is_windows) {
        if (previous_actions) |previous| _ = console_ctrl.install(previous) else console_ctrl.remove();
        previous_actions = null;
        return;
    }
    for (ending_signals, &previous_actions) |sig, *previous| {
        const old = previous.* orelse continue;
        std.posix.sigaction(sig, &old, null);
        previous.* = null;
    }
}

/// Async-signal-safe: one atomic compare-and-swap, on whichever thread the
/// signal reached.
fn recordStopSignal(sig: std.posix.SIG) callconv(.c) void {
    _ = stop_signal.cmpxchgStrong(0, @backingInt(sig), .seq_cst, .seq_cst);
}

/// Whether an ending signal reached doctor while its handler was in place.
pub fn stopRequested() bool {
    return stop_signal.load(.seq_cst) != 0;
}

/// Whether doctor stops its checks early: an ending signal came, or the
/// terminal hung up (`hung_up`, which doctor's stdout watch sets). A hang-up
/// stops the checks as a signal does (`tests/tla/doctor/Doctor.tla` Signal),
/// and doctor then exits quietly instead of by a signal.
fn stopping(hung_up: *const std.atomic.Value(bool)) bool {
    return stopRequested() or hung_up.load(.seq_cst);
}

/// `stopping`, asked right before a check starts. The stdout watch looks at
/// stdout only every 50 ms, so this also looks at `stdout` itself (null: the
/// process's stdout): a hang-up the watch has not seen yet starts no check
/// (`tests/tla/cli_hangup/CliHangup.tla` `GoneIsQuiet`).
fn stoppingBeforeStart(hung_up: *const std.atomic.Value(bool), stdout: ?std.posix.fd_t) bool {
    return stopping(hung_up) or terminal_hangup.terminalHungUp(stdout orelse std.Io.File.stdout().handle);
}

/// The `hung_up` of a run whose terminal never hangs up, such as a test's.
const terminal_open: std.atomic.Value(bool) = .init(false);

/// Ends doctor by the signal `wait` returned, as the signal would have ended
/// it without doctor's handler, which `wait` has removed. Returns only when
/// what doctor found in place lets the process go on.
/// Windows has no signal to end by, so doctor exits with 128 plus its number.
pub fn endBySignal(sig: std.posix.SIG) void {
    if (comptime is_windows) std.process.exit(128 + @as(u8, @intCast(@backingInt(sig))));
    _ = std.c.raise(sig);
}

/// Why `wait` stopped before every check ended: the limit came, an ending
/// signal came, or the terminal hung up.
const StopReason = enum { limit, signal, hang_up };

/// Starts `gh repo view --json url` in the workspace, which doctor runs in,
/// unless an ending signal or a hang-up came first (`stopping`), and appends
/// it to `processes`. gh
/// then reads the repository's remotes, the host, the active account,
/// `GH_HOST`, and `GH_REPO` itself, as it does for `fx pr` and `fx issue`.
/// It gets the environment those get, with prompts and the update check
/// turned off, so it never waits on a person or writes its update state.
pub fn startGh(alloc: Allocator, waiters: *std.Io.Group, processes: *std.ArrayList(*ProcessProbe), hung_up: *const std.atomic.Value(bool)) !?*ProcessProbe {
    if (stoppingBeforeStart(hung_up, null)) {
        const why = if (stopRequested()) "doctor got a signal first" else "doctor's terminal hung up first";
        debug_trace.logf("doctor", "check gh was never started, since {s}", .{why});
        return null;
    }
    try processes.ensureUnusedCapacity(alloc, 1);
    const probe = try ProcessProbe.create(alloc, "gh", &.{ "gh", "repo", "view", "--json", "url" });
    processes.appendAssumeCapacity(probe);
    var environ = io_mod.cloneEnvironMap(alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            probe.spawn_error = err;
            probe.done.store(true, .release);
            return probe;
        },
    };
    defer environ.deinit();
    try environ.put("GH_PROMPT_DISABLED", "1");
    try environ.put("GH_NO_UPDATE_NOTIFIER", "1");
    probe.spawn(waiters, &environ);
    return probe;
}

fn allDone(catalog: ?*CatalogProbe, processes: []const *ProcessProbe) bool {
    if (catalog) |c| if (!c.done.load(.acquire)) return false;
    for (processes) |p| if (!p.done.load(.acquire)) return false;
    return true;
}

/// Waits until every probe is done, the deadline passes, an ending signal
/// arrives, or the terminal hangs up (`hung_up`), then stops and joins
/// everything doctor started, so nothing runs after it returns. It notes
/// which probes finished in time, cancels and awaits a catalog request still out, kills
/// every child still running with what it started, gives the waiters a
/// short grace to reap them, and then cancels and joins the waiters. It then
/// removes the signal handler and returns the signal that arrived, if one
/// did, for `endBySignal`.
pub fn wait(deadline: i64, catalog: ?*CatalogProbe, processes: []const *ProcessProbe, waiters: *std.Io.Group, hung_up: *const std.atomic.Value(bool)) ?std.posix.SIG {
    const io = io_mod.getIo();
    while (true) {
        if (io_mod.milliTimestamp() >= deadline or allDone(catalog, processes) or stopping(hung_up)) break;
        io_mod.sleep(poll_ms * std.time.ns_per_ms);
    }
    const reason: StopReason = if (stopRequested()) .signal else if (hung_up.load(.seq_cst)) .hang_up else .limit;
    const why = switch (reason) {
        .signal => "before doctor got a signal",
        .hang_up => "before doctor's terminal hung up",
        .limit => "by the deadline",
    };
    if (catalog) |c| c.finish(io);
    const stopped_at = io_mod.milliTimestamp();
    for (processes) |p| if (!p.done.load(.acquire) and p.pid != 0) {
        debug_trace.logf("doctor", "check {s} did not finish {s}; killing it with what it started and dropping its late result", .{ p.name, why });
        p.stopped_after_ms = stopped_at - p.started_at;
        p.stopped.store(true, .release);
    };
    stopTrees(processes);
    const reap_deadline = io_mod.milliTimestamp() + reap_grace_ms;
    while (io_mod.milliTimestamp() < reap_deadline and !allDone(null, processes)) {
        io_mod.sleep(poll_ms * std.time.ns_per_ms);
    }
    for (processes) |p| if (!p.done.load(.acquire)) {
        debug_trace.logf("doctor", "check {s} was not reaped within the grace; cancelling its waiter", .{p.name});
    };
    waiters.cancel(io);
    // A signal from here on takes the action doctor found in place.
    restoreSignalActions();
    const raw = stop_signal.load(.seq_cst);
    if (raw == 0) return null;
    return @fromBackingInt(raw);
}

/// The network checks doctor waits on, for its wait notice.
pub const Waiting = struct {
    /// The provider whose model list doctor asked for, if it asked.
    provider: ?model_provider.ProviderId = null,
    gh: enum { not_checked, checking } = .not_checked,
};

/// The line doctor writes to a terminal's stderr while it waits on the
/// network checks it started, such as `checking AI Gateway and gh (up to 5
/// s)...`, or null when it started none. The caller owns it.
pub fn waitNotice(alloc: Allocator, waiting: Waiting, deadline_ms: i64) Allocator.Error!?[]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(alloc);
    if (waiting.provider) |id| try parts.append(alloc, providerLabel(id));
    if (waiting.gh == .checking) try parts.append(alloc, "gh");
    const limit = seconds(deadline_ms);
    const p = parts.items;
    return switch (p.len) {
        0 => null,
        1 => try fmt_rt.allocPrint(alloc, "checking {s} (up to {d} s)...\n", .{ p[0], limit }),
        else => try fmt_rt.allocPrint(alloc, "checking {s} and {s} (up to {d} s)...\n", .{ p[0], p[1], limit }),
    };
}

fn providerLabel(provider: model_provider.ProviderId) []const u8 {
    return switch (provider) {
        .gateway => "AI Gateway",
        .codex => "ChatGPT",
        .grok => "Grok",
        .google => "Google",
        .configured => "the configured provider",
    };
}

/// The provider and model checks from the catalog slot, read after `wait`:
/// a request that had not finished by the deadline is a provider that could
/// not be reached. The credential counts as accepted only when the provider
/// answered for it; a public list says nothing about it.
pub fn catalogChecks(
    checks: *std.ArrayList(Check),
    alloc: Allocator,
    probe: *const CatalogProbe,
    provider: model_provider.ProviderId,
    deadline_ms: i64,
) !void {
    const label = providerLabel(provider);
    const login = doctor_runtime.loginCommand(provider);
    if (probe.start_error) |err| {
        try appendStaticFix(checks, alloc, .provider, .fail, try fmt_rt.allocPrint(alloc, "fx could not start the check of {s} ({s})", .{ label, @errorName(err) }), doctor_areas.Area.again(.auth));
        return;
    }
    if (!probe.in_time) {
        try appendStaticFix(checks, alloc, .provider, .fail, try fmt_rt.allocPrint(alloc, "could not reach {s} in {d} s", .{ label, seconds(deadline_ms) }), "check the network connection, then " ++ doctor_areas.Area.again(.auth));
        return;
    }
    switch (probe.outcome) {
        .failed => |category| switch (category) {
            .authentication => try appendStaticFix(checks, alloc, .auth, .fail, try fmt_rt.allocPrint(alloc, "{s} refused the credential", .{label}), login),
            .rate_limited => try appendStaticFix(checks, alloc, .provider, .warn, try fmt_rt.allocPrint(alloc, "{s} rate-limited the check, so the credential is not confirmed", .{label}), doctor_areas.Area.again(.auth) ++ " in a minute"),
            .malformed_response => try appendStaticFix(checks, alloc, .provider, .fail, try fmt_rt.allocPrint(alloc, "{s} sent a model list fx cannot read", .{label}), doctor_areas.Area.again(.auth) ++ " later"),
            .resource_exhausted => try appendStaticFix(checks, alloc, .provider, .fail, try alloc.dupe(u8, "fx ran out of memory reading the model list"), "close other programs, then " ++ doctor_areas.Area.again(.auth)),
            // The provider answered, but with an error status.
            .gateway_unavailable, .http_status => try appendStaticFix(checks, alloc, .provider, .fail, try fmt_rt.allocPrint(alloc, "{s} answered the check with an error", .{label}), doctor_areas.Area.again(.auth) ++ " later"),
            .cancellation, .transport, .runtime => try appendStaticFix(checks, alloc, .provider, .fail, try fmt_rt.allocPrint(alloc, "could not reach {s}", .{label}), "check the network connection, then " ++ doctor_areas.Area.again(.auth)),
        },
        .loaded => |loaded| {
            if (loaded.refused_key) {
                try appendStaticFix(checks, alloc, .auth, .fail, try fmt_rt.allocPrint(alloc, "{s} refused the credential", .{label}), login);
            } else if (loaded.public_only) |reason| {
                const fix = if (reason == .fx_login_team_required) "fx teams" else login;
                try appendStaticFix(checks, alloc, .auth, .warn, try fmt_rt.allocPrint(alloc, "{s} sent only its public model list, so the credential is not confirmed", .{label}), fix);
            } else {
                try appendCheck(checks, alloc, .auth, .ok, try fmt_rt.allocPrint(alloc, "{s} accepted the credential", .{label}), null);
            }
            if (loaded.has_model) {
                try appendCheck(checks, alloc, .model, .ok, try fmt_rt.allocPrint(alloc, "{s} is available", .{probe.model}), null);
            } else if (loaded.public_only != null) {
                try appendStaticFix(checks, alloc, .model, .warn, try fmt_rt.allocPrint(alloc, "{s} is not in the models fx can see", .{probe.model}), "fx models");
            } else {
                try appendStaticFix(checks, alloc, .model, .fail, try fmt_rt.allocPrint(alloc, "{s} is not an available model", .{probe.model}), "fx models");
            }
        },
    }
}

fn seconds(ms: i64) i64 {
    return @max(1, @divCeil(ms, 1000));
}

/// The gh line, read after `wait`, from how `gh repo view --json url` ended:
/// 0 when gh can use this repository, `gh_auth_required` when it needs a
/// sign-in. gh's output is never read, since it can hold remote URLs and
/// tokens; only its exit status is traced. Null `probe`: a signal ended the
/// checks before gh started, and doctor does not report.
pub fn ghCheck(checks: *std.ArrayList(Check), alloc: Allocator, probe: ?*const ProcessProbe, deadline_ms: i64) !void {
    const p = probe orelse return;
    const see_why = "run gh repo view to see why";
    if (p.spawn_error) |err| {
        const why = "fx pr --create and fx issue --create need it";
        if (err == error.FileNotFound) {
            return appendStaticFix(checks, alloc, .gh, .warn, try fmt_rt.allocPrint(alloc, "GitHub CLI not found on PATH; {s}", .{why}), "install gh from https://cli.github.com");
        }
        return appendStaticFix(checks, alloc, .gh, .warn, try fmt_rt.allocPrint(alloc, "GitHub CLI could not start ({s}); {s}", .{ @errorName(err), why }), "gh --version");
    }
    if (p.stopped.load(.acquire)) {
        return appendStaticFix(checks, alloc, .gh, .warn, try fmt_rt.allocPrint(alloc, "gh repo view did not answer in {d} s", .{seconds(deadline_ms)}), see_why);
    }
    const term = p.term orelse return appendStaticFix(checks, alloc, .gh, .warn, try alloc.dupe(u8, "gh repo view gave no result"), see_why);
    debug_trace.logf("doctor", "gh repo view ended {f}", .{term});
    switch (term) {
        .exited => |code| switch (code) {
            0 => try appendCheck(checks, alloc, .gh, .ok, try alloc.dupe(u8, "gh can use this repository"), null),
            gh_auth_required => try appendStaticFix(checks, alloc, .gh, .warn, try alloc.dupe(u8, "gh is not signed in for this repository"), "gh auth login"),
            else => try appendStaticFix(checks, alloc, .gh, .warn, try alloc.dupe(u8, "gh could not use this repository"), see_why),
        },
        else => try appendStaticFix(checks, alloc, .gh, .warn, try alloc.print("gh repo view ended early ({f})", .{term}), see_why),
    }
}

fn freeChecks(alloc: Allocator, checks: *std.ArrayList(Check)) void {
    for (checks.items) |*entry| entry.deinit(alloc);
    checks.deinit(alloc);
}

test "catalog checks cover every outcome the slot can hold after wait" {
    const alloc = std.testing.allocator;
    var probe: CatalogProbe = .{
        .provider = undefined,
        .access = .{ .public_only = .no_credential },
        .endpoint = "",
        .model = "m/one",
    };
    const Case = struct { done: bool, outcome: CatalogOutcome, want: []const struct { []const u8, CheckStatus } };
    const cases = [_]Case{
        // A late result counts as no answer, whatever it says.
        .{ .done = false, .outcome = .{ .loaded = .{ .has_model = true, .refused_key = false, .public_only = null } }, .want = &.{.{ "provider", .fail }} },
        .{ .done = true, .outcome = .{ .failed = .authentication }, .want = &.{.{ "auth", .fail }} },
        .{ .done = true, .outcome = .{ .failed = .rate_limited }, .want = &.{.{ "provider", .warn }} },
        .{ .done = true, .outcome = .{ .failed = .transport }, .want = &.{.{ "provider", .fail }} },
        .{ .done = true, .outcome = .{ .failed = .resource_exhausted }, .want = &.{.{ "provider", .fail }} },
        .{ .done = true, .outcome = .{ .loaded = .{ .has_model = true, .refused_key = false, .public_only = null } }, .want = &.{ .{ "auth", .ok }, .{ "model", .ok } } },
        .{ .done = true, .outcome = .{ .loaded = .{ .has_model = true, .refused_key = true, .public_only = .authenticated_credential_rejected } }, .want = &.{ .{ "auth", .fail }, .{ "model", .ok } } },
        .{ .done = true, .outcome = .{ .loaded = .{ .has_model = false, .refused_key = false, .public_only = null } }, .want = &.{ .{ "auth", .ok }, .{ "model", .fail } } },
        // A public list, such as an fx login with no team loads, never confirms the credential.
        .{ .done = true, .outcome = .{ .loaded = .{ .has_model = false, .refused_key = false, .public_only = .fx_login_team_required } }, .want = &.{ .{ "auth", .warn }, .{ "model", .warn } } },
        .{ .done = true, .outcome = .{ .loaded = .{ .has_model = true, .refused_key = false, .public_only = .no_credential } }, .want = &.{ .{ "auth", .warn }, .{ "model", .ok } } },
    };
    for (cases) |case| {
        probe.in_time = case.done;
        probe.outcome = case.outcome;
        var checks: std.ArrayList(Check) = .empty;
        defer freeChecks(alloc, &checks);
        try catalogChecks(&checks, alloc, &probe, .gateway, 5_000);
        try std.testing.expectEqual(case.want.len, checks.items.len);
        for (case.want, checks.items) |want, got| {
            try std.testing.expectEqualStrings(want[0], @tagName(got.name));
            try std.testing.expectEqual(want[1], got.status);
            try std.testing.expectEqual(got.status != .ok, got.fix != null);
        }
    }
}

test "a public list asks for the step that would let the provider answer" {
    const alloc = std.testing.allocator;
    var probe: CatalogProbe = .{ .provider = undefined, .access = .{ .public_only = .no_credential }, .endpoint = "", .model = "m", .in_time = true };
    const Case = struct { provider: model_provider.ProviderId, reason: credentials.CatalogPublicOnlyReason, fix: []const u8 };
    for ([_]Case{
        .{ .provider = .gateway, .reason = .fx_login_team_required, .fix = "fx teams" },
        .{ .provider = .gateway, .reason = .fx_login_refresh_required, .fix = "fx login" },
        .{ .provider = .codex, .reason = .chatgpt_subscription, .fix = "fx login codex" },
        .{ .provider = .grok, .reason = .grok_subscription, .fix = "fx login grok" },
    }) |case| {
        probe.outcome = .{ .loaded = .{ .has_model = true, .refused_key = false, .public_only = case.reason } };
        var checks: std.ArrayList(Check) = .empty;
        defer freeChecks(alloc, &checks);
        try catalogChecks(&checks, alloc, &probe, case.provider, 5_000);
        try std.testing.expectEqual(CheckStatus.warn, checks.items[0].status);
        try std.testing.expect(std.mem.endsWith(u8, checks.items[0].detail, "so the credential is not confirmed"));
        try std.testing.expectEqualStrings(case.fix, checks.items[0].fix.?);
    }
}

test "a refused key never reads as accepted" {
    const alloc = std.testing.allocator;
    var probe: CatalogProbe = .{ .provider = undefined, .access = .{ .public_only = .no_credential }, .endpoint = "", .model = "m", .in_time = true };
    probe.outcome = .{ .loaded = .{ .has_model = true, .refused_key = true, .public_only = .authenticated_credential_rejected } };
    var checks: std.ArrayList(Check) = .empty;
    defer freeChecks(alloc, &checks);
    try catalogChecks(&checks, alloc, &probe, .gateway, 5_000);
    try std.testing.expectEqual(CheckStatus.fail, checks.items[0].status);
    try std.testing.expectEqualStrings("fx login", checks.items[0].fix.?);
}

test "deadline override accepts only a bounded number that is not negative" {
    try std.testing.expectEqual(default_deadline_ms, parseDeadlineMs(null));
    try std.testing.expectEqual(@as(i64, 0), parseDeadlineMs("0"));
    try std.testing.expectEqual(@as(i64, 1), parseDeadlineMs("1"));
    try std.testing.expectEqual(max_test_deadline_ms, parseDeadlineMs("60000"));
    for ([_][]const u8{ "-1", "abc", "", "60001" }) |raw| {
        try std.testing.expectEqual(default_deadline_ms, parseDeadlineMs(raw));
    }
    try std.testing.expectEqual(@as(i64, 1), seconds(1));
    try std.testing.expectEqual(@as(i64, 5), seconds(5_000));
    try std.testing.expectEqual(@as(i64, 2), seconds(1_001));
}

/// Stands in for a provider that never answers: only the cancel flag ends
/// its catalog request.
const HungCatalog = struct {
    returned: std.atomic.Value(bool) = .init(false),
    fn fetch(raw: ?*anyopaque, _: Allocator, input: gateway_provider.CliModelCatalogInput) gateway_provider.CliModelCatalogResult {
        const self: *@This() = @ptrCast(@alignCast(raw.?));
        while (!input.cancel_flag.?.load(.acquire)) io_mod.sleep(std.time.ns_per_ms);
        self.returned.store(true, .release);
        return .{ .failure = .{ .access = .init(input.access), .anonymous_fallback_used = false, .failure = .{ .category = .cancellation } } };
    }
};

test "a terminal hang-up ends doctor's wait long before its deadline and starts no other check" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    var hung: HungCatalog = .{};
    var probe: CatalogProbe = .{
        .provider = .{ .context = &hung, .fetch_fn = HungCatalog.fetch },
        .access = .{ .public_only = .no_credential },
        .endpoint = "",
        .model = "m",
    };
    probe.start();
    try std.testing.expect(probe.start_error == null);
    // As doctor's stdout watch leaves it once the terminal hung up.
    var hung_up = std.atomic.Value(bool).init(true);
    const alloc = std.heap.c_allocator;
    var waiters: std.Io.Group = .init;
    var processes: std.ArrayList(*ProcessProbe) = .empty;
    const far = io_mod.milliTimestamp() + 60_000;
    try std.testing.expect(try startGh(alloc, &waiters, &processes, &hung_up) == null);
    try std.testing.expectEqual(@as(usize, 0), processes.items.len);
    const started = io_mod.milliTimestamp();
    // No signal came, so wait returns none.
    try std.testing.expect(wait(far, &probe, processes.items, &waiters, &hung_up) == null);
    try std.testing.expect(io_mod.milliTimestamp() - started < reap_grace_ms);
    try std.testing.expect(hung.returned.load(.acquire));
    try std.testing.expect(!probe.in_time);
}

test "a catalog request still out at the deadline is cancelled and joined before wait returns" {
    var hung: HungCatalog = .{};
    var probe: CatalogProbe = .{
        .provider = .{ .context = &hung, .fetch_fn = HungCatalog.fetch },
        .access = .{ .public_only = .no_credential },
        .endpoint = "",
        .model = "m",
    };
    probe.start();
    try std.testing.expect(probe.start_error == null);
    var waiters: std.Io.Group = .init;
    const started = io_mod.milliTimestamp();
    try std.testing.expect(wait(started + 50, &probe, &.{}, &waiters, &terminal_open) == null);
    try std.testing.expect(hung.returned.load(.acquire));
    try std.testing.expect(probe.task == null);
    try std.testing.expect(!probe.in_time);
    try std.testing.expect(io_mod.milliTimestamp() - started < 50 + reap_grace_ms);

    const alloc = std.testing.allocator;
    var checks: std.ArrayList(Check) = .empty;
    defer freeChecks(alloc, &checks);
    try catalogChecks(&checks, alloc, &probe, .gateway, 50);
    try std.testing.expectEqualStrings("could not reach AI Gateway in 1 s", checks.items[0].detail);
}

fn groupProbeSettled(err: std.posix.KillError) !bool {
    return switch (err) {
        error.ProcessNotFound => true,
        // On macOS, kill(-pgid, 0) can return EPERM briefly right after the
        // group leader is reaped while the kernel finishes tearing down the group.
        error.PermissionDenied => false,
        else => err,
    };
}

test "FXC-2261: doctor group probe retries PermissionDenied and settles on ProcessNotFound" {
    try std.testing.expectEqual(false, try groupProbeSettled(error.PermissionDenied));
    try std.testing.expectEqual(true, try groupProbeSettled(error.ProcessNotFound));
}

test "FXC-2431: doctor group probe reports an unexpected kill error instead of settling" {
    try std.testing.expectError(error.Unexpected, groupProbeSettled(error.Unexpected));
}

test "a child still running at the deadline is killed with its group and its waiter joined" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var waiters: std.Io.Group = .init;
    // The grandchild holds the pipe open, as a server a check started would.
    const probe = try ProcessProbe.create(alloc, "hung", &.{ "/bin/sh", "-c", "sleep 30 & sleep 30" });
    probe.spawn(&waiters, null);
    const started = io_mod.milliTimestamp();
    try std.testing.expect(wait(started + 50, null, &.{probe}, &waiters, &terminal_open) == null);
    try std.testing.expect(io_mod.milliTimestamp() - started < 50 + reap_grace_ms);
    try std.testing.expect(probe.done.load(.acquire));
    try std.testing.expect(probe.stopped.load(.acquire));
    try std.testing.expect(probe.term.? == .signal);
    // Nothing is left in the child's group, once the system reaps the
    // grandchild it killed.
    const settle_max_polls = 200;
    const settle_poll_ms = 5;
    var left = true;
    for (0..settle_max_polls) |_| {
        std.posix.kill(-probe.pid, @fromBackingInt(@intCast(0))) catch |err| {
            if (try groupProbeSettled(err)) {
                left = false;
                break;
            }
            io_mod.sleep(settle_poll_ms * std.time.ns_per_ms);
            continue;
        };
        io_mod.sleep(settle_poll_ms * std.time.ns_per_ms);
    }
    try std.testing.expect(!left);
}

/// Starts `probe` and returns the pid its script writes to `name` in `dir`. A text that is not a number yet is
/// read again; a pid that names no one process fails at once with `error.PidNotPositive`. On an error,
/// it first stops the probe with what it started and joins its waiter, so a failed test leaves no check running
/// and no waiter reading the test's stack.
fn spawnAwaitingPid(alloc: Allocator, probe: *ProcessProbe, waiters: *std.Io.Group, dir: std.Io.Dir, name: []const u8) !std.posix.pid_t {
    probe.spawn(waiters, null);
    errdefer _ = wait(io_mod.milliTimestamp(), null, &.{probe}, waiters, &terminal_open);
    for (0..2_000) |_| {
        if (dir.readFileAlloc(io_mod.getIo(), name, alloc, .limited(32))) |text| {
            defer alloc.free(text);
            if (std.fmt.parseInt(std.posix.pid_t, text, 10)) |pid| {
                return testing_pid.check(pid) catch error.PidNotPositive;
            } else |_| {}
        } else |_| {}
        io_mod.sleep(5 * std.time.ns_per_ms);
    }
    return error.PidNotWritten;
}

test "a check whose pid file holds a pid that names no one process is stopped and its waiter joined before the test fails" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    const cases = [_]struct { bad: []const u8, name: []const u8 }{ .{ .bad = "0", .name = "zero.pid" }, .{ .bad = "-1", .name = "minus.pid" }, .{ .bad = "1", .name = "one.pid" } };
    for (cases) |case| {
        const pid_file = try std.Io.Dir.path.join(alloc, &.{ dir, case.name });
        defer alloc.free(pid_file);
        var waiters: std.Io.Group = .init;
        // It writes the bad pid, then holds its stdout open in the probe's own group.
        const probe = try ProcessProbe.create(alloc, "bad", &.{ "/bin/sh", "-c", "printf %s \"$1\" > \"$0\"; exec sleep 20", pid_file, case.bad });
        const started = io_mod.milliTimestamp();
        try std.testing.expectError(error.PidNotPositive, spawnAwaitingPid(alloc, probe, &waiters, tmp.dir, case.name));
        try std.testing.expect(io_mod.milliTimestamp() - started < reap_grace_ms + 1_000);
        try std.testing.expect(probe.done.load(.acquire));
        try std.testing.expect(probe.term.? == .signal);
    }
}

fn checkEveryCatalogOutcome(alloc: Allocator) !void {
    const reasons = [_]?credentials.CatalogPublicOnlyReason{ null, .fx_login_team_required, .no_credential };
    const providers = [_]model_provider.ProviderId{ .gateway, .codex, .grok, .google, .{ .configured = .{ .len = 0 } } };
    for (providers) |provider| {
        var started: CatalogProbe = .{ .provider = undefined, .access = undefined, .endpoint = "", .model = "m", .start_error = error.SystemResources };
        try runCatalogChecks(alloc, &started, provider);
        var late: CatalogProbe = .{ .provider = undefined, .access = undefined, .endpoint = "", .model = "m" };
        try runCatalogChecks(alloc, &late, provider);
        inline for (std.enums.values(model_catalog.FailureCategory)) |category| {
            var failed: CatalogProbe = .{ .provider = undefined, .access = undefined, .endpoint = "", .model = "m", .in_time = true, .outcome = .{ .failed = category } };
            try runCatalogChecks(alloc, &failed, provider);
        }
        for ([_]bool{ false, true }) |refused| for ([_]bool{ false, true }) |has_model| for (reasons) |reason| {
            var loaded: CatalogProbe = .{
                .provider = undefined,
                .access = undefined,
                .endpoint = "",
                .model = "m",
                .in_time = true,
                .outcome = .{ .loaded = .{ .has_model = has_model, .refused_key = refused, .public_only = reason } },
            };
            try runCatalogChecks(alloc, &loaded, provider);
        };
    }
}

fn runCatalogChecks(alloc: Allocator, probe: *const CatalogProbe, provider: model_provider.ProviderId) !void {
    var checks: std.ArrayList(Check) = .empty;
    defer freeChecks(alloc, &checks);
    try catalogChecks(&checks, alloc, probe, provider, 5_000);
    try std.testing.expect(checks.items.len >= 1);
}

test "the provider and model checks that run out of memory at any allocation leak nothing, whatever the outcome" {
    const testing_allocator = @import("../shared/testing_allocator.zig");
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, checkEveryCatalogOutcome, .{});
}

fn checkEveryGhOutcome(alloc: Allocator) !void {
    var not_found: ProcessProbe = .{ .name = "gh", .spawn_error = error.FileNotFound };
    var cannot_start: ProcessProbe = .{ .name = "gh", .spawn_error = error.AccessDenied };
    var slow: ProcessProbe = .{ .name = "gh" };
    slow.stopped.store(true, .release);
    var no_result: ProcessProbe = .{ .name = "gh" };
    var signalled: ProcessProbe = .{ .name = "gh", .term = .{ .signal = .SEGV } };
    var usable: ProcessProbe = .{ .name = "gh", .term = .{ .exited = 0 } };
    var signed_out: ProcessProbe = .{ .name = "gh", .term = .{ .exited = gh_auth_required } };
    var other: ProcessProbe = .{ .name = "gh", .term = .{ .exited = 1 } };
    for ([_]*ProcessProbe{ &not_found, &cannot_start, &slow, &no_result, &signalled, &usable, &signed_out, &other }) |probe| {
        var checks: std.ArrayList(Check) = .empty;
        defer freeChecks(alloc, &checks);
        try ghCheck(&checks, alloc, probe, 5_000);
        try std.testing.expectEqual(@as(usize, 1), checks.items.len);
    }
}

test "the gh check that runs out of memory at any allocation leaks nothing, however gh ended" {
    const testing_allocator = @import("../shared/testing_allocator.zig");
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, checkEveryGhOutcome, .{});
}

test "a check killed at the deadline takes with it what it started in a group of its own" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    const pid_file = try std.Io.Dir.path.join(alloc, &.{ dir, "server.pid" });
    defer alloc.free(pid_file);
    // Like a child and a server it starts: the server moves to a
    // group of its own, ignores SIGTERM and holds the pipe, and the child
    // waits on it. It ignores SIGHUP too: the kernel hangs up a stopped
    // process in a group that its parent's death orphans, which would end it
    // without fx's own kill of what a check started outside its group, and
    // this test must prove that kill.
    const script = "perl -MPOSIX -e '$SIG{HUP} = \"IGNORE\"; $SIG{TERM} = \"IGNORE\"; POSIX::setpgid(0, 0); open(F, \">\", $ARGV[0]) or exit 1; print F $$; close F; sleep 20' \"$0\" & wait";
    var waiters: std.Io.Group = .init;
    const probe = try ProcessProbe.create(alloc, "server", &.{ "/bin/sh", "-c", script, pid_file });
    const server = try spawnAwaitingPid(alloc, probe, &waiters, tmp.dir, "server.pid");
    var server_alive = true;
    defer if (server_alive) std.posix.kill(server, .KILL) catch {};
    const started = io_mod.milliTimestamp();
    try std.testing.expect(wait(started + 50, null, &.{probe}, &waiters, &terminal_open) == null);
    // The pipe closed with the server, so no waiter needed the grace.
    try std.testing.expect(io_mod.milliTimestamp() - started < 50 + reap_grace_ms);
    try std.testing.expect(probe.stopped.load(.acquire));
    var gone = false;
    for (0..200) |_| {
        if (!try process_tree.processIsAlive(alloc, server)) {
            server_alive = false;
            gone = true;
            break;
        }
        io_mod.sleep(5 * std.time.ns_per_ms);
    }
    try std.testing.expect(gone);
}

/// How long a test waits for a stop path that may block before its watchdog
/// kills what the test started. A stop that works returns in about a second.
const stop_bound_ms: i64 = 10_000;

/// Kills `pids` and their groups if `disarm` has not been called `stop_bound_ms`
/// after `arm`. A check that nothing kills stays stopped by `stopTrees`, and
/// the waiter that `wait` cancels can only end when the check does, so a
/// missing kill would hang the test. It kills with `std.posix.kill` itself, so
/// a bug planted in the stop path cannot disable it.
const StopWatchdog = struct {
    pids: []const std.posix.pid_t,
    over: std.Io.Event = .unset,
    /// Written by the watchdog's thread, read after `disarm` joins it.
    fired: bool = false,
    thread: ?std.Thread = null,

    fn arm(self: *StopWatchdog) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    /// Ends the watchdog and returns whether it had to kill. Calling it again
    /// returns the same answer.
    fn disarm(self: *StopWatchdog) bool {
        self.over.set(io_mod.getIo());
        if (self.thread) |thread| thread.join();
        self.thread = null;
        return self.fired;
    }

    fn run(self: *StopWatchdog) void {
        const limit = io_mod.milliTimestamp() + stop_bound_ms;
        while (!self.over.isSet()) {
            const left = limit - io_mod.milliTimestamp();
            if (left <= 0) {
                self.fired = true;
                killStarted(self.pids);
                return;
            }
            // A timeout or a wake-up with no signal sends the loop back to the clock and the flag.
            self.over.waitTimeout(io_mod.getIo(), .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(left) } }) catch {};
        }
    }
};

/// What a test prints, with the call that was blocked and `stop_bound_ms`,
/// when its watchdog had to kill. The test prints it itself: the direct-write
/// audit lists the `std.debug.print` sites outside test blocks one by one
/// (`tests/e2e/render-lab/audit-direct-writes.ts`).
const stop_path_hung_fmt = "{s} had not returned after {d} ms, so the watchdog killed the processes it waited on: the stop path did not end them\n";

/// Kills each of `pids` and its group. A pid of 0 or 1 would signal the test's
/// own group or every process, so it is skipped (`testing_pid.group`).
fn killStarted(pids: []const std.posix.pid_t) void {
    for (pids) |pid| {
        const group = testing_pid.group(pid) catch continue;
        // A group that has already ended is what the kill is for.
        std.posix.kill(group, .KILL) catch {};
        // So is a process that has.
        std.posix.kill(pid, .KILL) catch {};
    }
}

/// Ends a check's process and its group unless its waiter has reaped it (`done`): after the reap, its pid may name
/// another process.
fn killUnreaped(pid: std.posix.pid_t, done: *const std.atomic.Value(bool)) void {
    if (!done.load(.acquire)) killStarted(&.{pid});
}

test "an ending signal while a check runs stops what started, starts nothing more, and is returned" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    defer stop_signal.store(0, .seq_cst);
    var waiters: std.Io.Group = .init;
    var processes: std.ArrayList(*ProcessProbe) = .empty;
    const first = try ProcessProbe.create(alloc, "first", &.{ "/bin/sh", "-c", "sleep 30" });
    first.spawn(&waiters, null);
    var waited = false;
    // A test that fails before the stop must not return while a waiter still reads this stack.
    errdefer if (!waited) {
        _ = wait(io_mod.milliTimestamp(), null, processes.items, &waiters, &terminal_open);
    };
    // A test that fails before `wait` ends it leaves no `sleep` behind.
    defer killUnreaped(first.pid, &first.done);
    try processes.append(alloc, first);
    // The handler's whole work, as if the signal reached it now.
    recordStopSignal(.TERM);
    try std.testing.expect(try startGh(alloc, &waiters, &processes, &terminal_open) == null);
    const started = io_mod.milliTimestamp();
    const first_pids = [_]std.posix.pid_t{first.pid};
    var watchdog: StopWatchdog = .{ .pids = &first_pids };
    try watchdog.arm();
    defer _ = watchdog.disarm();
    const stopped_by = wait(started + 60_000, null, processes.items, &waiters, &terminal_open);
    waited = true;
    try std.testing.expectEqual(std.posix.SIG.TERM, stopped_by.?);
    if (watchdog.disarm()) {
        std.debug.print(stop_path_hung_fmt, .{ "wait", stop_bound_ms });
        return error.StopPathHung;
    }
    // It stopped at the signal, not at the deadline, and never started gh.
    try std.testing.expect(io_mod.milliTimestamp() - started < reap_grace_ms);
    try std.testing.expect(first.stopped.load(.acquire));
    try std.testing.expect(first.term.? == .signal);
    try std.testing.expectEqual(@as(usize, 1), processes.items.len);
}

/// Sends the doctor trace lines a test writes to `trace.log` in `tmp`.
fn startTraceForTest(alloc: Allocator, tmp: std.testing.TmpDir) !void {
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const path = try std.Io.Dir.path.join(alloc, &.{ root, "trace.log" });
    defer alloc.free(path);
    debug_trace.resetForTest();
    try debug_trace.configureForTestWithScopes(alloc, path, "doctor");
}

/// Ends the tracing `startTraceForTest` began and returns what it wrote.
/// The caller owns it.
fn readTraceForTest(alloc: Allocator, tmp: std.testing.TmpDir) ![]u8 {
    debug_trace.shutdown();
    return tmp.dir.readFileAlloc(io_mod.getIo(), "trace.log", alloc, .limited(1 << 20));
}

test "the gh line reads only how gh repo view ended" {
    const alloc = std.testing.allocator;
    var ok: ProcessProbe = .{ .name = "gh", .term = .{ .exited = 0 } };
    var signed_out: ProcessProbe = .{ .name = "gh", .term = .{ .exited = gh_auth_required } };
    var failed: ProcessProbe = .{ .name = "gh", .term = .{ .exited = 1 } };
    var crashed: ProcessProbe = .{ .name = "gh", .term = .{ .signal = .SEGV } };
    var late: ProcessProbe = .{ .name = "gh" };
    late.stopped.store(true, .release);
    var missing: ProcessProbe = .{ .name = "gh", .spawn_error = error.FileNotFound, .done = .init(true) };
    var lost: ProcessProbe = .{ .name = "gh" };
    const see_why = "run gh repo view to see why";
    const Case = struct { probe: *const ProcessProbe, status: CheckStatus, detail: []const u8, fix: ?[]const u8 };
    for ([_]Case{
        .{ .probe = &ok, .status = .ok, .detail = "gh can use this repository", .fix = null },
        .{ .probe = &signed_out, .status = .warn, .detail = "gh is not signed in for this repository", .fix = "gh auth login" },
        .{ .probe = &failed, .status = .warn, .detail = "gh could not use this repository", .fix = see_why },
        .{ .probe = &crashed, .status = .warn, .detail = "gh repo view ended early (terminated with signal SEGV)", .fix = see_why },
        .{ .probe = &late, .status = .warn, .detail = "gh repo view did not answer in 5 s", .fix = see_why },
        .{ .probe = &missing, .status = .warn, .detail = "GitHub CLI not found on PATH; fx pr --create and fx issue --create need it", .fix = "install gh from https://cli.github.com" },
        .{ .probe = &lost, .status = .warn, .detail = "gh repo view gave no result", .fix = see_why },
    }) |case| {
        var checks: std.ArrayList(Check) = .empty;
        defer freeChecks(alloc, &checks);
        try ghCheck(&checks, alloc, case.probe, 5_000);
        try std.testing.expectEqual(@as(usize, 1), checks.items.len);
        try std.testing.expectEqual(case.status, checks.items[0].status);
        try std.testing.expectEqualStrings(case.detail, checks.items[0].detail);
        if (case.fix) |fix| try std.testing.expectEqualStrings(fix, checks.items[0].fix.?) else try std.testing.expect(checks.items[0].fix == null);
    }
    // gh never started, because a signal came first: no line.
    var checks: std.ArrayList(Check) = .empty;
    defer freeChecks(alloc, &checks);
    try ghCheck(&checks, alloc, null, 5_000);
    try std.testing.expectEqual(@as(usize, 0), checks.items.len);
}

test "the wait notice names each network check doctor started and the limit" {
    const alloc = std.testing.allocator;
    const Case = struct { waiting: Waiting, want: ?[]const u8 };
    for ([_]Case{
        .{ .waiting = .{ .provider = .gateway, .gh = .checking }, .want = "checking AI Gateway and gh (up to 5 s)...\n" },
        .{ .waiting = .{ .provider = .grok, .gh = .checking }, .want = "checking Grok and gh (up to 5 s)...\n" },
        .{ .waiting = .{}, .want = null },
    }) |case| {
        const notice = try waitNotice(alloc, case.waiting, 5_000);
        defer if (notice) |text| alloc.free(text);
        if (case.want) |want| try std.testing.expectEqualStrings(want, notice.?) else try std.testing.expect(notice == null);
    }
}

/// The entries in `dir`, for tests.
fn entryCount(dir: std.Io.Dir) !usize {
    var count: usize = 0;
    var it = dir.iterate();
    while (try it.next(io_mod.getIo())) |_| count += 1;
    return count;
}

/// The most processes one forker starts, after which it only waits for them.
/// A stop that works ends it after a few dozen; the cap bounds what a stop
/// path that never ends it, and a runner that starts the test again, can start.
const forker_start_cap: usize = 200;
const forker_start_cap_arg = std.fmt.comptimePrint("{d}", .{forker_start_cap});
const forker_rounds: usize = 5;
/// How long, all together, the processes the forkers started have to be
/// gone after the last stop. The test once gave each one this long, one
/// after the other, so no process may take longer than before.
const forker_reap_ms: i64 = 1_000;

/// Ends the forkers still running and every process still alive that one of
/// them recorded in `dir`, so a test that fails leaves none of them sleeping
/// on. A forker whose waiter has reaped it is left alone: its pid may be reused.
fn killForkerLeftovers(dir: std.Io.Dir, forkers: []const ?*ProcessProbe) void {
    for (forkers) |forker| {
        const probe = forker orelse continue;
        killUnreaped(probe.pid, &probe.done);
    }
    var it = dir.iterate();
    while (it.next(io_mod.getIo()) catch null) |entry| {
        const pid = testing_pid.parse(entry.name) catch continue;
        // A check that cannot be read is killed too: it may be alive.
        if (process_tree.processIsAlive(std.heap.c_allocator, pid) catch true) killStarted(&.{pid});
    }
}

/// What `holdUntilForkerMovesMore` waits on: the forker of the round that is
/// stopping, and the read end of the named pipe it writes a byte to for each
/// process it has moved to a group of its own. Doctor's own thread only, like
/// `ProcessProbe.stop_landed`.
var holding_forker: ?*ProcessProbe = null;
var moved_fd: std.posix.fd_t = -1;
const fifo_c = struct {
    extern "c" fn mkfifo(path: [*:0]const u8, mode: std.c.mode_t) c_int;
};
/// A byte written after the listing ended says a process was started after it
/// and has moved; the forker starts the next one only after writing it, so the
/// second byte proves the first of those.
const moves_to_wait_for: usize = 2;
/// The most the hook waits for them, far longer than a forker that runs needs.
const moves_wait_ms: i64 = 5_000;

fn movedBytesWithin(timeout_ms: i32) bool {
    var fds = [_]std.posix.pollfd{.{ .fd = moved_fd, .events = std.posix.POLL.IN, .revents = 0 }};
    return (std.posix.poll(&fds, timeout_ms) catch 0) > 0;
}

/// The `test_after_listing` hook of the forker test. It returns at once when
/// the forker is not running, as the real stop path leaves it. A stop path
/// that left it running waits here until the forker has moved two more
/// processes out of its group, so the first of them is one the listing missed.
fn holdUntilForkerMovesMore(root: std.posix.pid_t) void {
    const forker = holding_forker orelse return;
    if (forker.pid != root or forker.stop_landed) return;
    waitForMoves();
}

/// Waits, `moves_wait_ms` at most, until the process that writes to
/// `moved_fd` has moved `moves_to_wait_for` more processes out of its group.
/// Bytes from before the call are read first: they say nothing about what a
/// listing that just ended missed.
fn waitForMoves() void {
    var chunk: [64]u8 = undefined;
    // Bytes from before the listing ended say nothing about what it missed.
    while (movedBytesWithin(0)) {
        const n = std.posix.read(moved_fd, &chunk) catch return;
        if (n == 0) return;
    }
    const limit = io_mod.milliTimestamp() + moves_wait_ms;
    var moved: usize = 0;
    while (moved < moves_to_wait_for) {
        const left = limit - io_mod.milliTimestamp();
        if (left <= 0 or !movedBytesWithin(@intCast(left))) return;
        const n = std.posix.read(moved_fd, &chunk) catch return;
        // The forker and every process it started are gone.
        if (n == 0) return;
        moved += n;
    }
}

test "stopping a check that keeps starting processes in groups of their own leaves none of them" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    var forkers: [forker_rounds]?*ProcessProbe = @splat(null);
    defer killForkerLeftovers(tmp.dir, &forkers);
    test_after_listing = &holdUntilForkerMovesMore;
    defer test_after_listing = null;
    defer holding_forker = null;
    // The forker starts a process about every millisecond, records its pid,
    // moves it to a group of its own, like a server a check's child starts,
    // and writes a byte to a named pipe. It does all of that
    // itself, right after the fork, so that a byte says the process is out of
    // the group, and the pid is written first, so a process that is out of the
    // group is always one the test knows.
    //
    // The pipe is named, and the forker opens it by its path, because a child
    // cannot be handed an open descriptor: on macOS `std.process.spawn` leaves
    // it only stdin, stdout and stderr, even for a descriptor that is not
    // close-on-exec. The forker opens it without blocking, because the test
    // may die before the forker gets that far, and a blocking open would then
    // wait for a reader that never comes: with no reader the open fails, and
    // the forker ends. It clears the flag again, so its writes block as before.
    //
    // The pause bounds the storm: started as fast as the machine allows, a
    // stop that is slow to land lets thousands start, and the load they add
    // slows the stop and the exit of what it killed further, until the
    // processes fill the machine's memory. A longer pause leaves too few
    // starting at the stop to fail a stop path that lists them before it
    // stops the forker. Each ignores SIGHUP from its birth: the kernel hangs
    // up a stopped process in a group that its parent's death orphans, which
    // would end them without fx's own kill of what a check started outside
    // its group, and this test must prove that kill. The forker starts no
    // more than `$ARGV[1]` and then waits for them, so a stop path that never
    // ends it cannot start thousands, and a stop that lands late still finds a
    // check to stop.
    //
    // A stop path that does not stop the forker first loses only what the
    // forker starts between the listing and the forker's own stop, a few
    // milliseconds that a loaded machine may never give it. The hook closes
    // that gap: it holds `killTree` after the listing until the forker has
    // moved two more processes.
    const script =
        \\use Fcntl;
        \\$SIG{HUP} = "IGNORE";
        \\sysopen(W, $ARGV[2], O_WRONLY | O_NONBLOCK) or exit 1;
        \\my $flags = fcntl(W, F_GETFL, 0);
        \\defined $flags and fcntl(W, F_SETFL, $flags & ~O_NONBLOCK) or exit 1;
        \\for (1 .. $ARGV[1]) {
        \\    my $pid = fork();
        \\    exit 1 unless defined $pid;
        \\    if (!$pid) { close W; sleep 30; exit 0 }
        \\    open(F, ">", "$ARGV[0]/$pid") or exit 1;
        \\    close F;
        \\    setpgrp($pid, $pid);
        \\    syswrite(W, "x", 1);
        \\    select(undef, undef, undef, 0.001);
        \\}
        \\1 while wait() != -1;
    ;
    for (&forkers, 0..) |*forker, round| {
        var waiters: std.Io.Group = .init;
        // Made before `before` is read, so its entry is not counted as a
        // process the forker started. The read end is open, and never blocks,
        // before the forker opens the write end.
        var moved_path_buf: [std.posix.PATH_MAX]u8 = undefined;
        const moved_path = try std.mem.printSentinel(&moved_path_buf, "{s}/moved-{d}", .{ dir, round }, 0);
        if (fifo_c.mkfifo(moved_path, 0o600) != 0) return error.PipeFailed;
        defer _ = std.c.unlink(moved_path);
        const moved_read = std.c.open(moved_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
        if (moved_read < 0) return error.PipeFailed;
        defer _ = std.c.close(moved_read);
        const before = try entryCount(tmp.dir);
        const argv = [_][]const u8{ "/usr/bin/perl", "-e", script, dir, forker_start_cap_arg, moved_path };
        const probe = try ProcessProbe.create(alloc, "forker", &argv);
        probe.spawn(&waiters, null);
        forker.* = probe;
        var waited = false;
        // A test that fails before the stop must not return while a waiter still reads this stack. `wait` is not
        // used here: its stop path reaches `killTree`, whose `test_after_listing` hook holds this test's stop.
        errdefer if (!waited) {
            killUnreaped(probe.pid, &probe.done);
            waiters.cancel(io_mod.getIo());
        };
        // Once it has started one, so the stop meets it while it starts more.
        // On a loaded machine that takes longer than any fixed wait.
        const started_one = for (0..1_000) |_| {
            if (try entryCount(tmp.dir) > before) break true;
            io_mod.sleep(5 * std.time.ns_per_ms);
        } else false;
        io_mod.sleep((5 * round) * std.time.ns_per_ms);
        probe.stopped.store(true, .release);
        holding_forker = probe;
        moved_fd = moved_read;
        // Under load the stop can take longer than `stop_land_ms` to land,
        // which `stopTrees` allows; what it started must be gone either way.
        stopTrees(&.{probe});
        const forker_pids = [_]std.posix.pid_t{probe.pid};
        var watchdog: StopWatchdog = .{ .pids = &forker_pids };
        try watchdog.arm();
        defer _ = watchdog.disarm();
        waiters.cancel(io_mod.getIo());
        waited = true;
        if (watchdog.disarm()) {
            std.debug.print(stop_path_hung_fmt, .{ "cancelling the forker's waiter", stop_bound_ms });
            return error.StopPathHung;
        }
        // Only after the stop, so a test that fails here does not leave the
        // forker starting processes.
        try std.testing.expect(started_one);
        try std.testing.expect(probe.done.load(.acquire));
    }
    // Every process any round started is gone, once the system reaps it.
    const left = try recordedLeftAlive(alloc, tmp.dir);
    if (left.alive != 0) std.debug.print("{d} of the {d} processes the forkers started were still alive {d} ms after the stops\n", .{ left.alive, left.started, forker_reap_ms });
    try std.testing.expect(left.alive == 0);
    try std.testing.expect(left.started > 0);
}

/// How many processes `dir` records by pid, and how many of them are still
/// alive `forker_reap_ms` after the call, once the system has had that long
/// to reap them.
fn recordedLeftAlive(alloc: Allocator, dir: std.Io.Dir) !struct { started: usize, alive: usize } {
    var started: usize = 0;
    var alive: usize = 0;
    const reap_limit = io_mod.milliTimestamp() + forker_reap_ms;
    var it = dir.iterate();
    while (try it.next(io_mod.getIo())) |entry| {
        const pid = testing_pid.parse(entry.name) catch continue;
        started += 1;
        while (try process_tree.processIsAlive(alloc, pid)) {
            if (io_mod.milliTimestamp() >= reap_limit) {
                alive += 1;
                break;
            }
            io_mod.sleep(5 * std.time.ns_per_ms);
        }
    }
    return .{ .started = started, .alive = alive };
}

/// Rounds of the late-stop test, each with a check of its own. A stop path
/// that does not wait for its stops to land loses a process in each round in
/// which it lists the tree while the owner still runs.
const late_stop_rounds: usize = 10;
/// How many processes the owner of one round starts once resumed, before it
/// stops itself: the stop that lands late.
const late_start_count: usize = 50;
const late_start_count_arg = std.fmt.comptimePrint("{d}", .{late_start_count});

/// What `landLate` and `holdWhileOwnerRuns` look in: the late-stop test's
/// folder and its round. Doctor's own thread only, like `holding_forker`.
var late_owner_dir: ?std.Io.Dir = null;
var late_round: usize = 0;
/// Whether `landLate` has let this round's owner run.
var late_stop_fired = false;

/// The pid of the owner of round `round`, from the file it names after
/// itself in `dir`, or null before it has written it.
fn lateOwnerPid(dir: std.Io.Dir, round: usize) ?std.posix.pid_t {
    var prefix_buf: [32]u8 = undefined;
    const prefix = std.mem.print(&prefix_buf, "owner-{d}-", .{round}) catch return null;
    var it = dir.iterate();
    while (it.next(io_mod.getIo()) catch null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, prefix)) continue;
        return testing_pid.parse(entry.name[prefix.len..]) catch null;
    }
    return null;
}

/// The `test_after_stop` hook of the late-stop test. It undoes the stop that
/// `killTree` just sent the owner, which then starts `late_start_count`
/// processes and stops itself, as a stop that lands late does. It runs once
/// a round.
fn landLate(root: std.posix.pid_t) void {
    _ = root;
    if (late_stop_fired) return;
    const dir = late_owner_dir orelse return;
    const owner = lateOwnerPid(dir, late_round) orelse return;
    late_stop_fired = true;
    std.posix.kill(owner, .CONT) catch return;
}

/// The `test_after_relisting` hook of the late-stop test. It returns at once
/// when the owner has stopped, as a stop path that waits for its stops leaves
/// it. A stop path that listed while the owner still ran waits here until the
/// owner has moved two more processes (`waitForMoves`), so the first of them
/// is one the listing missed.
fn holdWhileOwnerRuns(root: std.posix.pid_t) void {
    _ = root;
    const dir = late_owner_dir orelse return;
    const owner = lateOwnerPid(dir, late_round) orelse return;
    if (process_tree.processIsStopped(std.heap.c_allocator, owner) catch true) return;
    waitForMoves();
}

test "a process a check started whose stop lands late leaves none of what it starts" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    var checks: [late_stop_rounds]?*ProcessProbe = @splat(null);
    defer killForkerLeftovers(tmp.dir, &checks);
    test_after_stop = &landLate;
    defer test_after_stop = null;
    test_after_relisting = &holdWhileOwnerRuns;
    defer test_after_relisting = null;
    defer late_owner_dir = null;
    defer moved_fd = -1;
    // The check starts an owner in a session of its own, as a child that
    // starts a helper calling setsid does, and waits. A session of
    // its own keeps the kernel from resuming the stopped owner when the
    // check's death would orphan its group. The owner records its pid, names
    // a file after itself, writes a byte to the round's named pipe, opened as
    // in the forker test, and idles until it is resumed after a stop. Then it
    // starts `$ARGV[1]` processes as fast as it can, each recorded before the
    // owner moves it to a group of its own and writes a byte, like the
    // servers the owner starts for the other checks, so a process out of the
    // owner's group is always one the test knows; and it stops itself. Each
    // ignores SIGHUP from its birth, as in the forker test, so only doctor's
    // kill ends what it started.
    const script =
        \\use POSIX ();
        \\use Fcntl;
        \\$SIG{HUP} = "IGNORE";
        \\my $go = 0;
        \\my $owner = fork();
        \\exit 1 unless defined $owner;
        \\if (!$owner) {
        \\    $SIG{CONT} = sub { $go = 1 };
        \\    POSIX::setsid() or exit 1;
        \\    sysopen(W, $ARGV[3], O_WRONLY | O_NONBLOCK) or exit 1;
        \\    my $flags = fcntl(W, F_GETFL, 0);
        \\    defined $flags and fcntl(W, F_SETFL, $flags & ~O_NONBLOCK) or exit 1;
        \\    open(F, ">", "$ARGV[0]/$$") or exit 1;
        \\    close F;
        \\    open(F, ">", "$ARGV[0]/owner-$ARGV[2]-$$") or exit 1;
        \\    close F;
        \\    syswrite(W, "r", 1);
        \\    select(undef, undef, undef, 0.005) until $go;
        \\    for (1 .. $ARGV[1]) {
        \\        my $pid = fork();
        \\        exit 1 unless defined $pid;
        \\        if (!$pid) { close W; sleep 30; exit 0 }
        \\        open(F, ">", "$ARGV[0]/$pid") or exit 1;
        \\        close F;
        \\        setpgrp($pid, $pid);
        \\        syswrite(W, "x", 1);
        \\    }
        \\    kill 'STOP', $$;
        \\    1 while wait() != -1;
        \\    exit 0;
        \\}
        \\1 while wait() != -1;
    ;
    for (&checks, 0..) |*check, round| {
        var waiters: std.Io.Group = .init;
        var moved_path_buf: [std.posix.PATH_MAX]u8 = undefined;
        const moved_path = try std.mem.printSentinel(&moved_path_buf, "{s}/late-moved-{d}", .{ dir, round }, 0);
        if (fifo_c.mkfifo(moved_path, 0o600) != 0) return error.PipeFailed;
        defer _ = std.c.unlink(moved_path);
        const moved_read = std.c.open(moved_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
        if (moved_read < 0) return error.PipeFailed;
        defer _ = std.c.close(moved_read);
        moved_fd = moved_read;
        late_owner_dir = tmp.dir;
        late_round = round;
        late_stop_fired = false;
        var round_buf: [16]u8 = undefined;
        const round_arg = try std.mem.print(&round_buf, "{d}", .{round});
        const argv = [_][]const u8{ "/usr/bin/perl", "-e", script, dir, late_start_count_arg, round_arg, moved_path };
        const probe = try ProcessProbe.create(alloc, "late-owner", &argv);
        probe.spawn(&waiters, null);
        check.* = probe;
        var waited = false;
        // A test that fails before the stop must not return while a waiter
        // still reads this stack.
        errdefer if (!waited) {
            killUnreaped(probe.pid, &probe.done);
            waiters.cancel(io_mod.getIo());
        };
        // Once the owner is in its session and idles, so the first listing
        // finds it: it writes its first byte then.
        var ready_byte: [1]u8 = undefined;
        const ready = movedBytesWithin(@intCast(moves_wait_ms)) and (std.posix.read(moved_fd, &ready_byte) catch 0) == 1;
        probe.stopped.store(true, .release);
        stopTrees(&.{probe});
        waiters.cancel(io_mod.getIo());
        waited = true;
        try std.testing.expect(ready);
        // The stop path found the owner and stopped it, so the hook ran.
        try std.testing.expect(late_stop_fired);
        try std.testing.expect(probe.done.load(.acquire));
    }
    // Every process any owner started is gone, once the system reaps it.
    const left = try recordedLeftAlive(alloc, tmp.dir);
    if (left.alive != 0) std.debug.print("{d} of the {d} processes the late owners started were still alive {d} ms after the stops\n", .{ left.alive, left.started, forker_reap_ms });
    try std.testing.expect(left.alive == 0);
    // The owners, and at least one process an owner started once resumed.
    try std.testing.expect(left.started > late_stop_rounds);
}

fn unreadableState(pid: std.posix.pid_t) anyerror!bool {
    _ = pid;
    return error.ProcessIdentityUnavailable;
}

fn stoppedState(pid: std.posix.pid_t) anyerror!bool {
    _ = pid;
    return true;
}

test "a process whose state cannot be read counts as running until the stop wait ends" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const io = io_mod.getIo();
    var child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sleep", "30" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
    defer child.kill(io);
    var tree = try process_tree.Tracker.init(std.heap.c_allocator);
    defer tree.deinit();
    // This test's own children, the sleep among them, and the test's own
    // process, their root, which the wait counts too.
    try tree.refresh(std.c.getpid());
    var listed: usize = 1;
    for (tree.processes.items) |process| {
        if (!process.exited) listed += 1;
    }
    try std.testing.expect(listed > 1);
    defer test_stop_probe = null;
    test_stop_probe = &stoppedState;
    try std.testing.expectEqual(@as(usize, 0), waitForStops(&tree));
    test_stop_probe = &unreadableState;
    const started = io_mod.milliTimestamp();
    try std.testing.expectEqual(listed, waitForStops(&tree));
    try std.testing.expect(io_mod.milliTimestamp() - started >= stop_land_ms);
}

test "a probe keeps no argv once spawn has tried the start" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var waiters: std.Io.Group = .init;
    const cases = [_]struct { program: []const u8, starts: bool }{
        .{ .program = "/bin/sh", .starts = true },
        .{ .program = "/nonexistent/fx-doctor-probe", .starts = false },
    };
    for (cases) |case| {
        // Each round's argv is gone after it, as a caller's stack argv is
        // once its function returns.
        const argv = [_][]const u8{ case.program, "-c", "exit 0" };
        const probe = try ProcessProbe.create(alloc, "argv", &argv);
        defer alloc.destroy(probe);
        probe.spawn(&waiters, null);
        _ = wait(io_mod.milliTimestamp() + 5_000, null, &.{probe}, &waiters, &terminal_open);
        try std.testing.expectEqual(case.starts, probe.spawn_error == null);
        try std.testing.expectEqual(@as(usize, 0), probe.argv.len);
    }
}

test "a stop round whose stops have not all landed says how many in the trace, and one whose stops landed says nothing" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    const io = io_mod.getIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    // A shell starts a sleep and writes a byte to a named pipe, so the tree
    // has one process besides its root once the byte comes.
    var ready_path_buf: [std.posix.PATH_MAX]u8 = undefined;
    const ready_path = try std.mem.printSentinel(&ready_path_buf, "{s}/ready", .{dir}, 0);
    if (fifo_c.mkfifo(ready_path, 0o600) != 0) return error.PipeFailed;
    const ready = std.c.open(ready_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
    if (ready < 0) return error.PipeFailed;
    defer _ = std.c.close(ready);
    var child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sh", "-c", "sleep 30 & printf x > \"$1\"; wait", "sh", ready_path }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
    defer child.kill(io);
    var fds = [_]std.posix.pollfd{.{ .fd = ready, .events = std.posix.POLL.IN, .revents = 0 }};
    if ((try std.posix.poll(&fds, 5_000)) == 0) return error.TestShellNeverStarted;
    const root = child.id.?;
    var tree = try process_tree.Tracker.init(alloc);
    defer tree.deinit();
    // The rounds below stop the sleep; the kill ends it before the shell's.
    defer _ = tree.signalAll(.KILL);
    try tree.refresh(root);
    try std.testing.expectEqual(@as(usize, 1), tree.processes.items.len);

    try startTraceForTest(alloc, tmp);
    defer debug_trace.resetForTest();
    defer test_stop_probe = null;
    test_stop_probe = &stoppedState;
    try std.testing.expectEqual(StopRounds.settled, stopUntilNoneNew(&tree, root));
    test_stop_probe = &unreadableState;
    try std.testing.expectEqual(StopRounds.settled, stopUntilNoneNew(&tree, root));

    const trace = try readTraceForTest(alloc, tmp);
    defer alloc.free(trace);
    var line_buf: [160]u8 = undefined;
    // The shell, the root, and its sleep: neither reads as stopped.
    const line = try std.mem.print(&line_buf, "check {d}: 2 of the processes it started had not stopped after {d} ms; listing them again anyway", .{ root, stop_land_ms });
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, trace, line));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, trace, "had not stopped after"));
}

/// The forkers of round `round` that the second-round test's owner started,
/// from the files it names after each in `dir`.
fn lateForkerPids(dir: std.Io.Dir, round: usize, out: []std.posix.pid_t) []const std.posix.pid_t {
    var prefix_buf: [32]u8 = undefined;
    const prefix = std.mem.print(&prefix_buf, "forker-{d}-", .{round}) catch return out[0..0];
    var n: usize = 0;
    var it = dir.iterate();
    while (it.next(io_mod.getIo()) catch null) |entry| {
        if (n == out.len) break;
        if (!std.mem.startsWith(u8, entry.name, prefix)) continue;
        out[n] = testing_pid.parse(entry.name[prefix.len..]) catch continue;
        n += 1;
    }
    return out[0..n];
}

/// The `test_after_relisting` hook of the second-round test. When a forker
/// still runs at a listing, it waits until the forkers have moved two more
/// processes (`waitForMoves`), which only a later listing can find.
fn holdWhileForkersRun(root: std.posix.pid_t) void {
    _ = root;
    const dir = late_owner_dir orelse return;
    var buf: [8]std.posix.pid_t = undefined;
    const forkers = lateForkerPids(dir, late_round, &buf);
    const running = for (forkers) |forker| {
        if (!(process_tree.processIsStopped(std.heap.c_allocator, forker) catch true)) break true;
    } else false;
    if (running) waitForMoves();
}

/// The `test_after_stop` hook of the round-limit test: it resumes the owner
/// after every stop, so each round finds the processes it started since.
fn landEveryRound(root: std.posix.pid_t) void {
    _ = root;
    const dir = late_owner_dir orelse return;
    const owner = lateOwnerPid(dir, late_round) orelse return;
    std.posix.kill(owner, .CONT) catch return;
}

/// Starts the late-stop tests' check with `script` for round `round`, with the
/// round's named pipe at `moved_path`.
fn startLateCheck(alloc: Allocator, waiters: *std.Io.Group, dir: []const u8, script: []const u8, count_arg: []const u8, round: usize, moved_path: [:0]const u8) !*ProcessProbe {
    var round_buf: [16]u8 = undefined;
    const round_arg = try std.mem.print(&round_buf, "{d}", .{round});
    const argv = [_][]const u8{ "/usr/bin/perl", "-e", script, dir, count_arg, round_arg, moved_path };
    const probe = try ProcessProbe.create(alloc, "late-owner", &argv);
    probe.spawn(waiters, null);
    return probe;
}

/// The owner of the second-round test, as in the late-stop test, except that
/// once resumed it starts three forkers in groups of their own, each recorded
/// first and named in a file. Each forker starts up to `$ARGV[1]` processes,
/// one about every millisecond, as the forker test's does, and writes a byte
/// for each. Then the owner stops itself.
const forkers_script =
    \\use POSIX ();
    \\use Fcntl;
    \\$SIG{HUP} = "IGNORE";
    \\my $go = 0;
    \\my $owner = fork();
    \\exit 1 unless defined $owner;
    \\if (!$owner) {
    \\    $SIG{CONT} = sub { $go = 1 };
    \\    POSIX::setsid() or exit 1;
    \\    sysopen(W, $ARGV[3], O_WRONLY | O_NONBLOCK) or exit 1;
    \\    my $flags = fcntl(W, F_GETFL, 0);
    \\    defined $flags and fcntl(W, F_SETFL, $flags & ~O_NONBLOCK) or exit 1;
    \\    open(F, ">", "$ARGV[0]/$$") or exit 1;
    \\    close F;
    \\    open(F, ">", "$ARGV[0]/owner-$ARGV[2]-$$") or exit 1;
    \\    close F;
    \\    syswrite(W, "r", 1);
    \\    select(undef, undef, undef, 0.005) until $go;
    \\    for (1 .. 3) {
    \\        my $forker = fork();
    \\        exit 1 unless defined $forker;
    \\        if (!$forker) {
    \\            $SIG{CONT} = "DEFAULT";
    \\            for (1 .. $ARGV[1]) {
    \\                my $pid = fork();
    \\                exit 1 unless defined $pid;
    \\                if (!$pid) { close W; sleep 30; exit 0 }
    \\                open(F, ">", "$ARGV[0]/$pid") or exit 1;
    \\                close F;
    \\                setpgrp($pid, $pid);
    \\                syswrite(W, "x", 1);
    \\                select(undef, undef, undef, 0.001);
    \\            }
    \\            1 while wait() != -1;
    \\            exit 0;
    \\        }
    \\        open(F, ">", "$ARGV[0]/$forker") or exit 1;
    \\        close F;
    \\        open(F, ">", "$ARGV[0]/forker-$ARGV[2]-$forker") or exit 1;
    \\        close F;
    \\        setpgrp($forker, $forker);
    \\    }
    \\    kill 'STOP', $$;
    \\    1 while wait() != -1;
    \\    exit 0;
    \\}
    \\1 while wait() != -1;
;

/// The owner of the round-limit test: each time it is resumed, it starts
/// three processes in groups of their own, recorded first, and stops itself,
/// up to `$ARGV[1]` times.
const batches_script =
    \\use POSIX ();
    \\use Fcntl;
    \\$SIG{HUP} = "IGNORE";
    \\my $go = 0;
    \\my $owner = fork();
    \\exit 1 unless defined $owner;
    \\if (!$owner) {
    \\    $SIG{CONT} = sub { $go = 1 };
    \\    POSIX::setsid() or exit 1;
    \\    sysopen(W, $ARGV[3], O_WRONLY | O_NONBLOCK) or exit 1;
    \\    my $flags = fcntl(W, F_GETFL, 0);
    \\    defined $flags and fcntl(W, F_SETFL, $flags & ~O_NONBLOCK) or exit 1;
    \\    open(F, ">", "$ARGV[0]/$$") or exit 1;
    \\    close F;
    \\    open(F, ">", "$ARGV[0]/owner-$ARGV[2]-$$") or exit 1;
    \\    close F;
    \\    syswrite(W, "r", 1);
    \\    for (1 .. $ARGV[1]) {
    \\        select(undef, undef, undef, 0.005) until $go;
    \\        $go = 0;
    \\        for (1 .. 3) {
    \\            my $pid = fork();
    \\            exit 1 unless defined $pid;
    \\            if (!$pid) { close W; sleep 30; exit 0 }
    \\            open(F, ">", "$ARGV[0]/$pid") or exit 1;
    \\            close F;
    \\            setpgrp($pid, $pid);
    \\            syswrite(W, "x", 1);
    \\        }
    \\        kill 'STOP', $$;
    \\    }
    \\    1 while wait() != -1;
    \\    exit 0;
    \\}
    \\1 while wait() != -1;
;

test "processes that a process found after the first stop starts are found in a later round" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    var checks: [3]?*ProcessProbe = @splat(null);
    defer killForkerLeftovers(tmp.dir, &checks);
    test_after_stop = &landLate;
    defer test_after_stop = null;
    test_after_relisting = &holdWhileForkersRun;
    defer test_after_relisting = null;
    defer late_owner_dir = null;
    defer moved_fd = -1;
    for (&checks, 0..) |*check, round| {
        var waiters: std.Io.Group = .init;
        var moved_path_buf: [std.posix.PATH_MAX]u8 = undefined;
        const moved_path = try std.mem.printSentinel(&moved_path_buf, "{s}/forkers-moved-{d}", .{ dir, round }, 0);
        if (fifo_c.mkfifo(moved_path, 0o600) != 0) return error.PipeFailed;
        defer _ = std.c.unlink(moved_path);
        const moved_read = std.c.open(moved_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
        if (moved_read < 0) return error.PipeFailed;
        defer _ = std.c.close(moved_read);
        moved_fd = moved_read;
        late_owner_dir = tmp.dir;
        late_round = round;
        late_stop_fired = false;
        const probe = try startLateCheck(alloc, &waiters, dir, forkers_script, "100", round, moved_path);
        check.* = probe;
        var waited = false;
        errdefer if (!waited) {
            killUnreaped(probe.pid, &probe.done);
            waiters.cancel(io_mod.getIo());
        };
        var ready_byte: [1]u8 = undefined;
        const ready = movedBytesWithin(@intCast(moves_wait_ms)) and (std.posix.read(moved_fd, &ready_byte) catch 0) == 1;
        probe.stopped.store(true, .release);
        stopTrees(&.{probe});
        waiters.cancel(io_mod.getIo());
        waited = true;
        try std.testing.expect(ready);
        try std.testing.expect(late_stop_fired);
        try std.testing.expect(probe.done.load(.acquire));
    }
    const left = try recordedLeftAlive(alloc, tmp.dir);
    if (left.alive != 0) std.debug.print("{d} of the {d} processes the forkers started were still alive {d} ms after the stops\n", .{ left.alive, left.started, forker_reap_ms });
    try std.testing.expect(left.alive == 0);
    // Each round's owner and forkers, and more.
    try std.testing.expect(left.started > 4 * checks.len);
}

test "the stop rounds end at their limit when every round finds more, and the stop still leaves nothing" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(dir);
    var checks: [1]?*ProcessProbe = @splat(null);
    defer killForkerLeftovers(tmp.dir, &checks);
    defer test_after_stop = null;
    defer late_owner_dir = null;
    defer moved_fd = -1;
    var waiters: std.Io.Group = .init;
    var moved_path_buf: [std.posix.PATH_MAX]u8 = undefined;
    const moved_path = try std.mem.printSentinel(&moved_path_buf, "{s}/batches-moved", .{dir}, 0);
    if (fifo_c.mkfifo(moved_path, 0o600) != 0) return error.PipeFailed;
    defer _ = std.c.unlink(moved_path);
    const moved_read = std.c.open(moved_path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
    if (moved_read < 0) return error.PipeFailed;
    defer _ = std.c.close(moved_read);
    moved_fd = moved_read;
    late_owner_dir = tmp.dir;
    late_round = 0;
    const resumes = std.fmt.comptimePrint("{d}", .{2 * max_stop_rounds});
    const probe = try startLateCheck(alloc, &waiters, dir, batches_script, resumes, 0, moved_path);
    checks[0] = probe;
    var waited = false;
    errdefer if (!waited) {
        killUnreaped(probe.pid, &probe.done);
        waiters.cancel(io_mod.getIo());
    };
    var ready_byte: [1]u8 = undefined;
    try std.testing.expect(movedBytesWithin(@intCast(moves_wait_ms)) and (std.posix.read(moved_fd, &ready_byte) catch 0) == 1);
    var tree = try process_tree.Tracker.init(alloc);
    defer tree.deinit();
    try tree.refresh(probe.pid);
    test_after_stop = &landEveryRound;
    const rounds = stopUntilNoneNew(&tree, probe.pid);
    test_after_stop = null;
    try std.testing.expectEqual(StopRounds.kept_growing, rounds);
    // Doctor's own stop then ends the check with everything it found.
    probe.stopped.store(true, .release);
    stopTrees(&.{probe});
    waiters.cancel(io_mod.getIo());
    waited = true;
    try std.testing.expect(probe.done.load(.acquire));
    const left = try recordedLeftAlive(alloc, tmp.dir);
    if (left.alive != 0) std.debug.print("{d} of the {d} processes the owner started were still alive {d} ms after the stop\n", .{ left.alive, left.started, forker_reap_ms });
    try std.testing.expect(left.alive == 0);
    // The owner, and a batch for each round.
    try std.testing.expect(left.started >= 1 + 3 * max_stop_rounds);
}

test "a check whose waiter has reaped it is not signalled again, and one it has not is ended" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const io = io_mod.getIo();
    // This test's own `sleep`, which it reaps itself, stands in for the check: its pid stays its own until then.
    for ([_]bool{ true, false }) |reaped| {
        var child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sleep", "30" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
        const pid = child.id.?;
        var done: std.atomic.Value(bool) = .init(reaped);
        killUnreaped(pid, &done);
        // SIGTERM goes after any signal `killUnreaped` sent, so the signal the child ended by says which came first.
        std.posix.kill(pid, .TERM) catch {};
        const term = try child.wait(io);
        try std.testing.expect(term == .signal);
        try std.testing.expectEqual(if (reaped) std.posix.SIG.TERM else std.posix.SIG.KILL, term.signal);
    }
}

test "a check that has already exited does not hold up the stop of the others" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const alloc = std.heap.c_allocator;
    const io = io_mod.getIo();
    // No waiter reaps it, so it stays a zombie that can start nothing.
    var exited: ProcessProbe = .{ .name = "exited" };
    exited.child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sh", "-c", "exit 0" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
    exited.pid = exited.child.id.?;
    defer _ = exited.child.wait(io) catch {};
    for (0..1_000) |_| {
        if (!try process_tree.processIsAlive(alloc, exited.pid)) break;
        io_mod.sleep(std.time.ns_per_ms);
    }
    const started = io_mod.milliTimestamp();
    stopTrees(&.{&exited});
    try std.testing.expect(exited.stop_landed);
    try std.testing.expect(io_mod.milliTimestamp() - started < stop_land_ms);
}

test "a check holds at the process door once a close saved" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    const HeldCheck = struct {
        fn run() void {
            const alloc = std.heap.c_allocator;
            var waiters: std.Io.Group = .init;
            // Only whether the start held counts.
            const probe = ProcessProbe.create(alloc, "held", &.{ "/bin/sh", "-c", "exit 0" }) catch return;
            defer alloc.destroy(probe);
            probe.spawn(&waiters, null);
            _ = wait(io_mod.milliTimestamp() + 5_000, null, &.{probe}, &waiters, &terminal_open);
        }
    };
    try std.testing.expect(try testing_close_hold.heldAfterSave(HeldCheck.run, .{}));
}
