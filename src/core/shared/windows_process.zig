//! Windows process control for the places POSIX uses process groups and
//! signals: a Job object holds a child and everything it starts, and is
//! killed as a whole; a single process is ended by id with TerminateProcess.
//! Every declaration here is Windows-only; other targets get empty structs.

const std = @import("std");
const builtin = @import("builtin");

pub const is_windows = builtin.target.os.tag == .windows;

const windows = std.os.windows;

/// A Job object configured with KILL_ON_JOB_CLOSE: closing the last handle
/// to it, which fx's own exit does, ends every process in it.
pub const Job = if (is_windows) struct {
    handle: windows.HANDLE,

    const job_object_extended_limit_information: c_int = 9;
    const job_object_limit_kill_on_job_close: windows.DWORD = 0x00002000;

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

    /// Creates a kill-on-close job and puts `process` in it. Start the child
    /// suspended and resume it (`resumeThread`) after this, so nothing it
    /// starts escapes the job.
    pub fn create(process: windows.HANDLE) error{ JobObjectCreateFailed, JobObjectConfigureFailed, JobObjectAssignFailed }!@This() {
        const handle = CreateJobObjectW(null, null) orelse return error.JobObjectCreateFailed;
        errdefer windows.CloseHandle(handle);
        var limits = ExtendedLimitInformation{};
        limits.basic_limit_information.limit_flags = job_object_limit_kill_on_job_close;
        if (SetInformationJobObject(handle, job_object_extended_limit_information, &limits, @sizeOf(ExtendedLimitInformation)) == .FALSE)
            return error.JobObjectConfigureFailed;
        if (AssignProcessToJobObject(handle, process) == .FALSE) return error.JobObjectAssignFailed;
        return .{ .handle = handle };
    }

    /// Ends every process in the job.
    pub fn terminate(self: @This()) void {
        _ = TerminateJobObject(self.handle, 1);
    }

    /// Closes the job, which also ends whatever is still in it.
    pub fn close(self: @This()) void {
        windows.CloseHandle(self.handle);
    }

    pub fn fromInt(value: usize) @This() {
        return .{ .handle = @ptrFromInt(value) };
    }

    pub fn toInt(self: @This()) usize {
        return @intFromPtr(self.handle);
    }
} else struct {};

/// Resumes a child started with `start_suspended`.
pub fn resumeThread(thread: if (is_windows) windows.HANDLE else void) error{ProcessResumeFailed}!void {
    if (comptime !is_windows) return;
    if (ResumeThread(thread) == std.math.maxInt(windows.DWORD)) return error.ProcessResumeFailed;
}

/// The process id behind a process handle, 0 when it cannot be read.
pub fn processId(process: if (is_windows) windows.HANDLE else void) u32 {
    if (comptime !is_windows) return 0;
    return GetProcessId(process);
}

/// Ends the process with id `pid`, if it still runs and fx may end it.
/// Returns whether TerminateProcess succeeded.
pub fn terminatePid(pid: u32) bool {
    if (comptime !is_windows) return false;
    const process_terminate: windows.DWORD = 0x0001;
    const handle = OpenProcess(process_terminate, .FALSE, pid) orelse return false;
    defer windows.CloseHandle(handle);
    return TerminateProcess(handle, 1) != .FALSE;
}

/// Whether the process with id `pid` has exited (or cannot be opened).
pub fn pidExited(pid: u32) bool {
    if (comptime !is_windows) return true;
    const synchronize: windows.DWORD = 0x00100000;
    const handle = OpenProcess(synchronize, .FALSE, pid) orelse return true;
    defer windows.CloseHandle(handle);
    return WaitForSingleObject(handle, 0) == 0;
}

/// Waits at most `ms` milliseconds (forever at `std.math.maxInt(u32)`) for
/// `process` to exit; returns whether it did.
pub fn waitProcess(process: HANDLE, ms: u32) bool {
    if (comptime !is_windows) return true;
    return WaitForSingleObject(process, ms) == 0;
}

/// Ends `process` with status 1; returns whether TerminateProcess succeeded.
pub fn terminateProcess(process: HANDLE) bool {
    if (comptime !is_windows) return false;
    return TerminateProcess(process, 1) != .FALSE;
}

/// Sleeps the calling thread without `std.Io`, as POSIX code uses nanosleep.
pub fn sleepMs(ms: u32) void {
    if (comptime !is_windows) return;
    Sleep(ms);
}

const winapi = if (is_windows) std.builtin.CallingConvention.winapi else std.builtin.CallingConvention.c;
const HANDLE = if (is_windows) windows.HANDLE else *anyopaque;
const DWORD = u32;
const BOOL = if (is_windows) windows.BOOL else c_int;

extern "kernel32" fn CreateJobObjectW(attributes: ?*anyopaque, name: ?[*:0]const u16) callconv(winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, info_class: c_int, info: *const anyopaque, info_len: DWORD) callconv(winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, process: HANDLE) callconv(winapi) BOOL;
extern "kernel32" fn TerminateJobObject(job: HANDLE, exit_code: c_uint) callconv(winapi) BOOL;
extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(winapi) DWORD;
extern "kernel32" fn GetProcessId(process: HANDLE) callconv(winapi) DWORD;
extern "kernel32" fn OpenProcess(desired_access: DWORD, inherit_handle: BOOL, process_id: DWORD) callconv(winapi) ?HANDLE;
extern "kernel32" fn TerminateProcess(process: HANDLE, exit_code: c_uint) callconv(winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(handle: HANDLE, milliseconds: DWORD) callconv(winapi) DWORD;
extern "kernel32" fn Sleep(milliseconds: DWORD) callconv(winapi) void;
