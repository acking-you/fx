const std = @import("std");
const builtin = @import("builtin");
const child_env = @import("../child_env/child_env.zig");
const command_runner = @import("command_runner.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const pseudo_terminal = @import("pseudo_terminal.zig");
const command_contract = @import("command_contract.zig");
const command_artifact = @import("command_artifact.zig");
const exec_mode = @import("exec_mode.zig");
const session_child_store = @import("../session/session_child_store.zig");
const shell_resolver = @import("exec_shell.zig");
const text_utils = @import("../shared/text_utils.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

const WindowsJob = if (builtin.target.os.tag == .windows) struct {
    const windows = std.os.windows;
    const job_object_extended_limit_information: c_int = 9;
    const job_object_limit_kill_on_job_close: windows.DWORD = 0x00002000;
    const resume_thread_failed: windows.DWORD = std.math.maxInt(windows.DWORD);

    const BasicLimitInformation = extern struct {
        per_process_user_time_limit: windows.LARGE_INTEGER = 0,
        per_job_user_time_limit: windows.LARGE_INTEGER = 0,
        limit_flags: windows.DWORD = 0,
        minimum_working_set_size: windows.SIZE_T = 0,
        maximum_working_set_size: windows.SIZE_T = 0,
        active_process_limit: windows.DWORD = 0,
        affinity: windows.ULONG_PTR = 0,
        priority_class: windows.DWORD = 0,
        scheduling_class: windows.DWORD = 0,
    };

    const IoCounters = extern struct {
        read_operation_count: u64 = 0,
        write_operation_count: u64 = 0,
        other_operation_count: u64 = 0,
        read_transfer_count: u64 = 0,
        write_transfer_count: u64 = 0,
        other_transfer_count: u64 = 0,
    };

    const ExtendedLimitInformation = extern struct {
        basic_limit_information: BasicLimitInformation = .{},
        io_info: IoCounters = .{},
        process_memory_limit: windows.SIZE_T = 0,
        job_memory_limit: windows.SIZE_T = 0,
        peak_process_memory_used: windows.SIZE_T = 0,
        peak_job_memory_used: windows.SIZE_T = 0,
    };

    handle: ?windows.HANDLE = null,

    fn create(process_handle: windows.HANDLE) !WindowsJob {
        const handle = CreateJobObjectW(null, null) orelse return error.JobObjectCreateFailed;
        errdefer windows.CloseHandle(handle);

        var limits = ExtendedLimitInformation{};
        limits.basic_limit_information.limit_flags = job_object_limit_kill_on_job_close;
        if (SetInformationJobObject(
            handle,
            job_object_extended_limit_information,
            &limits,
            @sizeOf(ExtendedLimitInformation),
        ) == .FALSE) return error.JobObjectConfigureFailed;
        if (AssignProcessToJobObject(handle, process_handle) == .FALSE)
            return error.JobObjectAssignFailed;
        return .{ .handle = handle };
    }

    fn resumeChild(_: WindowsJob, thread_handle: windows.HANDLE) !void {
        if (ResumeThread(thread_handle) == resume_thread_failed)
            return error.ProcessResumeFailed;
    }

    fn terminate(self: WindowsJob) void {
        if (self.handle) |handle| _ = TerminateJobObject(handle, 1);
    }

    fn deinit(self: *WindowsJob) void {
        if (self.handle) |handle| windows.CloseHandle(handle);
        self.handle = null;
    }

    extern "kernel32" fn CreateJobObjectW(
        attributes: ?*windows.SECURITY_ATTRIBUTES,
        name: ?windows.LPCWSTR,
    ) callconv(.winapi) ?windows.HANDLE;
    extern "kernel32" fn SetInformationJobObject(
        job: windows.HANDLE,
        info_class: c_int,
        info: *const anyopaque,
        info_len: windows.DWORD,
    ) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn AssignProcessToJobObject(
        job: windows.HANDLE,
        process: windows.HANDLE,
    ) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn TerminateJobObject(
        job: windows.HANDLE,
        exit_code: windows.UINT,
    ) callconv(.winapi) windows.BOOL;
    extern "kernel32" fn ResumeThread(thread: windows.HANDLE) callconv(.winapi) windows.DWORD;
} else struct {};

const WindowsProcessProbe = if (builtin.target.os.tag == .windows) struct {
    const windows = std.os.windows;
    const synchronize: windows.DWORD = 0x00100000;
    const wait_object_0: windows.DWORD = 0;

    fn exited(pid: windows.DWORD) bool {
        const handle = OpenProcess(synchronize, .FALSE, pid) orelse return true;
        defer windows.CloseHandle(handle);
        return WaitForSingleObject(handle, 0) == wait_object_0;
    }

    extern "kernel32" fn OpenProcess(
        desired_access: windows.DWORD,
        inherit_handle: windows.BOOL,
        process_id: windows.DWORD,
    ) callconv(.winapi) ?windows.HANDLE;
    extern "kernel32" fn WaitForSingleObject(
        handle: windows.HANDLE,
        milliseconds: windows.DWORD,
    ) callconv(.winapi) windows.DWORD;
} else struct {};

/// The process lifetime used by the model-facing Unified Exec tools.  The
/// manager owns processes independently from a worker turn: a short command
/// is returned inline, while a command that outlives its yield window remains
/// addressable by its numeric id through write_stdin.
pub const Manager = struct {
    const max_processes: usize = 64;
    const ProcessIdentity = struct { id: u64, generation: u64 };

    mutex: std.Io.Mutex = .init,
    lifecycle_mutex: std.Io.Mutex = .init,
    processes: std.AutoHashMap(u64, *Process),
    event_mutex: std.Io.Mutex = .init,
    lifecycle_events: std.ArrayList(LifecycleEvent) = .empty,
    next_chunk_id: std.atomic.Value(u64) = .init(1),
    next_id: u64 = 1,
    generation: u64 = 1,
    pending_processes: usize = 0,
    active_operations: usize = 0,
    resetting: bool = false,
    stopping: bool = false,
    alloc: Allocator,

    pub fn init(alloc: Allocator) Manager {
        return .{ .processes = std.AutoHashMap(u64, *Process).init(alloc), .alloc = alloc };
    }

    pub fn deinit(self: *Manager) void {
        self.stopAll(true);
        self.event_mutex.lockUncancelable(io_mod.getIo());
        for (self.lifecycle_events.items) |*event| event.deinit(self.alloc);
        self.lifecycle_events.deinit(self.alloc);
        self.event_mutex.unlock(io_mod.getIo());
        self.processes.deinit();
    }

    /// Stops every process still owned by the manager without making the
    /// manager unusable. ACP session changes call this so a process ID from a
    /// previous session cannot be reused against the newly active session.
    pub fn terminateAll(self: *Manager) void {
        self.stopAll(false);
    }

    pub fn supported() bool {
        return std.process.can_spawn and builtin.target.os.tag != .wasi;
    }

    pub const ExecRequest = struct {
        command: []const u8,
        cwd: []const u8,
        shell: []const u8 = if (builtin.target.os.tag == .windows)
            "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
        else
            "/bin/sh",
        login: bool = false,
        tty: bool = false,
        yield_time_ms: u64 = 10_000,
        max_output_tokens: ?u64 = null,
        command_artifact_capability: ?*session_child_store.SessionChildCapability = null,
        command_artifact_dir: ?[]const u8 = null,
        command_artifact_threshold: usize = 0,
        output_sink: ?OutputSink = null,
        cancel_flag: ?*const std.atomic.Value(bool) = null,
        mode: exec_mode.Mode = .codex,
        /// fork(byok): where the agent that runs the command runs, for the
        /// variables `child_env` gives the command, as `run_command` gives
        /// its commands. Borrowed for the call.
        identity: child_env.Identity = .{},
        /// fork(byok): variables set after `child_env`'s, such as the `fxtool`
        /// bridge's (`tool_bridge` `Registration.environment`). Borrowed for
        /// the call.
        extra_environment: []const command_runner.EnvironmentVariable = &.{},
        /// fork(byok): a folder put on the command's `PATH`, such as the one
        /// that holds `fxtool`. Borrowed for the call.
        path_folder: ?PathFolder = null,
        /// fork(byok): told once when the command's shell has ended, on every
        /// path, also when the command never starts, so access lent to the
        /// command ends with it (`tool_bridge` `commandEnded`).
        end_notice: ?EndNotice = null,
    };

    /// fork(byok): `notify(id)` runs once, on whichever thread sees the end.
    pub const EndNotice = struct {
        id: u64,
        notify: *const fn (id: u64) void,
    };

    pub const WriteRequest = struct {
        process_id: u64,
        chars: []const u8 = "",
        yield_time_ms: u64 = 250,
        max_output_tokens: ?u64 = null,
        output_sink: ?OutputSink = null,
        cancel_flag: ?*const std.atomic.Value(bool) = null,
    };

    /// Borrowed for one exec or write_stdin operation. Pipe readers only queue
    /// owned chunks; the calling operation drains them outside process locks,
    /// so no callback can outlive the tool call or block process control.
    pub const OutputSink = struct {
        context: *anyopaque,
        lifecycle_id: ?types.ToolLifecycleId = null,
        callback: command_contract.CommandOutputCallback,
        /// fork(byok): told after each drain; see `OutputDrained`.
        drained: ?OutputDrained = null,
    };

    /// fork(byok): called on the thread that waits for the command each time
    /// it has handed the queued output to `OutputSink.callback`, also when
    /// there was none, about every `output_drain_interval_ms`. A consumer that
    /// sends output less often than it arrives uses it as its clock. Never
    /// called after the operation returns.
    pub const OutputDrained = *const fn (context: *anyopaque, lifecycle_id: ?types.ToolLifecycleId) void;

    pub const Result = struct {
        chunk_id: ?[6]u8 = null,
        process_id: ?u64 = null,
        status: Status = .exited,
        exit_code: ?i32 = null,
        signal: ?u8 = null,
        wall_time_seconds: f64 = 0,
        stdout: []u8,
        stderr: []u8,
        stdout_bytes: usize,
        stderr_bytes: usize,
        stdout_truncated: bool,
        stderr_truncated: bool,
        output_file: ?[]u8 = null,
        stdout_file: ?[]u8 = null,
        stderr_file: ?[]u8 = null,
        command: ?[]u8 = null,
        cwd: ?[]u8 = null,

        pub fn deinit(self: *Result, alloc: Allocator) void {
            alloc.free(self.stdout);
            alloc.free(self.stderr);
            if (self.output_file) |path| alloc.free(path);
            if (self.stdout_file) |path| alloc.free(path);
            if (self.stderr_file) |path| alloc.free(path);
            if (self.command) |command| alloc.free(command);
            if (self.cwd) |cwd| alloc.free(cwd);
            self.* = undefined;
        }
    };

    pub const Status = enum { running, exited };

    pub const ProcessSnapshot = struct {
        process_id: u64,
        pid: u64,
        status: Status,
        command: []u8,
        cwd: []u8,
        started_at_ms: i64,
        mode: exec_mode.Mode,

        pub fn deinit(self: *ProcessSnapshot, alloc: Allocator) void {
            alloc.free(self.command);
            alloc.free(self.cwd);
            self.* = undefined;
        }
    };

    pub const LifecycleEvent = struct {
        process_id: u64,
        status: Status = .exited,
        exit_code: ?i32 = null,
        signal: ?u8 = null,
        command: []u8,
        cwd: []u8,
        stdout: []u8,
        stderr: []u8,
        started_at_ms: i64,
        retry_at_ms: i64 = 0,
        retry_count: u8 = 0,

        pub fn deinit(self: *LifecycleEvent, alloc: Allocator) void {
            alloc.free(self.command);
            alloc.free(self.cwd);
            alloc.free(self.stdout);
            alloc.free(self.stderr);
            self.* = undefined;
        }
    };

    pub fn exec(self: *Manager, alloc: Allocator, request: ExecRequest) !Result {
        if (!supported()) {
            if (request.end_notice) |notice| notice.notify(notice.id);
            return error.UnsupportedHost;
        }
        if (cancelRequested(request.cancel_flag)) {
            if (request.end_notice) |notice| notice.notify(notice.id);
            return error.Cancelled;
        }
        const process = try self.createProcess(request);
        defer self.releaseActive(process);
        defer process.finishOutputProjection(request.output_sink);
        const id = process.id;
        const yield_ms = clampInitialYield(request.yield_time_ms);
        var finished = process.waitUntilDone(yield_ms, request.output_sink, request.cancel_flag);
        if (!finished and cancelRequested(request.cancel_flag)) {
            // Let the UI observe the active cancellation before the worker
            // releases turn-scoped mutation guards. The process itself stays
            // session-owned and addressable, just like an ordinary yield.
            finished = process.waitUntilDone(initial_min_yield_ms, request.output_sink, null);
        }
        if (!finished) {
            process.markBackgrounded();
            return process.snapshot(alloc, id, .running, request.max_output_tokens, .model);
        }
        if (!self.detachHeld(id, process)) return error.ProcessUnavailable;
        // The wait thread may observe exit before the pipe readers have drained
        // their final bytes. Join them before taking the terminal snapshot.
        process.stopAndJoin();
        process.finalizeArtifact();
        return process.snapshot(alloc, null, .exited, request.max_output_tokens, .model);
    }

    pub fn writeStdin(self: *Manager, alloc: Allocator, request: WriteRequest) !Result {
        if (request.cancel_flag) |flag| if (flag.load(.seq_cst)) return error.Cancelled;
        const process = self.acquire(request.process_id) orelse return error.UnknownProcessId;
        defer self.releaseActive(process);
        try process.beginOutputProjection(request.output_sink, true);
        defer process.finishOutputProjection(request.output_sink);
        var wrote_tty_input = process.tty and request.chars.len > 0;
        process.write(request.chars) catch |err| {
            wrote_tty_input = false;
            // Codex treats a TTY write racing with process exit as a final
            // poll: retain the terminal bytes and report the exit instead of
            // losing them behind a stdin error.
            if (!(process.tty and process.hasExited())) return err;
        };
        if (wrote_tty_input) {
            // Match Codex's reaction window before beginning the requested
            // interaction wait, improving the chance of returning prompt
            // output from interactive programs in this same tool result.
            io_mod.sleep(100 * std.time.ns_per_ms);
        }
        const yield_ms = if (request.chars.len == 0)
            clampPollYield(request.yield_time_ms)
        else
            clampInitialYield(request.yield_time_ms);
        const operation_started_ms = io_mod.milliTimestamp();
        if (!process.waitUntilDone(yield_ms, request.output_sink, request.cancel_flag)) {
            var result = try process.snapshot(alloc, request.process_id, .running, request.max_output_tokens, .model);
            result.wall_time_seconds = elapsedSeconds(operation_started_ms);
            return result;
        }
        if (!self.detachHeld(request.process_id, process)) return error.ProcessUnavailable;
        process.stopAndJoin();
        process.finalizeArtifact();
        var result = try process.snapshot(alloc, null, .exited, request.max_output_tokens, .model);
        result.wall_time_seconds = elapsedSeconds(operation_started_ms);
        return result;
    }

    /// Writes input and returns the output currently available without a
    /// bounded wait. ACP uses this path so process control cannot stall its
    /// request dispatch loop.
    pub fn writeStdinNonblocking(self: *Manager, alloc: Allocator, request: WriteRequest) !Result {
        const operation_started_ms = io_mod.milliTimestamp();
        const process = self.acquire(request.process_id) orelse return error.UnknownProcessId;
        defer self.releaseActive(process);
        // Establish ACP's independent cursor before input can make the child
        // emit its final bytes and let the model-facing poll drain them.
        try process.activateObserver();
        try process.write(request.chars);
        const status: Status = if (process.isSettled()) .exited else .running;
        // ACP is an observer of the model-owned process. It must neither drain
        // the model's output cursor nor claim terminal cleanup when the child
        // exits; the model-facing write_stdin path remains the sole consumer.
        var result = try process.snapshot(
            alloc,
            if (status == .running) request.process_id else null,
            status,
            request.max_output_tokens,
            .observer,
        );
        result.wall_time_seconds = elapsedSeconds(operation_started_ms);
        return result;
    }

    /// Explicitly terminate one background process and its process group.
    /// This is an internal lifecycle hook; the model-facing surface remains
    /// the two Codex-compatible exec_command/write_stdin tools.
    pub fn terminate(self: *Manager, process_id: u64) bool {
        const process = self.takeForOperation(process_id) orelse return false;
        defer self.releaseActive(process);
        process.stopAndJoin();
        return true;
    }

    /// Returns owned snapshots of every command that has crossed its initial
    /// yield boundary. This is the single source used by /ps and host APIs.
    pub fn snapshotProcesses(self: *Manager, alloc: Allocator) ![]ProcessSnapshot {
        var snapshots: std.ArrayList(ProcessSnapshot) = .empty;
        errdefer {
            for (snapshots.items) |*snapshot| snapshot.deinit(alloc);
            snapshots.deinit(alloc);
        }
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        var iterator = self.processes.iterator();
        while (iterator.next()) |entry| {
            const process = entry.value_ptr.*;
            if (try process.statusSnapshot(alloc)) |snapshot| {
                try snapshots.append(alloc, snapshot);
            }
        }
        return snapshots.toOwnedSlice(alloc);
    }

    pub fn freeProcessSnapshots(alloc: Allocator, snapshots: []ProcessSnapshot) void {
        for (snapshots) |*snapshot| snapshot.deinit(alloc);
        alloc.free(snapshots);
    }

    /// Transfers terminal events to the host. Reader/waiter threads only append
    /// owned data here; they never call the UI or agent worker directly.
    pub fn takeLifecycleEvents(self: *Manager) std.ArrayList(LifecycleEvent) {
        self.queueDueWatchdogs();
        return self.takeLifecycleEventsAt(io_mod.milliTimestamp());
    }

    fn takeLifecycleEventsAt(self: *Manager, now_ms: i64) std.ArrayList(LifecycleEvent) {
        var events: std.ArrayList(LifecycleEvent) = .empty;
        self.event_mutex.lockUncancelable(io_mod.getIo());
        {
            defer self.event_mutex.unlock(io_mod.getIo());
            events.ensureTotalCapacity(self.alloc, self.lifecycle_events.items.len) catch
                return events;
            var retained: usize = 0;
            for (self.lifecycle_events.items) |event| {
                if (event.retry_at_ms > now_ms) {
                    self.lifecycle_events.items[retained] = event;
                    retained += 1;
                } else {
                    events.appendAssumeCapacity(event);
                }
            }
            self.lifecycle_events.items.len = retained;
        }
        // Claude-mode completion is consumed by the host event, not by a later
        // model poll. Reap the settled map entries after releasing event_mutex
        // so process destruction can never participate in an event-queue lock.
        for (events.items) |event| {
            if (event.status != .exited) continue;
            if (self.takeForOperation(event.process_id)) |process| {
                process.stopAndJoin();
                self.releaseActive(process);
            }
        }
        return events;
    }

    /// Consumes a lifecycle trigger after failed host admission and delays its
    /// next attempt. The original owned buffers move back into the queue, so a
    /// missing credential cannot cause a focused-loop-sized clone storm.
    pub fn retryLifecycleEvent(self: *Manager, event: LifecycleEvent) !void {
        return self.retryLifecycleEventAt(event, io_mod.milliTimestamp());
    }

    fn retryLifecycleEventAt(self: *Manager, event: LifecycleEvent, now_ms: i64) !void {
        var owned = event;
        owned.retry_at_ms = now_ms +| lifecycleRetryDelayMs(owned.retry_count);
        owned.retry_count +|= 1;
        self.event_mutex.lockUncancelable(io_mod.getIo());
        defer self.event_mutex.unlock(io_mod.getIo());
        try self.lifecycle_events.ensureUnusedCapacity(self.alloc, 1);
        self.lifecycle_events.appendAssumeCapacity(owned);
    }

    fn queueDueWatchdogs(self: *Manager) void {
        const now_ms = io_mod.milliTimestamp();
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        var iterator = self.processes.iterator();
        while (iterator.next()) |entry| {
            if (entry.value_ptr.*.takeWatchdogEvent(now_ms)) |event| {
                self.queueLifecycleEvent(event);
            }
        }
    }

    fn queueLifecycleEvent(self: *Manager, event: LifecycleEvent) void {
        self.event_mutex.lockUncancelable(io_mod.getIo());
        defer self.event_mutex.unlock(io_mod.getIo());
        self.lifecycle_events.append(self.alloc, event) catch {
            var owned = event;
            owned.deinit(self.alloc);
        };
    }

    fn generateChunkId(self: *Manager) [6]u8 {
        const alphabet = "0123456789abcdef";
        var value = self.next_chunk_id.fetchAdd(1, .seq_cst) ^ @as(u64, @bitCast(io_mod.milliTimestamp()));
        var id: [6]u8 = undefined;
        var index: usize = id.len;
        while (index > 0) {
            index -= 1;
            id[index] = alphabet[@as(usize, @intCast(value & 0xf))];
            value >>= 4;
        }
        return id;
    }

    fn createProcess(self: *Manager, request: ExecRequest) !*Process {
        const zio = io_mod.getIo();
        // Until the process holds the notice, a failure here tells it.
        var end_notice_pending = request.end_notice != null;
        errdefer if (end_notice_pending) request.end_notice.?.notify(request.end_notice.?.id);
        const identity: ProcessIdentity = blk: {
            self.mutex.lockUncancelable(zio);
            defer self.mutex.unlock(zio);
            if (self.stopping or self.resetting) return error.RuntimeStopping;
            if (self.processes.count() + self.pending_processes >= max_processes)
                return error.ProcessLimitReached;
            self.pending_processes += 1;
            const value = self.next_id;
            self.next_id +%= 1;
            if (self.next_id == 0) self.next_id = 1;
            break :blk .{ .id = value, .generation = self.generation };
        };
        var pending_reserved = true;
        defer if (pending_reserved) self.releasePending();
        const id = identity.id;

        const invocation = try shell_resolver.commandInvocation(request.shell, request.login, request.command);
        var environment = try commandEnvironment(self.alloc, request);
        defer environment.deinit();
        const pty: ?pseudo_terminal.Spawned = if (request.tty)
            try pseudo_terminal.spawn(self.alloc, invocation.argv(), request.cwd, &environment)
        else
            null;
        var pty_master_owned = pty != null;
        errdefer if (pty_master_owned) pseudo_terminal.close(pty.?.master);
        var child = if (pty) |spawned|
            spawned.child
        else
            try std.process.spawn(zio, .{
                .argv = invocation.argv(),
                .cwd = .{ .path = request.cwd },
                .environ_map = &environment,
                // fork(byok): a command without a terminal has no input. Its
                // stdin is the null device, so a read ends at once and a tool
                // that asks whether stdin is a pipe (rg PATTERN) searches the
                // folder. Process.write interrupts it without stdin.
                .stdin = .ignore,
                .stdout = .pipe,
                .stderr = .pipe,
                .pgid = if (comptime builtin.target.os.tag == .windows) null else 0,
                .start_suspended = builtin.target.os.tag == .windows,
            });
        var child_owned = true;
        errdefer if (child_owned) {
            child.kill(zio);
            _ = child.wait(zio) catch {};
        };
        var windows_job: WindowsJob = if (comptime builtin.target.os.tag == .windows)
            try WindowsJob.create(child.id orelse return error.SpawnFailed)
        else
            .{};
        var windows_job_owned = true;
        errdefer if (windows_job_owned and comptime builtin.target.os.tag == .windows)
            windows_job.deinit();
        const stdin: ?std.Io.File = if (pty) |pair|
            pseudo_terminal.file(try pseudo_terminal.duplicate(pair.master), true)
        else
            null;
        const stdout = if (pty) |pair|
            pseudo_terminal.file(pair.master, true)
        else
            child.stdout orelse return error.SpawnFailed;
        const stderr = if (request.tty) null else child.stderr orelse return error.SpawnFailed;
        var process_io_owned = true;
        errdefer if (process_io_owned) {
            if (stdin) |file| file.close(zio);
            stdout.close(zio);
            if (stderr) |file| file.close(zio);
        };
        if (stdin) |file| try setNonblocking(file.handle);
        child.stdout = null;
        child.stderr = null;
        if (request.tty) pty_master_owned = false;
        const process = try self.alloc.create(Process);
        process.* = Process.init(
            self.alloc,
            self,
            id,
            child.id orelse return error.SpawnFailed,
            child,
            stdin,
            stdout,
            stderr,
            windows_job,
            request,
        ) catch |err| {
            self.alloc.destroy(process);
            return err;
        };
        end_notice_pending = false;
        process_io_owned = false;
        child_owned = false;
        windows_job_owned = false;
        errdefer {
            process.stopAndJoin();
            process.destroy();
        }
        try process.start();
        if (comptime builtin.target.os.tag == .windows) {
            try process.windows_job.resumeChild(process.child.thread_handle);
        }

        self.mutex.lockUncancelable(zio);
        if (self.stopping or self.generation != identity.generation) {
            self.mutex.unlock(zio);
            return error.RuntimeStopping;
        }
        self.processes.put(id, process) catch |err| {
            self.mutex.unlock(zio);
            return err;
        };
        std.debug.assert(self.pending_processes > 0);
        self.pending_processes -= 1;
        pending_reserved = false;
        // The map and this exec call each own one reference. Later callers
        // retain under the same mutex before borrowing the process pointer.
        process.references = 2;
        self.active_operations += 1;
        self.mutex.unlock(zio);
        return process;
    }

    fn acquire(self: *Manager, id: u64) ?*Process {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        const process = self.processes.get(id) orelse return null;
        process.references += 1;
        self.active_operations += 1;
        return process;
    }

    fn releasePending(self: *Manager) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        std.debug.assert(self.pending_processes > 0);
        self.pending_processes -= 1;
    }

    /// Detaches the map-owned reference while the caller keeps its retained
    /// operation reference. Only the winner may join and finalize the process.
    fn detachHeld(self: *Manager, id: u64, process: *Process) bool {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        const current = self.processes.get(id) orelse return false;
        if (current != process) return false;
        const entry = self.processes.fetchRemove(id) orelse return false;
        std.debug.assert(entry.value == process);
        std.debug.assert(process.references >= 2);
        process.references -= 1;
        return true;
    }

    /// Removes a process and converts the map's owning reference into an active
    /// operation reference. No new operation can retain it after this returns.
    fn takeForOperation(self: *Manager, id: u64) ?*Process {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        const entry = self.processes.fetchRemove(id) orelse return null;
        self.active_operations += 1;
        return entry.value;
    }

    fn releaseActive(self: *Manager, process: *Process) void {
        const zio = io_mod.getIo();
        self.mutex.lockUncancelable(zio);
        std.debug.assert(self.active_operations > 0);
        std.debug.assert(process.references > 0);
        self.active_operations -= 1;
        process.references -= 1;
        const destroy = process.references == 0;
        self.mutex.unlock(zio);
        if (destroy) process.destroy();
    }

    fn releaseOwned(self: *Manager, process: *Process) void {
        const zio = io_mod.getIo();
        self.mutex.lockUncancelable(zio);
        std.debug.assert(process.references > 0);
        process.references -= 1;
        const destroy = process.references == 0;
        self.mutex.unlock(zio);
        if (destroy) process.destroy();
    }

    fn stopAll(self: *Manager, mark_stopping: bool) void {
        const zio = io_mod.getIo();
        self.lifecycle_mutex.lockUncancelable(zio);
        defer self.lifecycle_mutex.unlock(zio);
        self.mutex.lockUncancelable(zio);
        if (mark_stopping) self.stopping = true;
        self.resetting = true;
        self.generation +%= 1;
        if (self.generation == 0) self.generation = 1;
        var values: [max_processes]*Process = undefined;
        var count: usize = 0;
        var iterator = self.processes.iterator();
        while (iterator.next()) |entry| {
            if (count == values.len) break;
            values[count] = entry.value_ptr.*;
            count += 1;
        }
        self.processes.clearRetainingCapacity();
        self.mutex.unlock(zio);

        for (values[0..count]) |process| {
            process.stopAndJoin();
            self.releaseOwned(process);
        }

        // A session reset must outlive creators and callers that crossed the
        // fence. Killing the map-owned processes wakes bounded polls, so this
        // wait is normally only a few scheduler ticks.
        while (true) {
            self.mutex.lockUncancelable(zio);
            const drained = self.pending_processes == 0 and self.active_operations == 0;
            self.mutex.unlock(zio);
            if (drained) break;
            io_mod.sleep(std.time.ns_per_ms);
        }
        self.event_mutex.lockUncancelable(zio);
        for (self.lifecycle_events.items) |*event| event.deinit(self.alloc);
        self.lifecycle_events.clearRetainingCapacity();
        self.event_mutex.unlock(zio);
        if (!mark_stopping) {
            self.mutex.lockUncancelable(zio);
            self.resetting = false;
            self.mutex.unlock(zio);
        }
    }
};

const initial_min_yield_ms: u64 = 250;
const empty_min_yield_ms: u64 = 5_000;
/// fork(byok): how often a waiting operation drains a command's queued
/// output (`OutputSink.drained`).
const output_drain_interval_ms: u64 = 5;
const max_yield_ms: u64 = 30_000;
const max_poll_yield_ms: u64 = 300_000;
const claude_watchdog_ms: i64 = 5 * 60 * 1000;
const lifecycle_retry_base_ms: i64 = 1_000;
const lifecycle_retry_max_ms: i64 = 30_000;
/// fork(byok): a folder a command finds programs in (`ExecRequest.path_folder`).
pub const PathFolder = struct {
    folder: []const u8,
    /// First on `PATH`, so no folder of the project or a virtual environment
    /// that holds a program of the same name stands in for it: only for a
    /// folder no other user can change and that outlives what a command
    /// leaves running. Otherwise last, so a folder that is gone later and
    /// made again by someone else can never stand in for a program a command
    /// or what it left running looks up.
    first: bool = false,
};

/// fork(byok): the `PATH` a command gets when fx has none, before its folder.
const default_path = "/usr/local/bin:/usr/bin:/bin";

const output_limit: usize = 1024 * 1024;
const output_projection_limit: usize = 1024 * 1024;
const output_projection_omitted = "\n[... live output omitted while the consumer was unavailable ...]\n";

/// fork(byok): the environment a command starts with: fx's own (or the scoped
/// one a host gave this thread), then `child_env`'s variables for the agent,
/// then `extra_environment`, then `path_folder` on `PATH`. Inherited
/// bridge variables go with `child_env`'s, so a command gets only the access
/// this request lends it. The caller owns the map.
fn commandEnvironment(alloc: Allocator, request: Manager.ExecRequest) !std.process.Environ.Map {
    var environment = try io_mod.cloneEnvironMap(alloc);
    errdefer environment.deinit();
    try child_env.apply(&environment, request.identity);
    for (request.extra_environment) |variable| try environment.put(variable.name, variable.value);
    if (request.path_folder) |extra| {
        const separator: []const u8 = if (comptime builtin.target.os.tag == .windows) ";" else ":";
        // With no `PATH` at all, a command still finds the system's programs.
        const rest = environment.get("PATH") orelse if (comptime builtin.target.os.tag == .windows) "" else default_path;
        const path = if (rest.len == 0)
            try alloc.dupe(u8, extra.folder)
        else if (extra.first)
            try std.mem.concat(alloc, u8, &.{ extra.folder, separator, rest })
        else
            try std.mem.concat(alloc, u8, &.{ rest, separator, extra.folder });
        defer alloc.free(path);
        try environment.put("PATH", path);
    }
    return environment;
}

fn lifecycleRetryDelayMs(retry_count: u8) i64 {
    const shift: u6 = @intCast(@min(retry_count, 5));
    return @min(lifecycle_retry_max_ms, lifecycle_retry_base_ms * (@as(i64, 1) << shift));
}

test "lifecycle retry backoff grows and caps" {
    try std.testing.expectEqual(@as(i64, 1_000), lifecycleRetryDelayMs(0));
    try std.testing.expectEqual(@as(i64, 2_000), lifecycleRetryDelayMs(1));
    try std.testing.expectEqual(@as(i64, 16_000), lifecycleRetryDelayMs(4));
    try std.testing.expectEqual(@as(i64, 30_000), lifecycleRetryDelayMs(5));
    try std.testing.expectEqual(@as(i64, 30_000), lifecycleRetryDelayMs(255));
}

fn clampInitialYield(value: u64) u64 {
    return @max(initial_min_yield_ms, @min(max_yield_ms, value));
}

fn clampPollYield(value: u64) u64 {
    return @max(empty_min_yield_ms, @min(max_poll_yield_ms, value));
}

fn cancelRequested(flag: ?*const std.atomic.Value(bool)) bool {
    return if (flag) |value| value.load(.seq_cst) else false;
}

fn elapsedSeconds(started_at_ms: i64) f64 {
    return @as(f64, @floatFromInt(@max(
        @as(i64, 0),
        io_mod.milliTimestamp() - started_at_ms,
    ))) / 1000.0;
}

fn processIdValue(pid: std.process.Child.Id) u64 {
    if (comptime @TypeOf(pid) == void) return 0;
    return if (comptime builtin.target.os.tag == .windows)
        @intCast(@intFromPtr(pid))
    else
        @intCast(pid);
}

fn processSignalValue(signal: anytype) ?u8 {
    if (comptime @TypeOf(signal) == void) return null;
    return @intCast(@backingInt(signal));
}

const OutputProjectionChunk = struct {
    stream: command_contract.CommandOutputStream,
    bytes: []u8,
};

const OutputProjectionBatch = struct {
    chunks: std.ArrayList(OutputProjectionChunk) = .empty,
    stdout_omitted: bool = false,
    stderr_omitted: bool = false,

    fn deinit(self: *OutputProjectionBatch, alloc: Allocator) void {
        for (self.chunks.items) |chunk| alloc.free(chunk.bytes);
        self.chunks.deinit(alloc);
        self.* = undefined;
    }
};

const Process = struct {
    const SnapshotConsumer = enum { model, observer };

    alloc: Allocator,
    manager: *Manager,
    id: u64,
    pid: std.process.Child.Id,
    child: std.process.Child,
    windows_job: WindowsJob,
    /// The terminal's input side. Null for a command without a terminal, whose
    /// stdin is the null device.
    stdin: ?std.Io.File,
    stdout: std.Io.File,
    stderr: ?std.Io.File,
    tty: bool,
    reader_count: u8,
    mutex: std.Io.Mutex = .init,
    stop_mutex: std.Io.Mutex = .init,
    stdout_buffer: HeadTailBuffer = .{},
    stderr_buffer: HeadTailBuffer = .{},
    output_projection_active: bool = false,
    output_projection_chunks: std.ArrayList(OutputProjectionChunk) = .empty,
    output_projection_bytes: usize = 0,
    output_projection_stdout_omitted: bool = false,
    output_projection_stderr_omitted: bool = false,
    observer_stdout_buffer: HeadTailBuffer = .{},
    observer_stderr_buffer: HeadTailBuffer = .{},
    observer_active: bool = false,
    lifecycle_stdout_buffer: HeadTailBuffer = .{},
    lifecycle_stderr_buffer: HeadTailBuffer = .{},
    artifact_threshold: usize,
    artifact_eager: bool,
    artifact_capability: ?*session_child_store.SessionChildCapability,
    artifact_dir: ?[]const u8,
    artifact_total: usize = 0,
    artifact_stdout_pending: std.ArrayList(u8) = .empty,
    artifact_stderr_pending: std.ArrayList(u8) = .empty,
    artifact: ?command_artifact.CommandArtifact = null,
    artifact_failed: bool = false,
    command: []u8,
    cwd: []u8,
    started_at_ms: i64,
    /// Protected by Manager.mutex. The process is destroyed only after its map
    /// ownership and every in-flight operation have both been released.
    references: usize = 0,
    done: bool = false,
    term: ?std.process.Child.Term = null,
    readers_done: u8 = 0,
    backgrounded: bool = false,
    lifecycle_event_emitted: bool = false,
    next_watchdog_ms: i64 = 0,
    mode: exec_mode.Mode,
    stop_requested: std.atomic.Value(bool) = .init(false),
    /// fork(byok): `Manager.ExecRequest.end_notice`, and whether it was told.
    end_notice: ?Manager.EndNotice = null,
    end_notified: std.atomic.Value(bool) = .init(false),
    wait_thread: ?std.Thread = null,
    stdout_thread: ?std.Thread = null,
    stderr_thread: ?std.Thread = null,

    fn init(
        alloc: Allocator,
        manager: *Manager,
        id: u64,
        pid: std.process.Child.Id,
        child: std.process.Child,
        stdin: ?std.Io.File,
        stdout: std.Io.File,
        stderr: ?std.Io.File,
        windows_job: WindowsJob,
        request: Manager.ExecRequest,
    ) !Process {
        const command = try alloc.dupe(u8, request.command);
        errdefer alloc.free(command);
        const cwd = try alloc.dupe(u8, request.cwd);
        errdefer alloc.free(cwd);
        return .{
            .alloc = alloc,
            .manager = manager,
            .id = id,
            .pid = pid,
            .child = child,
            .windows_job = windows_job,
            .stdin = stdin,
            .stdout = stdout,
            .stderr = stderr,
            .tty = request.tty,
            .reader_count = if (request.tty) 1 else 2,
            .output_projection_active = request.output_sink != null,
            .artifact_threshold = if (request.command_artifact_threshold == 0)
                0
            else
                @min(request.command_artifact_threshold, output_limit),
            // Session-owned commands need a durable handle even when they
            // yield before crossing the retention cap.  This lets an
            // interrupted turn keep its output available in Ctrl-O while the
            // process continues running in the background.
            .artifact_eager = request.command_artifact_capability != null,
            .artifact_capability = request.command_artifact_capability,
            .artifact_dir = request.command_artifact_dir,
            .command = command,
            .cwd = cwd,
            .started_at_ms = io_mod.milliTimestamp(),
            .mode = request.mode,
            .end_notice = request.end_notice,
        };
    }

    /// fork(byok): tells the end notice, once, that the shell has ended.
    fn notifyEnd(self: *Process) void {
        const notice = self.end_notice orelse return;
        if (self.end_notified.swap(true, .acq_rel)) return;
        notice.notify(notice.id);
    }

    fn start(self: *Process) !void {
        self.stdout_thread = try io_mod.spawn(.{}, readerMain, .{ self, false });
        if (self.stderr != null) {
            self.stderr_thread = io_mod.spawn(.{}, readerMain, .{ self, true }) catch |err| {
                self.stopAndJoin();
                return err;
            };
        }
        self.wait_thread = io_mod.spawn(.{}, waitMain, .{self}) catch |err| {
            self.stopAndJoin();
            return err;
        };
    }

    fn waitUntilDone(
        self: *Process,
        yield_ms: u64,
        output_sink: ?Manager.OutputSink,
        cancel_flag: ?*const std.atomic.Value(bool),
    ) bool {
        const deadline = io_mod.milliTimestamp() + @as(i64, @intCast(yield_ms));
        while (true) {
            self.drainOutputProjection(output_sink);
            self.mutex.lockUncancelable(io_mod.getIo());
            const finished = self.done;
            self.mutex.unlock(io_mod.getIo());
            if (finished) return true;
            if (cancel_flag) |flag| if (flag.load(.seq_cst)) return false;
            if (io_mod.milliTimestamp() >= deadline) return false;
            io_mod.sleep(output_drain_interval_ms * std.time.ns_per_ms);
        }
    }

    fn isSettled(self: *Process) bool {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        return self.done and self.readers_done == self.reader_count;
    }

    fn hasExited(self: *Process) bool {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        return self.done;
    }

    fn markBackgrounded(self: *Process) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        self.backgrounded = true;
        self.next_watchdog_ms = io_mod.milliTimestamp() + claude_watchdog_ms;
        self.mutex.unlock(io_mod.getIo());
        self.maybeQueueLifecycleEvent();
    }

    fn statusSnapshot(self: *Process, alloc: Allocator) !?Manager.ProcessSnapshot {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (!self.backgrounded) return null;
        const command = try alloc.dupe(u8, self.command);
        errdefer alloc.free(command);
        return .{
            .process_id = self.id,
            .pid = processIdValue(self.pid),
            .status = if (self.done) .exited else .running,
            .command = command,
            .cwd = try alloc.dupe(u8, self.cwd),
            .started_at_ms = self.started_at_ms,
            .mode = self.mode,
        };
    }

    /// Thread handoff:
    ///
    /// child waiter/readers -> owned Manager event queue -> host event loop
    ///
    /// No transport, worker, transcript, or renderer callback occurs while a
    /// process lock is held. This keeps process completion independent from UI
    /// paint and from the model-facing output cursor.
    fn maybeQueueLifecycleEvent(self: *Process) void {
        var event: ?Manager.LifecycleEvent = null;
        self.mutex.lockUncancelable(io_mod.getIo());
        if (self.backgrounded and self.mode == .claude and self.done and
            self.readers_done == self.reader_count and !self.lifecycle_event_emitted)
        {
            event = self.buildLifecycleEventLocked(.exited);
            if (event != null) self.lifecycle_event_emitted = true;
        }
        self.mutex.unlock(io_mod.getIo());
        if (event) |owned| self.manager.queueLifecycleEvent(owned);
    }

    fn takeWatchdogEvent(self: *Process, now_ms: i64) ?Manager.LifecycleEvent {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (!self.backgrounded or self.mode != .claude or self.done or
            now_ms < self.next_watchdog_ms)
        {
            return null;
        }
        const event = self.buildLifecycleEventLocked(.running) orelse return null;
        self.next_watchdog_ms = now_ms + claude_watchdog_ms;
        return event;
    }

    fn buildLifecycleEventLocked(self: *Process, status: Manager.Status) ?Manager.LifecycleEvent {
        const out = self.lifecycle_stdout_buffer.snapshot(self.alloc, output_limit) catch return null;
        const err = self.lifecycle_stderr_buffer.snapshot(self.alloc, output_limit) catch {
            self.alloc.free(out.bytes);
            return null;
        };
        const command = self.alloc.dupe(u8, self.command) catch {
            self.alloc.free(out.bytes);
            self.alloc.free(err.bytes);
            return null;
        };
        const cwd = self.alloc.dupe(u8, self.cwd) catch {
            self.alloc.free(out.bytes);
            self.alloc.free(err.bytes);
            self.alloc.free(command);
            return null;
        };
        var event = Manager.LifecycleEvent{
            .process_id = self.id,
            .status = status,
            .command = command,
            .cwd = cwd,
            .stdout = out.bytes,
            .stderr = err.bytes,
            .started_at_ms = self.started_at_ms,
        };
        if (status == .exited) {
            if (self.term) |term| switch (term) {
                .exited => |code| event.exit_code = code,
                .signal => |signal| event.signal = processSignalValue(signal),
                .stopped, .unknown => {},
            };
        }
        return event;
    }

    fn write(self: *Process, chars: []const u8) !void {
        if (chars.len == 0) return;
        if (!self.tty) {
            if (std.mem.eql(u8, chars, "\x03")) {
                if (comptime builtin.target.os.tag == .windows) {
                    self.windows_job.terminate();
                } else {
                    std.posix.kill(-self.pid, std.posix.SIG.INT) catch return error.WriteFailed;
                }
                return;
            }
            return error.ProcessStdinClosed;
        }
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (self.stop_requested.load(.seq_cst)) return error.ProcessExited;
        if (self.done) return error.ProcessExited;
        const stdin = self.stdin orelse return error.ProcessStdinClosed;
        if (comptime builtin.target.os.tag == .windows) return error.PtyUnavailable;
        var offset: usize = 0;
        while (offset < chars.len) {
            const rc = std.posix.system.write(stdin.handle, chars[offset..].ptr, chars.len - offset);
            switch (std.posix.errno(rc)) {
                .SUCCESS => {
                    const written = @as(usize, @intCast(rc));
                    if (written == 0) return error.WriteFailed;
                    offset += written;
                },
                .AGAIN => return error.WriteWouldBlock,
                .PIPE => return error.ProcessStdinClosed,
                else => return error.WriteFailed,
            }
        }
    }

    fn beginOutputProjection(
        self: *Process,
        requested: ?Manager.OutputSink,
        replay_buffered: bool,
    ) !void {
        if (requested == null) return;
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (self.output_projection_active) return error.OutputSinkBusy;
        self.output_projection_active = true;
        if (!replay_buffered) return;
        self.queueReplayBufferLocked(.stdout, self.stdout_buffer);
        self.queueReplayBufferLocked(.stderr, self.stderr_buffer);
    }

    fn finishOutputProjection(self: *Process, sink: ?Manager.OutputSink) void {
        if (sink == null) return;
        self.mutex.lockUncancelable(io_mod.getIo());
        self.output_projection_active = false;
        var batch = self.takeOutputProjectionLocked();
        self.mutex.unlock(io_mod.getIo());
        self.emitOutputProjection(sink.?, &batch);
    }

    fn drainOutputProjection(self: *Process, requested: ?Manager.OutputSink) void {
        const sink = requested orelse return;
        self.mutex.lockUncancelable(io_mod.getIo());
        var batch = self.takeOutputProjectionLocked();
        self.mutex.unlock(io_mod.getIo());
        self.emitOutputProjection(sink, &batch);
        // fork(byok): outside the process lock, like the chunks.
        if (sink.drained) |drained| drained(sink.context, sink.lifecycle_id);
    }

    fn queueReplayBufferLocked(
        self: *Process,
        stream: command_contract.CommandOutputStream,
        buffer: HeadTailBuffer,
    ) void {
        if (buffer.head.items.len > 0) self.queueOutputLocked(stream, buffer.head.items);
        if (buffer.total > buffer.head.items.len +| buffer.tail.items.len) {
            self.queueOutputLocked(stream, "\n[... output omitted before observation ...]\n");
        }
        if (buffer.tail.items.len > 0) self.queueOutputLocked(stream, buffer.tail.items);
    }

    fn queueOutputLocked(
        self: *Process,
        stream: command_contract.CommandOutputStream,
        bytes: []const u8,
    ) void {
        if (!self.output_projection_active or bytes.len == 0) return;
        if (bytes.len > output_projection_limit -| self.output_projection_bytes) {
            self.markOutputProjectionOmittedLocked(stream);
            return;
        }
        const owned = self.alloc.dupe(u8, bytes) catch {
            self.markOutputProjectionOmittedLocked(stream);
            return;
        };
        self.output_projection_chunks.append(self.alloc, .{
            .stream = stream,
            .bytes = owned,
        }) catch {
            self.alloc.free(owned);
            self.markOutputProjectionOmittedLocked(stream);
            return;
        };
        self.output_projection_bytes += owned.len;
    }

    fn markOutputProjectionOmittedLocked(
        self: *Process,
        stream: command_contract.CommandOutputStream,
    ) void {
        switch (stream) {
            .stdout => self.output_projection_stdout_omitted = true,
            .stderr => self.output_projection_stderr_omitted = true,
        }
    }

    fn takeOutputProjectionLocked(self: *Process) OutputProjectionBatch {
        const batch = OutputProjectionBatch{
            .chunks = self.output_projection_chunks,
            .stdout_omitted = self.output_projection_stdout_omitted,
            .stderr_omitted = self.output_projection_stderr_omitted,
        };
        self.output_projection_chunks = .empty;
        self.output_projection_bytes = 0;
        self.output_projection_stdout_omitted = false;
        self.output_projection_stderr_omitted = false;
        return batch;
    }

    fn emitOutputProjection(
        self: *Process,
        sink: Manager.OutputSink,
        batch: *OutputProjectionBatch,
    ) void {
        defer batch.deinit(self.alloc);
        for (batch.chunks.items) |chunk| {
            self.emitOutputChunk(sink, chunk.stream, chunk.bytes);
        }
        if (batch.stdout_omitted) {
            self.emitOutputChunk(sink, .stdout, output_projection_omitted);
        }
        if (batch.stderr_omitted) {
            self.emitOutputChunk(sink, .stderr, output_projection_omitted);
        }
    }

    fn emitOutputChunk(
        _: *Process,
        sink: Manager.OutputSink,
        stream: command_contract.CommandOutputStream,
        bytes: []const u8,
    ) void {
        sink.callback(sink.context, sink.lifecycle_id, stream, bytes) catch |err| {
            debug_trace.logf(
                "command_output",
                "unified exec output projection failed stream={s} err={s}",
                .{ @tagName(stream), @errorName(err) },
            );
        };
    }

    fn activateObserver(self: *Process) !void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        try self.activateObserverLocked();
    }

    fn activateObserverLocked(self: *Process) !void {
        if (self.observer_active) return;
        var observer_stdout = try self.stdout_buffer.clone(self.alloc);
        errdefer observer_stdout.deinit(self.alloc);
        const observer_stderr = try self.stderr_buffer.clone(self.alloc);
        self.observer_stdout_buffer = observer_stdout;
        self.observer_stderr_buffer = observer_stderr;
        self.observer_active = true;
    }

    fn snapshot(
        self: *Process,
        alloc: Allocator,
        process_id: ?u64,
        status: Manager.Status,
        max_output_tokens: ?u64,
        consumer: SnapshotConsumer,
    ) !Manager.Result {
        var stdout_buffer: HeadTailBuffer = .{};
        var stderr_buffer: HeadTailBuffer = .{};
        var term: ?std.process.Child.Term = null;
        var artifact_paths: ?command_artifact.CommandArtifact.Paths = null;
        self.mutex.lockUncancelable(io_mod.getIo());
        switch (consumer) {
            .model => {
                stdout_buffer = self.stdout_buffer;
                stderr_buffer = self.stderr_buffer;
                self.stdout_buffer = .{};
                self.stderr_buffer = .{};
            },
            .observer => {
                self.activateObserverLocked() catch |err| {
                    self.mutex.unlock(io_mod.getIo());
                    return err;
                };
                stdout_buffer = self.observer_stdout_buffer;
                stderr_buffer = self.observer_stderr_buffer;
                self.observer_stdout_buffer = .{};
                self.observer_stderr_buffer = .{};
            },
        }
        term = self.term;
        if (self.artifact) |*artifact| artifact_paths = artifact.paths();
        self.mutex.unlock(io_mod.getIo());
        defer stdout_buffer.deinit(self.alloc);
        defer stderr_buffer.deinit(self.alloc);
        const out = try stdout_buffer.snapshot(alloc, maxOutputBytes(max_output_tokens));
        errdefer alloc.free(out.bytes);
        const err = try stderr_buffer.snapshot(alloc, maxOutputBytes(max_output_tokens));
        errdefer alloc.free(err.bytes);
        var result = Manager.Result{
            .chunk_id = self.manager.generateChunkId(),
            .process_id = process_id,
            .status = status,
            .wall_time_seconds = @as(f64, @floatFromInt(@max(
                @as(i64, 0),
                io_mod.milliTimestamp() - self.started_at_ms,
            ))) / 1000.0,
            .stdout = out.bytes,
            .stderr = err.bytes,
            .stdout_bytes = out.total,
            .stderr_bytes = err.total,
            .stdout_truncated = out.truncated,
            .stderr_truncated = err.truncated,
        };
        if (artifact_paths) |paths| {
            result.output_file = try alloc.dupe(u8, paths.output_file);
            errdefer if (result.output_file) |path| alloc.free(path);
            result.stdout_file = try alloc.dupe(u8, paths.stdout_file);
            errdefer if (result.stdout_file) |path| alloc.free(path);
            result.stderr_file = try alloc.dupe(u8, paths.stderr_file);
        }
        result.command = try alloc.dupe(u8, self.command);
        errdefer if (result.command) |command| alloc.free(command);
        result.cwd = try alloc.dupe(u8, self.cwd);
        if (term) |term_value| switch (term_value) {
            .exited => |code| result.exit_code = code,
            .signal => |signal| result.signal = processSignalValue(signal),
            .stopped, .unknown => {},
        };
        return result;
    }

    fn stopAndJoin(self: *Process) void {
        if (comptime builtin.target.os.tag == .wasi) return;
        self.stop_mutex.lockUncancelable(io_mod.getIo());
        defer self.stop_mutex.unlock(io_mod.getIo());
        if (!self.stop_requested.swap(true, .seq_cst)) {
            self.mutex.lockUncancelable(io_mod.getIo());
            var done = self.done;
            var readers_done = self.readers_done == self.reader_count;
            self.mutex.unlock(io_mod.getIo());
            if (!done or !readers_done) {
                if (comptime builtin.target.os.tag == .windows) {
                    self.windows_job.terminate();
                } else {
                    const process_group: std.posix.pid_t = -self.pid;
                    std.posix.kill(process_group, std.posix.SIG.TERM) catch {};
                    var waited_ms: u64 = 0;
                    while (waited_ms < 20) : (waited_ms += 2) {
                        io_mod.sleep(2 * std.time.ns_per_ms);
                        self.mutex.lockUncancelable(io_mod.getIo());
                        done = self.done;
                        readers_done = self.readers_done == self.reader_count;
                        self.mutex.unlock(io_mod.getIo());
                        if (done and readers_done) break;
                    }
                    if (!done or !readers_done) std.posix.kill(process_group, std.posix.SIG.KILL) catch {};
                }
            }
            self.mutex.lockUncancelable(io_mod.getIo());
            const stdin = self.stdin;
            self.stdin = null;
            self.mutex.unlock(io_mod.getIo());
            if (stdin) |file| file.close(io_mod.getIo());
        }
        if (self.wait_thread) |thread| {
            thread.join();
            self.wait_thread = null;
        } else {
            // A failed thread start can leave a child without a waiter. Reap
            // it here so a partially-created process never becomes a zombie.
            self.mutex.lockUncancelable(io_mod.getIo());
            const done = self.done;
            self.mutex.unlock(io_mod.getIo());
            if (!done) {
                const term = self.child.wait(io_mod.getIo()) catch @as(std.process.Child.Term, .{ .unknown = 0 });
                self.mutex.lockUncancelable(io_mod.getIo());
                self.term = term;
                self.done = true;
                self.mutex.unlock(io_mod.getIo());
            }
            self.notifyEnd();
        }
        if (self.stdout_thread) |thread| {
            thread.join();
            self.stdout_thread = null;
        }
        if (self.stderr_thread) |thread| {
            thread.join();
            self.stderr_thread = null;
        }
        if (comptime builtin.target.os.tag == .windows) self.windows_job.deinit();
    }

    fn destroy(self: *Process) void {
        // A process destroyed before its shell was reaped still ends its access.
        self.notifyEnd();
        if (self.artifact) |*artifact| {
            artifact.deinit(self.alloc);
        }
        self.artifact_stdout_pending.deinit(self.alloc);
        self.artifact_stderr_pending.deinit(self.alloc);
        self.alloc.free(self.command);
        self.alloc.free(self.cwd);
        var projection = self.takeOutputProjectionLocked();
        projection.deinit(self.alloc);
        self.stdout_buffer.deinit(self.alloc);
        self.stderr_buffer.deinit(self.alloc);
        self.observer_stdout_buffer.deinit(self.alloc);
        self.observer_stderr_buffer.deinit(self.alloc);
        self.lifecycle_stdout_buffer.deinit(self.alloc);
        self.lifecycle_stderr_buffer.deinit(self.alloc);
        self.alloc.destroy(self);
    }

    fn waitMain(self: *Process) void {
        const term = self.child.wait(io_mod.getIo()) catch @as(std.process.Child.Term, .{ .unknown = 0 });
        self.mutex.lockUncancelable(io_mod.getIo());
        self.term = term;
        self.done = true;
        self.mutex.unlock(io_mod.getIo());
        self.notifyEnd();
        self.maybeQueueLifecycleEvent();
    }

    fn readerMain(self: *Process, stderr: bool) void {
        var buffer: [8192]u8 = undefined;
        var file = if (stderr) self.stderr.? else self.stdout;
        defer file.close(io_mod.getIo());
        while (true) {
            const count = file.readStreaming(io_mod.getIo(), &.{buffer[0..]}) catch |err| {
                if (self.tty and err == error.WouldBlock) {
                    io_mod.sleep(std.time.ns_per_ms);
                    continue;
                }
                break;
            };
            if (count == 0) break;
            self.mutex.lockUncancelable(io_mod.getIo());
            if (stderr) {
                self.stderr_buffer.append(self.alloc, buffer[0..count]) catch {};
                self.lifecycle_stderr_buffer.append(self.alloc, buffer[0..count]) catch {};
                if (self.observer_active)
                    self.observer_stderr_buffer.append(self.alloc, buffer[0..count]) catch {};
            } else {
                self.stdout_buffer.append(self.alloc, buffer[0..count]) catch {};
                self.lifecycle_stdout_buffer.append(self.alloc, buffer[0..count]) catch {};
                if (self.observer_active)
                    self.observer_stdout_buffer.append(self.alloc, buffer[0..count]) catch {};
            }
            self.appendArtifactLocked(stderr, buffer[0..count]);
            self.queueOutputLocked(if (stderr) .stderr else .stdout, buffer[0..count]);
            self.mutex.unlock(io_mod.getIo());
        }
        self.mutex.lockUncancelable(io_mod.getIo());
        self.readers_done += 1;
        self.mutex.unlock(io_mod.getIo());
        self.maybeQueueLifecycleEvent();
    }

    fn appendArtifactLocked(self: *Process, stderr: bool, bytes: []const u8) void {
        if (self.artifact_threshold == 0 and !self.artifact_eager and self.artifact == null) return;
        self.artifact_total +|= bytes.len;
        if (self.artifact_failed) return;
        if (self.artifact) |*artifact| {
            artifact.append(if (stderr) .stderr else .stdout, bytes) catch |err| {
                self.artifact_failed = true;
                debug_trace.logf("core", "unified exec artifact append failed err={s}", .{@errorName(err)});
            };
            return;
        }

        const pending = if (stderr) &self.artifact_stderr_pending else &self.artifact_stdout_pending;
        pending.appendSlice(self.alloc, bytes) catch {
            self.artifact_failed = true;
            return;
        };
        if (self.artifact_total <= self.artifact_threshold and !self.artifact_eager) return;

        var artifact = command_artifact.createCommandArtifact(
            self.alloc,
            self.artifact_capability,
            self.artifact_dir,
        ) catch |err| {
            self.artifact_failed = true;
            debug_trace.logf(
                "core",
                "unified exec command output artifact creation failed err={s} threshold={d}",
                .{ @errorName(err), self.artifact_threshold },
            );
            return;
        };
        errdefer artifact.deinit(self.alloc);
        artifact.append(.stdout, self.artifact_stdout_pending.items) catch |err| {
            self.artifact_failed = true;
            debug_trace.logf("core", "unified exec stdout artifact promotion failed err={s}", .{@errorName(err)});
            return;
        };
        artifact.append(.stderr, self.artifact_stderr_pending.items) catch |err| {
            self.artifact_failed = true;
            debug_trace.logf("core", "unified exec stderr artifact promotion failed err={s}", .{@errorName(err)});
            return;
        };
        self.artifact_stdout_pending.clearRetainingCapacity();
        self.artifact_stderr_pending.clearRetainingCapacity();
        self.artifact = artifact;
        debug_trace.logf("command_output", "command output artifact created", .{});
        debug_trace.logf(
            "command_output",
            "command output retention cap reached retained={d} cap={d}; subsequent records count only",
            .{ self.artifact_total, self.artifact_threshold },
        );
    }

    fn finalizeArtifact(self: *Process) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (self.artifact) |*artifact| {
            artifact.sync() catch |err| {
                self.artifact_failed = true;
                debug_trace.logf("core", "unified exec command artifact sync failed err={s}", .{@errorName(err)});
            };
        }
    }
};

const HeadTailBuffer = struct {
    const Snapshot = struct { bytes: []u8, total: usize, truncated: bool };
    head: std.ArrayList(u8) = .empty,
    tail: std.ArrayList(u8) = .empty,
    total: usize = 0,

    fn append(self: *HeadTailBuffer, alloc: Allocator, bytes: []const u8) !void {
        self.total +|= bytes.len;
        const head_limit = output_limit / 2;
        const tail_limit = output_limit - head_limit;
        const take = @min(head_limit -| self.head.items.len, bytes.len);
        if (take > 0) try self.head.appendSlice(alloc, bytes[0..take]);
        if (tail_limit == 0) return;
        const remainder = bytes[take..];
        const tail_input = if (remainder.len > tail_limit) remainder[remainder.len - tail_limit ..] else remainder;
        if (self.tail.items.len + tail_input.len > tail_limit) {
            const drop = self.tail.items.len + tail_input.len - tail_limit;
            const keep = self.tail.items.len -| drop;
            @memmove(self.tail.items[0..keep], self.tail.items[drop..]);
            self.tail.items.len = keep;
        }
        try self.tail.appendSlice(alloc, tail_input);
    }

    /// fork(byok): the whole stream when it fits in `requested_limit` (at
    /// most `output_limit`); otherwise its first `limit / 2` and last
    /// `limit - limit / 2` bytes, each edge moved to a code point boundary,
    /// around one marker that counts every byte left out. The text is valid
    /// UTF-8, with `\xNN` for each byte that is not, so a snapshot is the
    /// limit plus one marker for UTF-8 output and at most four times that for
    /// other bytes. Caller owns `bytes`.
    fn snapshot(self: *const HeadTailBuffer, alloc: Allocator, requested_limit: usize) !Snapshot {
        const limit = @max(@as(usize, 1), @min(output_limit, requested_limit));
        const head = self.head.items;
        const tail = self.tail.items;
        if (self.total <= limit and head.len + tail.len == self.total) {
            const bytes = try alloc.alloc(u8, self.total);
            @memcpy(bytes[0..head.len], head);
            @memcpy(bytes[head.len..], tail);
            return .{ .bytes = try ownedValidUtf8(alloc, bytes), .total = self.total, .truncated = false };
        }
        const head_kept = head[0..@min(limit / 2, head.len)];
        const shown_head = head_kept[0..headEnd(head_kept)];
        // The stored suffix reaches back into `head` only when no failed
        // append left a gap between them; a gap counts as omitted bytes.
        const suffix_start = self.total -| tail.len;
        const first_kept = @max(
            self.total -| (limit - limit / 2),
            if (suffix_start == head.len) head_kept.len else suffix_start,
        );
        var edge: [text_utils.max_incomplete_utf8_tail]u8 = undefined;
        const edge_len = @min(edge.len, self.total -| first_kept);
        self.copyRange(edge[0..edge_len], first_kept);
        const shown_from = first_kept + tailStart(edge[0..edge_len]);
        var marker_buffer: [max_cut_marker_bytes]u8 = undefined;
        const marker = cutMarker(&marker_buffer, shown_from -| shown_head.len);
        const bytes = try alloc.alloc(u8, shown_head.len + marker.len + (self.total -| shown_from));
        @memcpy(bytes[0..shown_head.len], shown_head);
        @memcpy(bytes[shown_head.len..][0..marker.len], marker);
        self.copyRange(bytes[shown_head.len + marker.len ..], shown_from);
        return .{
            .bytes = try ownedValidUtf8(alloc, bytes),
            .total = self.total,
            .truncated = shown_from > shown_head.len,
        };
    }

    /// fork(byok): copies the stream's bytes from `start` on into `dest`.
    /// Bytes before the stored suffix come from `head`, so a caller copies
    /// only a range that is stored without a gap; every index is clamped.
    fn copyRange(self: *const HeadTailBuffer, dest: []u8, start: usize) void {
        const suffix_start = self.total -| self.tail.items.len;
        const head_end = @min(suffix_start, self.head.items.len);
        const in_head = self.head.items[@min(start, head_end)..head_end];
        const from_head = @min(in_head.len, dest.len);
        @memcpy(dest[0..from_head], in_head[0..from_head]);
        const in_tail = self.tail.items[@min((start + from_head) -| suffix_start, self.tail.items.len)..];
        const from_tail = @min(in_tail.len, dest.len - from_head);
        @memcpy(dest[from_head..][0..from_tail], in_tail[0..from_tail]);
        std.debug.assert(from_head + from_tail == dest.len);
    }

    fn clone(self: *const HeadTailBuffer, alloc: Allocator) !HeadTailBuffer {
        var result: HeadTailBuffer = .{};
        errdefer result.deinit(alloc);
        try result.head.appendSlice(alloc, self.head.items);
        try result.tail.appendSlice(alloc, self.tail.items);
        result.total = self.total;
        return result;
    }

    fn deinit(self: *HeadTailBuffer, alloc: Allocator) void {
        self.head.deinit(alloc);
        self.tail.deinit(alloc);
        self.* = undefined;
    }
};

/// fork(byok): the preview Unified Exec gives by default: `max_output_tokens`
/// left out, 10,000 tokens at 4 bytes each.
pub const default_preview_bytes: usize = maxOutputBytes(null);

/// fork(byok): the marker a cut leaves where it left bytes out.
const cut_marker_format = "\n[... {d} bytes omitted ...]\n";

/// fork(byok): the longest marker a cut leaves (46 bytes on 64-bit).
pub const max_cut_marker_bytes: usize = std.fmt.count(cut_marker_format, .{std.math.maxInt(usize)});

fn cutMarker(buffer: *[max_cut_marker_bytes]u8, omitted_bytes: usize) []const u8 {
    // The buffer holds the marker with the widest count, so this cannot fail.
    return std.mem.print(buffer, cut_marker_format, .{omitted_bytes}) catch unreachable;
}

/// fork(byok): the start and the end of a text that a cut keeps; slices of
/// the text given to `ends`.
pub const Ends = struct { head: []const u8, tail: []const u8 };

/// fork(byok): the one cut rule. The whole `text` as `head` when it fits in
/// `content_bytes`; otherwise its first `content_bytes / 2` bytes and its last
/// `content_bytes - content_bytes / 2`, each edge moved to a code point
/// boundary (at most 3 bytes). Pure: no allocation.
pub fn ends(text: []const u8, content_bytes: usize) Ends {
    if (text.len <= content_bytes) return .{ .head = text, .tail = "" };
    const head = text[0 .. content_bytes / 2];
    const tail = text[text.len - (content_bytes - content_bytes / 2) ..];
    return .{ .head = head[0..headEnd(head)], .tail = tail[tailStart(tail)..] };
}

/// fork(byok): where a kept start ends so it holds no part of a character.
fn headEnd(bytes: []const u8) usize {
    return bytes.len - text_utils.incompleteUtf8Tail(bytes);
}

/// fork(byok): where a kept end starts so it holds no part of a character:
/// past its leading continuation bytes, at most a character's worth.
fn tailStart(bytes: []const u8) usize {
    const limit = @min(bytes.len, text_utils.max_incomplete_utf8_tail);
    var start: usize = 0;
    while (start < limit and bytes[start] & 0b1100_0000 == 0b1000_0000) start += 1;
    return start;
}

/// fork(byok): `bytes` itself when it is valid UTF-8; otherwise a copy with
/// `\xNN` for each byte that is not, and `bytes` is freed. Takes ownership of
/// `bytes`; the caller owns the result.
fn ownedValidUtf8(alloc: Allocator, bytes: []u8) error{OutOfMemory}![]u8 {
    if (std.unicode.utf8ValidateSlice(bytes)) return bytes;
    defer alloc.free(bytes);
    return text_utils.dupeValidUtf8(alloc, bytes);
}

/// fork(byok): stdout and stderr joined as the model sees them (stdout, a
/// newline, stderr), cut to `max_output_tokens`' preview size and never past
/// `default_preview_bytes`. A cut keeps the head and the tail around one
/// marker; its count is of this joined text, and `stdoutBytes` and
/// `stderrBytes` give the command's totals. `truncated` is set when bytes were
/// left out.
pub fn combinedPreview(
    alloc: Allocator,
    stdout: []const u8,
    stderr: []const u8,
    max_output_tokens: ?u64,
    truncated: *bool,
) ![]u8 {
    var combined: std.ArrayList(u8) = .empty;
    defer combined.deinit(alloc);
    try combined.appendSlice(alloc, stdout);
    if (stderr.len > 0) {
        if (combined.items.len > 0) try combined.append(alloc, '\n');
        try combined.appendSlice(alloc, stderr);
    }
    const limit = @max(@as(usize, 1), @min(default_preview_bytes, maxOutputBytes(max_output_tokens)));
    const shown = ends(combined.items, limit);
    truncated.* = shown.head.len != combined.items.len;
    if (!truncated.*) return combined.toOwnedSlice(alloc);
    var marker_buffer: [max_cut_marker_bytes]u8 = undefined;
    const marker = cutMarker(&marker_buffer, combined.items.len - shown.head.len - shown.tail.len);
    return std.mem.concat(alloc, u8, &.{ shown.head, marker, shown.tail });
}

test "fork(byok): a combined preview stays within the default preview size" {
    const alloc = std.testing.allocator;
    var truncated = false;
    const small = try combinedPreview(alloc, "out", "err", null, &truncated);
    defer alloc.free(small);
    try std.testing.expectEqualStrings("out\nerr", small);
    try std.testing.expect(!truncated);

    const big_out = try alloc.alloc(u8, default_preview_bytes);
    defer alloc.free(big_out);
    @memset(big_out, 'o');
    const big_err = try alloc.alloc(u8, default_preview_bytes);
    defer alloc.free(big_err);
    @memset(big_err, 'e');
    // A larger request is held to the default preview size.
    const capped = try combinedPreview(alloc, big_out, big_err, 1_000_000, &truncated);
    defer alloc.free(capped);
    try std.testing.expect(truncated);
    try std.testing.expect(capped.len <= default_preview_bytes + max_cut_marker_bytes);
    try std.testing.expect(std.mem.startsWith(u8, capped, "ooo"));
    try std.testing.expect(std.mem.endsWith(u8, capped, "eee"));
    // A smaller request is honoured.
    const smaller = try combinedPreview(alloc, big_out, "", 10, &truncated);
    defer alloc.free(smaller);
    try std.testing.expect(smaller.len <= 40 + max_cut_marker_bytes);
}

/// fork(byok): printable ASCII that differs from byte to byte, with no
/// newline, so a marker in a test's text can only come from the cut.
fn fillTestText(bytes: []u8) void {
    for (bytes, 0..) |*byte, index| byte.* = '!' + @as(u8, @intCast(index % 89));
}

/// fork(byok): checks that `text` is a prefix of `input`, one counted marker,
/// and a suffix of `input`, and that the count is exactly what is missing.
fn expectCountedCut(input: []const u8, text: []const u8) !usize {
    const open = "\n[... ";
    const close = " bytes omitted ...]\n";
    const start = std.mem.find(u8, text, open) orelse return error.TestExpectedMarker;
    const count_end = std.mem.findPos(u8, text, start, close) orelse return error.TestExpectedMarker;
    const omitted = try std.fmt.parseInt(usize, text[start + open.len .. count_end], 10);
    const head = text[0..start];
    const tail = text[count_end + close.len ..];
    try std.testing.expect(std.mem.find(u8, tail, open) == null);
    try std.testing.expect(std.mem.startsWith(u8, input, head));
    try std.testing.expect(std.mem.endsWith(u8, input, tail));
    try std.testing.expectEqual(input.len, head.len + omitted + tail.len);
    return omitted;
}

fn testSnapshot(alloc: Allocator, input: []const u8, limit: usize) !HeadTailBuffer.Snapshot {
    var buffer: HeadTailBuffer = .{};
    defer buffer.deinit(alloc);
    try buffer.append(alloc, input);
    return buffer.snapshot(alloc, limit);
}

test "fork(byok): a snapshot under its limit keeps every byte" {
    const alloc = std.testing.allocator;
    const input = try alloc.alloc(u8, 30_000);
    defer alloc.free(input);
    fillTestText(input);
    const snap = try testSnapshot(alloc, input, 40_000);
    defer alloc.free(snap.bytes);
    try std.testing.expectEqualStrings(input, snap.bytes);
    try std.testing.expect(!snap.truncated);
    try std.testing.expectEqual(@as(usize, 30_000), snap.total);
}

test "fork(byok): a cut snapshot keeps the first and the last bytes" {
    const alloc = std.testing.allocator;
    const input = try alloc.alloc(u8, 70_000);
    defer alloc.free(input);
    fillTestText(input);
    @memcpy(input[0..4], "HEAD");
    @memcpy(input[input.len - 4 ..], "TAIL");
    const snap = try testSnapshot(alloc, input, 40_000);
    defer alloc.free(snap.bytes);
    const marker = "\n[... 30000 bytes omitted ...]\n";
    try std.testing.expect(std.mem.startsWith(u8, snap.bytes, "HEAD"));
    try std.testing.expect(std.mem.endsWith(u8, snap.bytes, "TAIL"));
    try std.testing.expect(std.mem.find(u8, snap.bytes, marker) != null);
    try std.testing.expectEqual(@as(usize, 40_000 + marker.len), snap.bytes.len);
    try std.testing.expect(snap.truncated);
}

test "fork(byok): the last bytes of a snapshot span both stored halves" {
    const alloc = std.testing.allocator;
    const input = try alloc.alloc(u8, output_limit / 2 + 100);
    defer alloc.free(input);
    fillTestText(input);
    const snap = try testSnapshot(alloc, input, 40_000);
    defer alloc.free(snap.bytes);
    try std.testing.expect(std.mem.endsWith(u8, snap.bytes, input[input.len - 20_000 ..]));
    _ = try expectCountedCut(input, snap.bytes);
}

test "fork(byok): every snapshot size keeps a prefix, a suffix, and an exact count" {
    const alloc = std.testing.allocator;
    const sizes = [_]usize{
        0,                1,            19_999,           20_000,               20_001,
        39_999,           40_000,       40_001,           output_limit / 2 - 1, output_limit / 2 + 1,
        output_limit - 1, output_limit, output_limit + 1,
    };
    const limits = [_]usize{ 0, 1, 2, 40_000, output_limit };
    const input = try alloc.alloc(u8, output_limit + 1);
    defer alloc.free(input);
    fillTestText(input);
    for (sizes) |size| for (limits) |limit| {
        const snap = try testSnapshot(alloc, input[0..size], limit);
        defer alloc.free(snap.bytes);
        try std.testing.expect(std.unicode.utf8ValidateSlice(snap.bytes));
        try std.testing.expectEqual(size, snap.total);
        if (!snap.truncated) {
            try std.testing.expectEqualStrings(input[0..size], snap.bytes);
            continue;
        }
        const omitted = try expectCountedCut(input[0..size], snap.bytes);
        try std.testing.expectEqual(size -| @max(@as(usize, 1), limit), omitted);
    };
}

test "fork(byok): bytes that are not UTF-8 do not end a snapshot" {
    const alloc = std.testing.allocator;
    const invalid = try testSnapshot(alloc, "start\xffmiddle\xc0end", 40_000);
    defer alloc.free(invalid.bytes);
    try std.testing.expectEqualStrings("start\\xffmiddle\\xc0end", invalid.bytes);
    try std.testing.expect(!invalid.truncated);

    // A run of continuation bytes at the tail's cut edge moves it 3 bytes.
    const run = try alloc.alloc(u8, 80_000);
    defer alloc.free(run);
    @memset(run[0..55_000], 'a');
    @memset(run[55_000..65_000], 0x80);
    @memset(run[65_000..], 'b');
    const moved = try testSnapshot(alloc, run, 40_000);
    defer alloc.free(moved.bytes);
    try std.testing.expect(std.unicode.utf8ValidateSlice(moved.bytes));
    try std.testing.expect(std.mem.find(u8, moved.bytes, "\n[... 40003 bytes omitted ...]\n") != null);
    const moved_tail = moved.bytes[moved.bytes.len - 15_000 ..];
    try std.testing.expect(std.mem.allEqual(u8, moved_tail, 'b'));
    try std.testing.expect(std.mem.endsWith(u8, moved.bytes[0 .. moved.bytes.len - 15_000], "\\x80"));

    // A character cut at either edge leaves no part of it.
    const wide = try alloc.alloc(u8, 90_000);
    defer alloc.free(wide);
    for (0..30_000) |index| @memcpy(wide[index * 3 ..][0..3], "\u{4e2d}");
    const whole_chars = try testSnapshot(alloc, wide, 40_000);
    defer alloc.free(whole_chars.bytes);
    try std.testing.expect(std.mem.find(u8, whole_chars.bytes, "\\x") == null);
    _ = try expectCountedCut(wide, whole_chars.bytes);
    try std.testing.expectEqual(@as(usize, 19_998), std.mem.find(u8, whole_chars.bytes, "\n[...").?);
}

test "fork(byok): ends keeps a whole text or its halves on code point boundaries" {
    const whole = ends("short", 5);
    try std.testing.expectEqualStrings("short", whole.head);
    try std.testing.expectEqualStrings("", whole.tail);

    const halves = ends("abcdefghij", 4);
    try std.testing.expectEqualStrings("ab", halves.head);
    try std.testing.expectEqualStrings("ij", halves.tail);

    // "x" then three 3-byte characters then "y": the halves leave the cut
    // characters out instead of keeping a part of them.
    const text = "x\u{4e2d}\u{4e2d}\u{4e2d}y";
    const wide = ends(text, 6);
    try std.testing.expectEqualStrings("x", wide.head);
    try std.testing.expectEqualStrings("y", wide.tail);
    const wider = ends(text, 9);
    try std.testing.expectEqualStrings("x\u{4e2d}", wider.head);
    try std.testing.expectEqualStrings("\u{4e2d}y", wider.tail);

    const none = ends("abc", 0);
    try std.testing.expectEqualStrings("", none.head);
    try std.testing.expectEqualStrings("", none.tail);
    const one = ends("abc", 1);
    try std.testing.expectEqualStrings("", one.head);
    try std.testing.expectEqualStrings("c", one.tail);
}

/// fork(byok): the bytes a snapshot keeps of each stream for
/// `max_output_tokens` (10,000 when left out), at 4 bytes a token and at most
/// `output_limit`.
pub fn maxOutputBytes(max_output_tokens: ?u64) usize {
    const tokens = max_output_tokens orelse 10_000;
    const bytes = std.math.mul(usize, std.math.cast(usize, tokens) orelse output_limit, 4) catch output_limit;
    return @min(output_limit, bytes);
}

fn setNonblocking(fd: std.Io.File.Handle) !void {
    if (comptime builtin.target.os.tag == .windows) {
        return;
    } else {
        const current = std.posix.system.fcntl(fd, std.posix.F.GETFL, @as(usize, 0));
        const current_flags = switch (std.posix.errno(current)) {
            .SUCCESS => @as(usize, @intCast(current)),
            else => return error.SpawnFailed,
        };
        const next = current_flags | (@as(usize, 1) << @bitOffsetOf(std.posix.O, "NONBLOCK"));
        switch (std.posix.errno(std.posix.system.fcntl(fd, std.posix.F.SETFL, next))) {
            .SUCCESS => return,
            else => return error.SpawnFailed,
        }
    }
}

const TestOutputCapture = struct {
    mutex: std.Io.Mutex = .init,
    bytes: [4096]u8 = undefined,
    len: usize = 0,
    saw_expected_lifecycle: bool = false,
    /// fork(byok): drain ticks seen, and whether each named the lifecycle.
    drains: std.atomic.Value(u32) = .init(0),
    drains_saw_lifecycle: bool = true,

    fn drained(raw: *anyopaque, lifecycle_id: ?types.ToolLifecycleId) void {
        const self: *TestOutputCapture = @ptrCast(@alignCast(raw));
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        const id = lifecycle_id orelse types.ToolLifecycleId{ .turn_id = 0, .call_id = "" };
        if (id.turn_id != 7 or !std.mem.eql(u8, id.call_id, "command-7")) self.drains_saw_lifecycle = false;
        _ = self.drains.fetchAdd(1, .acq_rel);
    }

    fn callback(
        raw: *anyopaque,
        lifecycle_id: ?types.ToolLifecycleId,
        _: command_contract.CommandOutputStream,
        chunk: []const u8,
    ) !void {
        const self: *TestOutputCapture = @ptrCast(@alignCast(raw));
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        if (lifecycle_id) |id| {
            self.saw_expected_lifecycle = id.turn_id == 7 and
                std.mem.eql(u8, id.call_id, "command-7");
        }
        if (chunk.len > self.bytes.len - self.len) return error.NoSpaceLeft;
        @memcpy(self.bytes[self.len .. self.len + chunk.len], chunk);
        self.len += chunk.len;
    }

    fn reset(self: *TestOutputCapture) void {
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        self.len = 0;
        self.saw_expected_lifecycle = false;
    }

    fn expect(self: *TestOutputCapture, expected: []const u8) !void {
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        try std.testing.expectEqualStrings(expected, self.bytes[0..self.len]);
    }

    fn expectPrefix(self: *TestOutputCapture, expected: []const u8) !void {
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        try std.testing.expect(self.len >= expected.len);
        try std.testing.expectEqualStrings(expected, self.bytes[0..expected.len]);
    }

    fn expectLifecycle(self: *TestOutputCapture) !void {
        self.mutex.lockUncancelable(std.testing.io);
        defer self.mutex.unlock(std.testing.io);
        try std.testing.expect(self.saw_expected_lifecycle);
    }
};

const BlockingOutputCapture = struct {
    started: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    release: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn callback(
        raw: *anyopaque,
        _: ?types.ToolLifecycleId,
        _: command_contract.CommandOutputStream,
        _: []const u8,
    ) !void {
        const self: *BlockingOutputCapture = @ptrCast(@alignCast(raw));
        self.started.store(true, .release);
        while (!self.release.load(.acquire)) io_mod.sleep(std.time.ns_per_ms);
    }
};

const BlockingExecContext = struct {
    manager: *Manager,
    capture: *BlockingOutputCapture,
    finished: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *BlockingExecContext) void {
        var result = self.manager.exec(std.heap.c_allocator, .{
            .command = "printf blocked; sleep 5",
            .cwd = "/tmp",
            .yield_time_ms = 5_000,
            .output_sink = .{
                .context = @ptrCast(self.capture),
                .callback = BlockingOutputCapture.callback,
            },
        }) catch {
            self.finished.store(true, .release);
            return;
        };
        result.deinit(std.heap.c_allocator);
        self.finished.store(true, .release);
    }
};

const TerminateContext = struct {
    manager: *Manager,
    process_id: u64,
    result: bool = false,
    finished: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *TerminateContext) void {
        self.result = self.manager.terminate(self.process_id);
        self.finished.store(true, .release);
    }
};

const DelayedCancel = struct {
    flag: *std.atomic.Value(bool),
    delay_ms: u64 = 50,

    fn run(self: *DelayedCancel) void {
        io_mod.sleep(self.delay_ms * std.time.ns_per_ms);
        self.flag.store(true, .seq_cst);
    }
};

test "unified exec keeps long process addressable and polls output" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows)
            "[Console]::Out.Write('ready'); Start-Sleep -Milliseconds 1000; [Console]::Out.Write('done')"
        else
            "printf ready; sleep 1; printf done",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 750 else 250,
    });
    defer first.deinit(std.testing.allocator);
    try std.testing.expect(first.process_id != null);
    try std.testing.expectEqual(Manager.Status.running, first.status);
    const snapshots = try manager.snapshotProcesses(std.testing.allocator);
    defer Manager.freeProcessSnapshots(std.testing.allocator, snapshots);
    try std.testing.expectEqual(@as(usize, 1), snapshots.len);
    try std.testing.expectEqual(first.process_id.?, snapshots[0].process_id);
    try std.testing.expectEqual(Manager.Status.running, snapshots[0].status);

    var stdout: std.ArrayList(u8) = .empty;
    defer stdout.deinit(std.testing.allocator);
    try stdout.appendSlice(std.testing.allocator, first.stdout);

    var status = first.status;
    var polls: usize = 0;
    while (status == .running and polls < 20) : (polls += 1) {
        var next = try manager.writeStdin(std.testing.allocator, .{
            .process_id = first.process_id.?,
            .yield_time_ms = 500,
        });
        errdefer next.deinit(std.testing.allocator);
        try stdout.appendSlice(std.testing.allocator, next.stdout);
        status = next.status;
        next.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(Manager.Status.exited, status);
    try std.testing.expectEqualStrings("readydone", stdout.items);
}

test "unified exec queues one Claude continuation event from an independent cursor" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = "printf started; sleep 0.4; printf done",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .mode = .claude,
    });
    defer first.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.running, first.status);

    var events: std.ArrayList(Manager.LifecycleEvent) = .empty;
    const deadline = io_mod.milliTimestamp() + 3_000;
    while (events.items.len == 0 and io_mod.milliTimestamp() < deadline) {
        events.deinit(std.testing.allocator);
        io_mod.sleep(10 * std.time.ns_per_ms);
        events = manager.takeLifecycleEvents();
    }
    defer {
        for (events.items) |*event| event.deinit(std.testing.allocator);
        events.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), events.items.len);
    try std.testing.expectEqual(first.process_id.?, events.items[0].process_id);
    try std.testing.expectEqual(@as(?i32, 0), events.items[0].exit_code);
    try std.testing.expectEqualStrings("starteddone", events.items[0].stdout);
    try std.testing.expectError(error.UnknownProcessId, manager.writeStdin(
        std.testing.allocator,
        .{ .process_id = first.process_id.? },
    ));
    var duplicate = manager.takeLifecycleEvents();
    defer duplicate.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), duplicate.items.len);
}

test "Claude watchdog event keeps the running process addressable" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .mode = .claude,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);

    const process = manager.acquire(process_id) orelse return error.TestExpectedEqual;
    process.mutex.lockUncancelable(std.testing.io);
    process.next_watchdog_ms = io_mod.milliTimestamp() - 1;
    process.mutex.unlock(std.testing.io);
    manager.releaseActive(process);

    var events = manager.takeLifecycleEvents();
    defer {
        for (events.items) |*event| event.deinit(std.testing.allocator);
        events.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), events.items.len);
    try std.testing.expectEqual(Manager.Status.running, events.items[0].status);

    const snapshots = try manager.snapshotProcesses(std.testing.allocator);
    defer Manager.freeProcessSnapshots(std.testing.allocator, snapshots);
    try std.testing.expectEqual(@as(usize, 1), snapshots.len);
    try std.testing.expectEqual(process_id, snapshots[0].process_id);
    try std.testing.expect(manager.terminate(process_id));
}

test "Claude lifecycle trigger can be retained after host admission fails" {
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    const event = Manager.LifecycleEvent{
        .process_id = 42,
        .status = .exited,
        .exit_code = 7,
        .command = try std.testing.allocator.dupe(u8, "false"),
        .cwd = try std.testing.allocator.dupe(u8, "/tmp"),
        .stdout = try std.testing.allocator.dupe(u8, ""),
        .stderr = try std.testing.allocator.dupe(u8, "failed"),
        .started_at_ms = 1,
    };
    const command_pointer = event.command.ptr;
    try manager.retryLifecycleEventAt(event, 1_000);
    var early = manager.takeLifecycleEventsAt(1_999);
    defer early.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), early.items.len);

    var retained = manager.takeLifecycleEventsAt(2_000);
    defer {
        for (retained.items) |*item| item.deinit(std.testing.allocator);
        retained.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), retained.items.len);
    try std.testing.expectEqual(@as(u64, 42), retained.items[0].process_id);
    try std.testing.expectEqual(@as(?i32, 7), retained.items[0].exit_code);
    try std.testing.expectEqualStrings("failed", retained.items[0].stderr);
    try std.testing.expectEqual(command_pointer, retained.items[0].command.ptr);
}

test "terminate all discards lifecycle events from the prior session" {
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    const event = Manager.LifecycleEvent{
        .process_id = 7,
        .command = try std.testing.allocator.dupe(u8, "true"),
        .cwd = try std.testing.allocator.dupe(u8, "/tmp"),
        .stdout = try std.testing.allocator.dupe(u8, "done"),
        .stderr = try std.testing.allocator.dupe(u8, ""),
        .started_at_ms = 1,
    };
    try manager.retryLifecycleEventAt(event, 1_000);
    manager.terminateAll();
    var events = manager.takeLifecycleEventsAt(std.math.maxInt(i64));
    defer events.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), events.items.len);
}

test "fork(byok): a command without a terminal reads end-of-file on stdin" {
    if (!Manager.supported()) return error.SkipZigTest;
    const windows = builtin.target.os.tag == .windows;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    // `cat` ends only when its input ends. A closed pipe would end it too, so
    // the `-p` branch pins the null device, which `rg PATTERN` needs to search
    // the folder instead of an empty stdin.
    var result = try manager.exec(std.testing.allocator, .{
        .command = if (windows)
            "$line = [Console]::In.ReadLine(); if ($null -eq $line) { [Console]::Out.Write('eof') } else { [Console]::Out.Write('line') }"
        else
            "cat; if [ -p /dev/stdin ]; then printf pipe; else printf eof; fi",
        .cwd = if (windows) "." else "/tmp",
        .yield_time_ms = if (windows) 20_000 else 5_000,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, result.status);
    try std.testing.expect(result.process_id == null);
    try std.testing.expectEqualStrings("eof", result.stdout);
    try std.testing.expectEqual(@as(?i32, 0), result.exit_code);
}

test "non-tty write_stdin accepts polling and control-c only" {
    if (!Manager.supported()) return error.SkipZigTest;
    const windows = builtin.target.os.tag == .windows;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = if (windows) "Start-Sleep -Seconds 30" else "sleep 30",
        .cwd = if (windows) "." else "/tmp",
        .yield_time_ms = if (windows) 1_000 else 250,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);
    try std.testing.expectError(error.ProcessStdinClosed, manager.writeStdinNonblocking(
        std.testing.allocator,
        .{ .process_id = process_id, .chars = "input" },
    ));
    // fork(byok): control-C needs no stdin. On Windows it ends the command's
    // job, and this is the test of that branch of `Process.write`.
    var interrupted = try manager.writeStdin(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "\x03",
        .yield_time_ms = if (windows) 5_000 else 2_000,
    });
    defer interrupted.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, interrupted.status);
}

test "tty control-c interrupts the foreground process group" {
    if (!Manager.supported() or !pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .tty = true,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);

    var interrupted = try manager.writeStdin(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "\x03",
        .yield_time_ms = 2_000,
    });
    defer interrupted.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, interrupted.status);
}

test "fork(byok): unified exec tells its sink after each drain, also an empty one" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var capture = TestOutputCapture{};
    const sink: Manager.OutputSink = .{
        .context = @ptrCast(&capture),
        .lifecycle_id = .{ .turn_id = 7, .call_id = "command-7" },
        .callback = TestOutputCapture.callback,
        .drained = TestOutputCapture.drained,
    };
    var quiet = try manager.exec(std.testing.allocator, .{
        .command = "true",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
        .output_sink = sink,
    });
    defer quiet.deinit(std.testing.allocator);
    const quiet_drains = capture.drains.load(.acquire);
    try std.testing.expect(quiet_drains >= 1);
    try capture.expect("");
    try std.testing.expect(capture.drains_saw_lifecycle);
    // Never called after the operation returns.
    try std.testing.expectEqual(quiet_drains, capture.drains.load(.acquire));

    capture.reset();
    capture.drains.store(0, .release);
    var printed = try manager.exec(std.testing.allocator, .{
        .command = "printf ready",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .output_sink = sink,
    });
    defer printed.deinit(std.testing.allocator);
    try capture.expect("ready");
    try std.testing.expect(capture.drains.load(.acquire) >= 1);
}

test "unified exec projects live and between-poll output through one sink" {
    if (!Manager.supported()) return error.SkipZigTest;
    if (!pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var capture = TestOutputCapture{};
    const sink: Manager.OutputSink = .{
        .context = @ptrCast(&capture),
        .lifecycle_id = .{ .turn_id = 7, .call_id = "command-7" },
        .callback = TestOutputCapture.callback,
    };

    var first = try manager.exec(std.testing.allocator, .{
        .command = "printf ready; sleep 1; i=1; while [ \"$i\" -le 60 ]; do printf 'chunk_%02d\\n' \"$i\"; sleep 0.01; i=$((i+1)); done; sleep 1",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .output_sink = sink,
        .tty = true,
    });
    const process_id = first.process_id.?;
    defer first.deinit(std.testing.allocator);
    try capture.expect("ready");
    try capture.expectLifecycle();

    capture.reset();
    io_mod.sleep(1050 * std.time.ns_per_ms);
    try capture.expect("");

    var second = try manager.writeStdin(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "x",
        .yield_time_ms = 250,
        .output_sink = sink,
    });
    defer second.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, second.stdout, "chunk_") != null);
    try capture.expectPrefix(second.stdout);
    try capture.expectLifecycle();
    try std.testing.expect(manager.terminate(process_id));
}

test "blocked output sink does not hold process control or reader threads" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.heap.c_allocator);
    defer manager.deinit();
    var capture = BlockingOutputCapture{};
    var exec_context = BlockingExecContext{
        .manager = &manager,
        .capture = &capture,
    };
    const exec_thread = try io_mod.spawn(.{}, BlockingExecContext.run, .{&exec_context});

    const started_deadline = io_mod.milliTimestamp() + 2_000;
    while (!capture.started.load(.acquire) and io_mod.milliTimestamp() < started_deadline) {
        io_mod.sleep(std.time.ns_per_ms);
    }
    if (!capture.started.load(.acquire)) {
        capture.release.store(true, .release);
        exec_thread.join();
        return error.TestExpectedEqual;
    }

    var terminate_context = TerminateContext{ .manager = &manager, .process_id = 1 };
    const terminate_thread = io_mod.spawn(.{}, TerminateContext.run, .{&terminate_context}) catch |err| {
        capture.release.store(true, .release);
        exec_thread.join();
        return err;
    };
    const control_deadline = io_mod.milliTimestamp() + 2_000;
    while (!terminate_context.finished.load(.acquire) and io_mod.milliTimestamp() < control_deadline) {
        io_mod.sleep(std.time.ns_per_ms);
    }
    const control_finished_before_sink_release = terminate_context.finished.load(.acquire);
    capture.release.store(true, .release);
    terminate_thread.join();
    exec_thread.join();

    try std.testing.expect(control_finished_before_sink_release);
    try std.testing.expect(terminate_context.result);
    try std.testing.expect(exec_context.finished.load(.acquire));
}

test "unified exec cancellation hands off before preserving the live process" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.heap.c_allocator);
    defer manager.deinit();
    var cancel_flag = std.atomic.Value(bool).init(false);
    var delayed = DelayedCancel{ .flag = &cancel_flag };
    const cancel_thread = try io_mod.spawn(.{}, DelayedCancel.run, .{&delayed});

    const started_ms = io_mod.milliTimestamp();
    var result = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = max_yield_ms,
        .cancel_flag = &cancel_flag,
    });
    cancel_thread.join();
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(Manager.Status.running, result.status);
    try std.testing.expect(io_mod.milliTimestamp() - started_ms >= initial_min_yield_ms);
    try std.testing.expect(io_mod.milliTimestamp() - started_ms < 2_000);
    try std.testing.expect(manager.terminate(result.process_id.?));
}

test "unified exec cancellation releases an empty poll without consuming the process" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.heap.c_allocator);
    defer manager.deinit();
    var running = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
    });
    const process_id = running.process_id.?;
    running.deinit(std.testing.allocator);

    var cancel_flag = std.atomic.Value(bool).init(false);
    var delayed = DelayedCancel{ .flag = &cancel_flag };
    const cancel_thread = try io_mod.spawn(.{}, DelayedCancel.run, .{&delayed});
    const started_ms = io_mod.milliTimestamp();
    var result = try manager.writeStdin(std.testing.allocator, .{
        .process_id = process_id,
        .yield_time_ms = max_poll_yield_ms,
        .cancel_flag = &cancel_flag,
    });
    cancel_thread.join();
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(Manager.Status.running, result.status);
    try std.testing.expectEqual(process_id, result.process_id.?);
    try std.testing.expect(io_mod.milliTimestamp() - started_ms < 2_000);
    try std.testing.expect(manager.terminate(process_id));
}

test "unified exec returns short commands synchronously" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var result = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows)
            "[Console]::Out.Write('synchronous')"
        else
            "printf synchronous",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 2_000 else 250,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, result.status);
    try std.testing.expect(result.process_id == null);
    try std.testing.expectEqualStrings("synchronous", result.stdout);
    try std.testing.expectEqual(@as(i32, 0), result.exit_code.?);
}

test "unified exec Windows resolver runs commands through installed Git Bash" {
    if (builtin.target.os.tag != .windows) return error.SkipZigTest;
    var shell_buffer: [4096]u8 = undefined;
    const shell = shell_resolver.configuredOrDefaultLoginShellInto(&shell_buffer);
    if (!std.ascii.eqlIgnoreCase(std.Io.Dir.path.basename(shell), "bash.exe"))
        return error.SkipZigTest;

    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var result = try manager.exec(std.testing.allocator, .{
        .command = "printf git-bash",
        .cwd = ".",
        .shell = shell,
        .yield_time_ms = 5_000,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, result.status);
    try std.testing.expectEqualStrings("git-bash", result.stdout);
}

test "unified exec retains oversized output in command artifacts" {
    if (!Manager.supported()) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "artifacts");
    const artifact_dir = try io_mod.dirRealpathAlloc(std.testing.allocator, tmp.dir, "artifacts");
    defer std.testing.allocator.free(artifact_dir);

    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var result = try manager.exec(std.testing.allocator, .{
        .command = "printf '0123456789'",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .command_artifact_dir = artifact_dir,
        .command_artifact_threshold = 4,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.stdout_file != null);
    var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), result.stdout_file.?, .{});
    defer file.close(io_mod.getIo());
    const stored = try io_mod.readFileToEnd(std.testing.allocator, &file, 1024);
    defer std.testing.allocator.free(stored);
    try std.testing.expectEqualStrings("0123456789", stored);
}

test "unified exec writes interactive input without blocking the caller" {
    if (!Manager.supported()) return error.SkipZigTest;
    if (!pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows)
            "$line = [Console]::In.ReadLine(); [Console]::Out.Write(('got:{0}' -f $line))"
        else
            "IFS= read -r line; printf 'got:%s' \"$line\"",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 1_000 else 250,
        .tty = true,
    });
    defer first.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.running, first.status);
    var second = try manager.writeStdin(std.testing.allocator, .{
        .process_id = first.process_id.?,
        .chars = "hello\n",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 5_000 else 2_000,
    });
    defer second.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, second.status);
    try std.testing.expect(std.mem.find(u8, second.stdout, "got:hello") != null);
}

test "tty input racing with exit returns the final process result" {
    if (!Manager.supported() or !pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = "printf final; sleep 0.35",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .tty = true,
    });
    const process_id = first.process_id.?;
    try std.testing.expect(std.mem.find(u8, first.stdout, "final") != null);
    first.deinit(std.testing.allocator);
    io_mod.sleep(250 * std.time.ns_per_ms);

    var final = try manager.writeStdin(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "late input\n",
    });
    defer final.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, final.status);
}

test "unified exec nonblocking writes return a live process immediately" {
    if (!Manager.supported()) return error.SkipZigTest;
    if (!pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = "IFS= read -r line; printf 'got:%s' \"$line\"; sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
        .tty = true,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);

    var second = try manager.writeStdinNonblocking(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "hello\n",
        .yield_time_ms = max_poll_yield_ms,
    });
    defer second.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.running, second.status);
    try std.testing.expectEqual(process_id, second.process_id.?);
    try std.testing.expect(manager.terminate(process_id));
}

test "unified exec activates the observer before a direct write can fail" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows) "Start-Sleep -Seconds 30" else "sleep 30",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 1_000 else 250,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);

    // A non-TTY command rejects arbitrary input on every host. Use that
    // deterministic failure instead of depending on platform pipe capacity.
    try std.testing.expectError(error.ProcessStdinClosed, manager.writeStdinNonblocking(
        std.testing.allocator,
        .{ .process_id = process_id, .chars = "input" },
    ));

    const process = manager.acquire(process_id) orelse return error.ProcessUnavailable;
    defer manager.releaseActive(process);
    process.mutex.lockUncancelable(io_mod.getIo());
    const observer_active = process.observer_active;
    process.mutex.unlock(io_mod.getIo());
    try std.testing.expect(observer_active);
}

test "unified exec direct control stays responsive during a model poll" {
    if (!Manager.supported()) return error.SkipZigTest;
    if (!pseudo_terminal.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var first = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows)
            "$first = [Console]::In.ReadLine(); [Console]::Out.Write(\"model:$first\"); [void][Console]::In.ReadLine()"
        else
            "IFS= read -r first; printf 'model:%s' \"$first\"; IFS= read -r second",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = 250,
        .tty = true,
    });
    const process_id = first.process_id.?;
    first.deinit(std.testing.allocator);

    const Poll = struct {
        manager: *Manager,
        process_id: u64,
        entered: std.atomic.Value(bool) = .init(false),
        failure: ?anyerror = null,
        status: ?Manager.Status = null,
        stdout: [64]u8 = undefined,
        stdout_len: usize = 0,

        fn run(self: *@This()) void {
            self.entered.store(true, .release);
            var result = self.manager.writeStdin(std.testing.allocator, .{
                .process_id = self.process_id,
                .yield_time_ms = max_poll_yield_ms,
            }) catch |err| {
                self.failure = err;
                return;
            };
            self.status = result.status;
            self.stdout_len = @min(self.stdout.len, result.stdout.len);
            @memcpy(self.stdout[0..self.stdout_len], result.stdout[0..self.stdout_len]);
            result.deinit(std.testing.allocator);
        }
    };
    var poll = Poll{ .manager = &manager, .process_id = process_id };
    const thread = try io_mod.spawn(.{}, Poll.run, .{&poll});
    while (!poll.entered.load(.acquire)) io_mod.sleep(std.time.ns_per_ms);
    // Give the poller enough time to enter its bounded wait. This reproduces
    // the old global-operation-lock stall without making the assertion depend
    // on private manager state.
    io_mod.sleep(50 * std.time.ns_per_ms);

    const started = io_mod.milliTimestamp();
    var direct = try manager.writeStdinNonblocking(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "hello\n",
        .yield_time_ms = max_poll_yield_ms,
    });
    const elapsed = io_mod.milliTimestamp() - started;
    try std.testing.expectEqual(Manager.Status.running, direct.status);
    try std.testing.expect(elapsed < 1_000);
    var observed = std.mem.find(u8, direct.stdout, "model:hello") != null;
    direct.deinit(std.testing.allocator);

    const observation_deadline = io_mod.milliTimestamp() + 2_000;
    while (!observed and io_mod.milliTimestamp() < observation_deadline) {
        io_mod.sleep(5 * std.time.ns_per_ms);
        var observation = try manager.writeStdinNonblocking(std.testing.allocator, .{
            .process_id = process_id,
        });
        observed = std.mem.find(u8, observation.stdout, "model:hello") != null;
        observation.deinit(std.testing.allocator);
    }
    try std.testing.expect(observed);

    var finish = try manager.writeStdinNonblocking(std.testing.allocator, .{
        .process_id = process_id,
        .chars = "done\n",
    });
    finish.deinit(std.testing.allocator);
    thread.join();
    try std.testing.expect(poll.failure == null);
    try std.testing.expectEqual(Manager.Status.exited, poll.status.?);
    try std.testing.expect(std.mem.find(u8, poll.stdout[0..poll.stdout_len], "model:hello") != null);
}

test "unified exec clamps empty polls and retains head tail bounds" {
    try std.testing.expectEqual(@as(u64, 250), clampInitialYield(0));
    try std.testing.expectEqual(@as(u64, 30_000), clampInitialYield(100_000));
    try std.testing.expectEqual(@as(u64, 5_000), clampPollYield(0));
    try std.testing.expectEqual(@as(u64, 300_000), clampPollYield(500_000));
    var buffer: HeadTailBuffer = .{};
    defer buffer.deinit(std.testing.allocator);
    const bytes = @as([(output_limit + 100)]u8, @splat('x'));
    try buffer.append(std.testing.allocator, &bytes);
    const snap = try buffer.snapshot(std.testing.allocator, output_limit);
    defer std.testing.allocator.free(snap.bytes);
    try std.testing.expect(snap.truncated);
    try std.testing.expect(snap.bytes.len <= output_limit + 64);

    var utf8_buffer: HeadTailBuffer = .{};
    defer utf8_buffer.deinit(std.testing.allocator);
    try utf8_buffer.append(std.testing.allocator, "😀");
    const utf8_snap = try utf8_buffer.snapshot(std.testing.allocator, 2);
    defer std.testing.allocator.free(utf8_snap.bytes);
    try std.testing.expect(std.unicode.utf8ValidateSlice(utf8_snap.bytes));
}

test "unified exec manager cleanup terminates a still-running process group" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    var manager_live = true;
    defer if (manager_live) manager.deinit();
    var running = try manager.exec(std.testing.allocator, .{
        .command = if (builtin.target.os.tag == .windows)
            "$child = Start-Process -FilePath ($PSHOME + '\\powershell.exe') -ArgumentList '-NoLogo','-NoProfile','-Command','Start-Sleep -Seconds 30' -NoNewWindow -PassThru; [Console]::Out.WriteLine($child.Id); Wait-Process -Id $child.Id"
        else
            "sleep 30 & child=$!; printf '%d\\n' \"$child\"; wait",
        .cwd = if (builtin.target.os.tag == .windows) "." else "/tmp",
        .yield_time_ms = if (builtin.target.os.tag == .windows) 1_000 else 250,
    });
    defer running.deinit(std.testing.allocator);
    // Shell and child startup are not part of the manager's cleanup budget.
    // Wait for the complete PID line, including when it arrives after yield.
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(std.testing.allocator);
    try output.appendSlice(std.testing.allocator, running.stdout);
    const startup_deadline = io_mod.milliTimestamp() + 10_000;
    while (std.mem.findScalar(u8, output.items, '\n') == null) {
        try std.testing.expect(io_mod.milliTimestamp() < startup_deadline);
        try std.testing.expect(output.items.len < 32);
        const process_id = running.process_id orelse return error.TestExpectedLiveProcess;
        var polled = try manager.writeStdin(std.testing.allocator, .{ .process_id = process_id });
        defer polled.deinit(std.testing.allocator);
        try output.appendSlice(std.testing.allocator, polled.stdout);
        try std.testing.expectEqualStrings("", polled.stderr);
    }
    const child_pid = try std.fmt.parseInt(u32, std.mem.trim(u8, output.items, "\r\n"), 10);
    const started = io_mod.milliTimestamp();
    manager.deinit();
    manager_live = false;
    const elapsed = io_mod.milliTimestamp() - started;
    try std.testing.expect(elapsed < 2_000);
    const deadline = io_mod.milliTimestamp() + 2_000;
    if (builtin.target.os.tag == .windows) {
        while (!WindowsProcessProbe.exited(child_pid) and io_mod.milliTimestamp() < deadline)
            io_mod.sleep(10 * std.time.ns_per_ms);
        try std.testing.expect(WindowsProcessProbe.exited(child_pid));
    } else {
        while (io_mod.milliTimestamp() < deadline) {
            std.posix.kill(@intCast(child_pid), @fromBackingInt(@intCast(0))) catch |err| switch (err) {
                error.ProcessNotFound => break,
                else => return err,
            };
            io_mod.sleep(10 * std.time.ns_per_ms);
        }
        try std.testing.expectError(
            error.ProcessNotFound,
            std.posix.kill(@intCast(child_pid), @fromBackingInt(@intCast(0))),
        );
    }
}

test "unified exec explicitly terminates a live session" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var running = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
    });
    const process_id = running.process_id.?;
    running.deinit(std.testing.allocator);
    try std.testing.expect(manager.terminate(process_id));
    try std.testing.expect(!manager.terminate(process_id));
    try std.testing.expectError(error.UnknownProcessId, manager.writeStdin(
        std.testing.allocator,
        .{ .process_id = process_id },
    ));
}

test "unified exec terminateAll clears live sessions and preserves the manager" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var running = try manager.exec(std.testing.allocator, .{
        .command = "sleep 30",
        .cwd = "/tmp",
        .yield_time_ms = 250,
    });
    const process_id = running.process_id.?;
    running.deinit(std.testing.allocator);

    manager.terminateAll();
    try std.testing.expectError(error.UnknownProcessId, manager.writeStdin(
        std.testing.allocator,
        .{ .process_id = process_id },
    ));

    var result = try manager.exec(std.testing.allocator, .{
        .command = "printf reusable",
        .cwd = "/tmp",
        .yield_time_ms = 250,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, result.status);
    try std.testing.expectEqualStrings("reusable", result.stdout);
}

test "unified exec drains large output without unbounded retained memory" {
    if (!Manager.supported()) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var result = try manager.exec(std.testing.allocator, .{
        .command = "yes x | head -c 2000000",
        .cwd = "/tmp",
        .yield_time_ms = 5_000,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, result.status);
    try std.testing.expectEqual(@as(usize, 2_000_000), result.stdout_bytes);
    try std.testing.expect(result.stdout.len <= output_limit + 64);
    try std.testing.expect(result.stdout_truncated);
}

test "fork(byok): a command's output keeps its start, its end, and its exit code" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var short = try manager.exec(std.testing.allocator, .{
        .command = "yes 0123456789 | head -n 3000",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
    });
    defer short.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, short.status);
    try std.testing.expectEqual(@as(usize, 33_000), short.stdout.len);
    try std.testing.expect(!short.stdout_truncated);

    var long = try manager.exec(std.testing.allocator, .{
        .command = "yes 0123456789 | head -n 7000; echo FINAL_VERDICT_OK; exit 3",
        .cwd = "/tmp",
        .yield_time_ms = 10_000,
    });
    defer long.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.exited, long.status);
    try std.testing.expectEqual(@as(?i32, 3), long.exit_code);
    try std.testing.expectEqual(@as(usize, 77_017), long.stdout_bytes);
    try std.testing.expect(long.stdout_truncated);
    try std.testing.expect(std.mem.startsWith(u8, long.stdout, "0123456789\n"));
    try std.testing.expect(std.mem.endsWith(u8, long.stdout, "0123456789\nFINAL_VERDICT_OK\n"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, long.stdout, " bytes omitted ...]\n"));
    try std.testing.expect(std.mem.find(u8, long.stdout, "\n[... 37017 bytes omitted ...]\n") != null);
}

/// fork(byok): counts the end notices a test's commands give.
const TestEndNotice = struct {
    var ids: [4]u64 = .{ 0, 0, 0, 0 };
    var count: std.atomic.Value(u32) = .init(0);

    fn notify(id: u64) void {
        const index = count.fetchAdd(1, .acq_rel);
        if (index < ids.len) ids[index] = id;
    }

    fn reset() void {
        count.store(0, .release);
        ids = .{ 0, 0, 0, 0 };
    }

    fn waitFor(wanted: u32) u32 {
        var waited_ms: u32 = 0;
        while (count.load(.acquire) < wanted and waited_ms < 5_000) : (waited_ms += 5) io_mod.sleep(5 * std.time.ns_per_ms);
        return count.load(.acquire);
    }
};

test "fork(byok): a command gets child_env's variables, the extra ones, and the folder first or last on PATH" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    const extra = [_]command_runner.EnvironmentVariable{.{ .name = child_env.bridge_token_name, .value = "lent" }};
    for ([_]bool{ false, true }) |tty| for ([_]bool{ false, true }) |first| {
        var result = try manager.exec(std.testing.allocator, .{
            .command = "printf '%s|%s|%s|%s|%s' \"$FX_SESSION_ID\" \"$FX_AGENT\" \"$FX_TOOL_TOKEN\" \"${PATH%%:*}\" \"${PATH##*:}\"",
            .cwd = "/tmp",
            .tty = tty and pseudo_terminal.supported(),
            .yield_time_ms = 5_000,
            .identity = .{ .session_id = "chat-7", .agent = "reviewer" },
            .extra_environment = &extra,
            .path_folder = .{ .folder = "/opt/fxtool-test-bin", .first = first },
        });
        defer result.deinit(std.testing.allocator);
        try std.testing.expectEqual(Manager.Status.exited, result.status);
        const got = std.mem.trimEnd(u8, result.stdout, "\r\n");
        try std.testing.expect(std.mem.startsWith(u8, got, "chat-7|reviewer|lent|"));
        const path_ends = got["chat-7|reviewer|lent|".len..];
        if (first) {
            try std.testing.expect(std.mem.startsWith(u8, path_ends, "/opt/fxtool-test-bin|"));
            try std.testing.expect(!std.mem.endsWith(u8, path_ends, "|/opt/fxtool-test-bin"));
        } else {
            try std.testing.expect(std.mem.endsWith(u8, path_ends, "|/opt/fxtool-test-bin"));
            try std.testing.expect(!std.mem.startsWith(u8, path_ends, "/opt/fxtool-test-bin|"));
        }
    };
}

test "fork(byok): a command gets no bridge variables that this request did not lend" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    const environment_scope = @import("../shared/environment_scope.zig");
    var outer = try io_mod.cloneEnvironMap(std.testing.allocator);
    {
        errdefer outer.deinit();
        try outer.put(child_env.bridge_socket_name, "/tmp/outer-socket");
        try outer.put(child_env.bridge_token_name, "outer-token");
    }
    const environment = environment_scope.Environment.create(std.testing.allocator, outer) catch |err| {
        outer.deinit();
        return err;
    };
    defer environment.release();
    const guard = environment_scope.enter(environment);
    defer guard.leave();
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    var result = try manager.exec(std.testing.allocator, .{
        .command = "printf '[%s][%s]' \"${FX_TOOL_SOCKET-unset}\" \"${FX_TOOL_TOKEN-unset}\"",
        .cwd = "/tmp",
        .yield_time_ms = 5_000,
    });
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("[unset][unset]", result.stdout);
}

test "fork(byok): a command an embedded runtime starts gets the host's home and none of the runtime's own values" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    const environment_scope = @import("../shared/environment_scope.zig");
    const alloc = std.testing.allocator;
    const own_names = [_][]const u8{ "OPENAI_API_KEY", "FX_RESPONSES_BASE_URL", "FX_EMBEDDED_RUNTIME" };
    var inherited = try io_mod.cloneEnvironMap(alloc);
    var own = std.process.Environ.Map.init(alloc);
    {
        errdefer inherited.deinit();
        errdefer own.deinit();
        try inherited.put("HOME", "/Users/example");
        // The test runner's own environment may hold these.
        for (own_names) |name| _ = inherited.swapRemove(name);
        try own.put("HOME", "/state/a");
        try own.put("OPENAI_API_KEY", "key-a");
        try own.put("FX_RESPONSES_BASE_URL", "http://127.0.0.1:9/v1");
        try own.put("FX_EMBEDDED_RUNTIME", "1");
    }
    const environment = environment_scope.Environment.createSplit(alloc, inherited, own) catch |err| {
        inherited.deinit();
        own.deinit();
        return err;
    };
    defer environment.release();
    const guard = environment_scope.enter(environment);
    defer guard.leave();
    var manager = Manager.init(alloc);
    defer manager.deinit();
    var result = try manager.exec(alloc, .{
        .command = "printf '[%s][%s][%s][%s]' \"$HOME\" \"${OPENAI_API_KEY-unset}\" \"${FX_RESPONSES_BASE_URL-unset}\" \"${FX_EMBEDDED_RUNTIME-unset}\"",
        .cwd = "/tmp",
        .yield_time_ms = 5_000,
    });
    defer result.deinit(alloc);
    try std.testing.expectEqualStrings("[/Users/example][unset][unset][unset]", result.stdout);
    // fx itself still reads the runtime's own home and key.
    try std.testing.expectEqualStrings("/state/a", io_mod.getenv("HOME").?);
    try std.testing.expectEqualStrings("key-a", io_mod.getenv("OPENAI_API_KEY").?);
}

test "fork(byok): the end notice comes once when the shell ends, also for a command that never starts" {
    if (!Manager.supported() or builtin.target.os.tag == .windows) return error.SkipZigTest;
    var manager = Manager.init(std.testing.allocator);
    defer manager.deinit();
    TestEndNotice.reset();
    {
        var result = try manager.exec(std.testing.allocator, .{
            .command = "true",
            .cwd = "/tmp",
            .yield_time_ms = 5_000,
            .end_notice = .{ .id = 11, .notify = TestEndNotice.notify },
        });
        defer result.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(u32, 1), TestEndNotice.waitFor(1));
    try std.testing.expectEqual(@as(u64, 11), TestEndNotice.ids[0]);

    // A command that outlives its yield tells it when it ends later.
    var running = try manager.exec(std.testing.allocator, .{
        .command = "sleep 0.3",
        .cwd = "/tmp",
        .yield_time_ms = 1,
        .end_notice = .{ .id = 12, .notify = TestEndNotice.notify },
    });
    defer running.deinit(std.testing.allocator);
    try std.testing.expectEqual(Manager.Status.running, running.status);
    try std.testing.expectEqual(@as(u32, 1), TestEndNotice.count.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), TestEndNotice.waitFor(2));
    try std.testing.expectEqual(@as(u64, 12), TestEndNotice.ids[1]);

    // A cwd that does not exist fails the spawn; the notice still comes.
    try std.testing.expectError(error.FileNotFound, manager.exec(std.testing.allocator, .{
        .command = "true",
        .cwd = "/tmp/fx-unified-exec-no-such-folder",
        .end_notice = .{ .id = 13, .notify = TestEndNotice.notify },
    }));
    try std.testing.expectEqual(@as(u32, 3), TestEndNotice.waitFor(3));
    try std.testing.expectEqual(@as(u64, 13), TestEndNotice.ids[2]);
    io_mod.sleep(50 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(u32, 3), TestEndNotice.count.load(.acquire));
}
