//! fork(byok): fx's full ACP kernel inside a native host process
//! (libfx_core, `include/fx.h`). The host speaks ACP over two byte queues
//! instead of stdin and stdout. Unlike the libfx Node addon, this runs the
//! full kernel: fx's native tools, its own HTTP stack and the host's tools
//! declared at initialize (`clientCapabilities.libfx.tools`).
const std = @import("std");
const acp = @import("../../acp/server.zig");
const jsonrpc = @import("../../acp/jsonrpc.zig");
const io_mod = @import("../shared/io.zig");
const http_pool = @import("../shared/http_pool.zig");
const byte_queue = @import("byte_queue.zig");
const builtin_context = @import("../../builtins/context.zig");
const builtin_gateway = @import("../../builtins/gateway.zig");
const builtin_providers = @import("../../builtins/providers.zig");
const builtin_modes = @import("../../builtins/modes.zig");
const shell_process_provider = @import("../../tools/shell/process_provider.zig");
const agent_steps = @import("../config/agent_steps.zig");
const agents = @import("../agents/agents.zig");
const context_contract = @import("../workspace/context_contract.zig");
const host = @import("../hosts/host.zig");
const model_provider = @import("../config/model_provider.zig");
const types = @import("../shared/types.zig");

const queue_limit = 8 * 1024 * 1024;
const max_config_bytes = 1024 * 1024;
const max_environment_entries = 256;

/// The same limits `fx acp` runs with (src/main.zig).
const ignored_list_entries = [_][]const u8{ ".git", ".zig-cache", "zig-out", "target", "node_modules" };

pub const EnvironmentEntry = struct {
    key: []const u8,
    value: []const u8,
};

/// The JSON the host passes to `fx_runtime_create`. Unknown fields are
/// refused, so a host built for another ABI fails at once.
pub const Config = struct {
    /// The folder fx treats as home: settings, sessions and credentials live
    /// under `<home>/.fx`.
    home: []const u8,
    workspace_root: []const u8,
    model: ?[]const u8 = null,
    /// A provider name, as `fx acp --provider` takes it: a built-in one or
    /// one configured in `<home>/.fx` settings.
    provider: ?[]const u8 = null,
    effort: ?[]const u8 = null,
    fast: ?bool = null,
    /// The mode every new session starts in, as `FX_PERMISSION_MODE` takes
    /// it (`ask`, `auto`, `yolo`). Null starts in the saved mode.
    permission: ?[]const u8 = null,
    /// Entries added to the environment fx reads and gives the programs it
    /// starts. The host's own environment is left unchanged.
    environment: []const EnvironmentEntry = &.{},
};

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    parsed: std.json.Parsed(Config),
    provider: ?model_provider.ProviderId,
    permission: ?types.PermissionMode,
    environment: std.process.Environ.Map,
    input: byte_queue.Queue,
    output: byte_queue.Queue,
    thread: ?std.Thread = null,
    exit_code: std.atomic.Value(u32) = .init(0),

    /// Returns an owned runtime. `destroy` joins its worker before freeing
    /// it. fx keeps one environment for the whole process, so only one
    /// runtime runs at a time. The allocator must be thread-safe.
    pub fn create(allocator: std.mem.Allocator, bytes: []const u8) !*Runtime {
        if (bytes.len == 0 or bytes.len > max_config_bytes) return error.InvalidConfigSize;
        const parsed = try std.json.parseFromSlice(Config, allocator, bytes, .{ .allocate = .alloc_always });
        errdefer parsed.deinit();
        const config = parsed.value;
        if (!validPath(config.home) or !validPath(config.workspace_root)) return error.InvalidPath;
        if (config.model) |value| if (!validText(value, 1024)) return error.InvalidModel;
        if (config.effort) |value| if (!validText(value, 64)) return error.InvalidEffort;
        const provider: ?model_provider.ProviderId = if (config.provider) |value|
            (if (validText(value, 256)) model_provider.parse(value) else null) orelse return error.InvalidProvider
        else
            null;
        const permission: ?types.PermissionMode = if (config.permission) |value|
            types.PermissionMode.parse(value) orelse return error.InvalidPermission
        else
            null;
        if (config.environment.len > max_environment_entries) return error.TooManyEnvironmentEntries;
        for (config.environment) |entry| {
            if (entry.key.len == 0 or entry.key.len > 256 or entry.value.len > 64 * 1024 or
                std.mem.findScalar(u8, entry.key, '=') != null or
                std.mem.findScalar(u8, entry.key, 0) != null or std.mem.findScalar(u8, entry.value, 0) != null)
                return error.InvalidEnvironmentEntry;
        }

        // Process-wide state changes only after the config proved valid.
        ensureIo();
        if (active.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return error.RuntimeAlreadyActive;
        errdefer active.store(false, .release);

        // libc's environment is copied once, so the host may change its own
        // later without moving memory fx still reads.
        var environment = try io_mod.cloneEnvironMap(allocator);
        errdefer environment.deinit();
        for (config.environment) |entry| try environment.put(entry.key, entry.value);
        try environment.put("HOME", config.home);

        const self = try allocator.create(Runtime);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .parsed = parsed,
            .provider = provider,
            .permission = permission,
            .environment = environment,
            .input = byte_queue.Queue.init(allocator, queue_limit),
            .output = byte_queue.Queue.init(allocator, queue_limit),
        };
        io_mod.setEnvironMap(&self.environment);
        errdefer io_mod.setLibcEnviron();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    /// Ends the host's input. The server finishes, saves and cancels what
    /// is in flight, then closes the output.
    pub fn close(self: *Runtime) void {
        self.input.close();
    }

    pub fn destroy(self: *Runtime) void {
        const allocator = self.allocator;
        self.input.abort();
        if (self.thread) |thread| thread.join();
        io_mod.setLibcEnviron();
        self.environment.deinit();
        self.input.deinit();
        self.output.deinit();
        self.parsed.deinit();
        allocator.destroy(self);
        active.store(false, .release);
    }

    fn run(self: *Runtime) void {
        defer self.output.close();
        const config = self.parsed.value;
        // Gateway chat requests share keep-alive connections, as in `fx acp`.
        // The server returns only once nothing uses the pool.
        // A pool still used by a connect that never returned is left, as
        // `fx acp` leaves it, rather than freed under that thread.
        const pool = self.allocator.create(http_pool.HttpPool) catch {
            self.exit_code.store(1, .release);
            return;
        };
        pool.* = http_pool.HttpPool.init(self.allocator);
        defer if (pool.deinit() == .destroyed) self.allocator.destroy(pool);
        var providers = builtin_providers.native;
        providers.useGatewayHttpPool(pool);
        acp.runWithTransport(self.allocator, .{
            .default_model = builtin_gateway.default_model,
            .default_agent_step_limit = agent_steps.default_max_agent_steps,
            .gateway_retry_count = builtin_gateway.retry_count,
            .gateway_chat_url = builtin_gateway.provider.chat_url.resolve(builtin_gateway.default_chat_url),
            .gateway_models_path = builtin_gateway.models_path,
            .gateway_provider = builtin_gateway.provider,
            .provider_set = providers,
            .process_provider = shell_process_provider.provider,
            // The host owns sign-in storage; fx keeps no keychain entry here.
            .secret_store = host.unavailable_secret_store,
            .prompt_policy = builtin_context.prompt_policy,
            .ignored_list_entries = &ignored_list_entries,
            .max_list_entries = 100,
            .max_read_file_bytes = 50 * 1024,
            .max_read_file_lines = 400,
            .max_read_file_line_len = 2000,
            .max_command_output_bytes = 64 * 1024,
            .max_tool_result_bytes = @import("../tooling/tool_result_limits.zig").default_max_tool_result_bytes,
            .max_history_turns = agents.max_history_turns,
            .context_registry = context_contract.Registry{ .default_provider = builtin_context.provider },
            .mode_registry = builtin_modes.registry,
            .model_override = config.model,
            .effort_override = config.effort,
            .fast_override = config.fast,
            .provider_override = self.provider,
            .permission_override = self.permission,
            .home_override = config.home,
            .workspace_root_override = config.workspace_root,
            .embedded_host_tools = true,
        }, jsonrpc.Reader.initCallback(self, readInput), jsonrpc.Writer.initCallback(self, writeOutput)) catch {
            self.exit_code.store(1, .release);
        };
    }

    fn readInput(raw: ?*anyopaque, buffer: []u8) usize {
        const self: *Runtime = @ptrCast(@alignCast(raw.?));
        return self.input.read(buffer) catch 0;
    }

    fn writeOutput(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        const self: *Runtime = @ptrCast(@alignCast(raw.?));
        self.output.write(bytes) catch |err| {
            self.exit_code.store(1, .release);
            self.input.abort();
            self.output.close();
            return err;
        };
    }
};

var active: std.atomic.Value(bool) = .init(false);

fn validPath(path: []const u8) bool {
    return path.len > 0 and path.len <= 16 * 1024 and std.Io.Dir.path.isAbsolute(path) and
        std.mem.findScalar(u8, path, 0) == null;
}

fn validText(value: []const u8, max: usize) bool {
    return value.len > 0 and value.len <= max and std.mem.findScalar(u8, value, 0) == null;
}

var threaded_io: ?std.Io.Threaded = null;
var io_state: std.atomic.Value(u8) = .init(0);

fn ensureIo() void {
    if (io_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        // This process-wide driver outlives every runtime.
        threaded_io = std.Io.Threaded.init(std.heap.c_allocator, .{ .async_limit = io_mod.process_async_limit });
        io_mod.setIo(threaded_io.?.io());
        // The host owns libc's environment and may change it at any time.
        io_mod.setLibcEnviron();
        io_state.store(2, .release);
        return;
    }
    while (io_state.load(.acquire) != 2) std.atomic.spinLoopHint();
}

test {
    _ = byte_queue;
}

test "embedded config refuses unknown fields and relative paths" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.UnknownField, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"api_key\":\"k\"}"));
    try std.testing.expectError(error.InvalidPath, Runtime.create(alloc, "{\"home\":\"h\",\"workspace_root\":\"/w\"}"));
    try std.testing.expectError(error.InvalidProvider, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"provider\":\"\"}"));
    try std.testing.expectError(error.InvalidEnvironmentEntry, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"environment\":[{\"key\":\"A=B\",\"value\":\"x\"}]}"));
    try std.testing.expectError(error.InvalidConfigSize, Runtime.create(alloc, ""));
    try std.testing.expect(!active.load(.acquire));
}
