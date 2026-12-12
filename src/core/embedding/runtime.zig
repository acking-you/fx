//! fork(byok): fx's full ACP kernel inside a native host process
//! (libfx_core, `include/fx.h`). The host speaks ACP over two byte queues
//! instead of stdin and stdout. Unlike the libfx Node addon, this runs the
//! full kernel: fx's native tools, its own HTTP stack and the host's tools
//! declared at initialize (`clientCapabilities.libfx.tools`).
const std = @import("std");
const acp = @import("../../acp/server.zig");
const jsonrpc = @import("../../acp/jsonrpc.zig");
const io_mod = @import("../shared/io.zig");
const environment_scope = @import("../shared/environment_scope.zig");
const provider_control = @import("../../acp/provider_control.zig");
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
    /// A provider's wire name (`provider_control.launchProviderFromWire`):
    /// `gateway` is the host's own endpoint (`byok`), `vercel` AI Gateway,
    /// else `codex`, `grok`, `google` or a connection in `<home>/.fx`
    /// settings.
    provider: ?[]const u8 = null,
    /// The host's key for `gateway`: this runtime's `OPENAI_API_KEY`.
    api_key: ?[]const u8 = null,
    /// The host's Responses base URL for `gateway`, such as
    /// `https://api.openai.com/v1`: this runtime's `FX_RESPONSES_BASE_URL`.
    responses_base_url: ?[]const u8 = null,
    /// Keeps the host's `FX_*`, `OPENAI_*`, `GROK_*` and `CODEX_*` variables,
    /// which are left out by default so one runtime's settings stay its own.
    inherit_provider_environment: bool = false,
    /// Accepted for SDK compatibility and ignored here: the host declares
    /// its instructions and tools at `initialize`.
    instructions: ?[]const u8 = null,
    native_tools: ?bool = null,
    tools: ?std.json.Value = null,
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
    /// This runtime's environment. Its threads read it in place of the
    /// process's (`environment_scope`), so runtimes in one process keep
    /// their own keys and endpoints.
    environment: *environment_scope.Environment,
    input: byte_queue.Queue,
    output: byte_queue.Queue,
    thread: ?std.Thread = null,
    exit_code: std.atomic.Value(u32) = .init(0),

    /// Returns an owned runtime. `destroy` joins its worker before freeing
    /// it. Runtimes in one process each read their own environment. The
    /// allocator must be thread-safe.
    pub fn create(allocator: std.mem.Allocator, bytes: []const u8) !*Runtime {
        if (bytes.len == 0 or bytes.len > max_config_bytes) return error.InvalidConfigSize;
        const parsed = try std.json.parseFromSlice(Config, allocator, bytes, .{ .allocate = .alloc_always });
        errdefer parsed.deinit();
        const config = parsed.value;
        if (!validPath(config.home) or !validPath(config.workspace_root)) return error.InvalidPath;
        if (config.model) |value| if (!validText(value, 1024)) return error.InvalidModel;
        if (config.effort) |value| if (!validText(value, 64)) return error.InvalidEffort;
        const provider: ?model_provider.ProviderId = if (config.provider) |value|
            (if (validText(value, 256)) provider_control.launchProviderFromWire(value) else null) orelse return error.InvalidProvider
        else
            null;
        if (config.api_key) |key| if (!validText(key, 64 * 1024)) return error.InvalidApiKey;
        if (config.responses_base_url) |url| if (!validText(url, 16 * 1024)) return error.InvalidBaseUrl;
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

        // libc's environment is copied once, so the host may change its own
        // later without moving memory fx still reads.
        var values = try runtimeEnvironment(allocator, config);
        const environment = environment_scope.Environment.create(allocator, values) catch |err| {
            values.deinit();
            return err;
        };
        errdefer environment.release();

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
        // The worker and every thread it starts read `environment`.
        const guard = environment_scope.enter(environment);
        defer guard.leave();
        self.thread = try io_mod.spawn(.{}, run, .{self});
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
        // A thread fx left running, such as a connect that never returned,
        // keeps its own reference.
        self.environment.release();
        self.input.deinit();
        self.output.deinit();
        self.parsed.deinit();
        allocator.destroy(self);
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
            // A host signs in through `fx/provider/*` after it starts, so a
            // missing credential is no reason to refuse `initialize`, and a
            // host has no browser of its own to open.
            .allow_missing_credential = true,
            .default_login_method = .device_code,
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

/// The host's variables that pick or reach a provider. A runtime leaves them
/// out unless its config asks for them, so it reads only its own.
const provider_prefixes = [_][]const u8{ "FX_", "OPENAI_", "GROK_", "CODEX_" };

/// Fixture variables older SDK tests set, under the names fx reads.
const environment_aliases = [_]struct { []const u8, []const u8 }{
    .{ "FX_CODEX_ACCOUNT_BASE_URL", "FX_TEST_CHATGPT_ORIGIN" },
};

/// The environment a runtime's threads read: the host's, less its provider
/// variables unless `inherit_provider_environment`, then the config's own
/// entries, then the values fx derives from the config.
fn runtimeEnvironment(allocator: std.mem.Allocator, config: Config) !std.process.Environ.Map {
    var environment = try io_mod.cloneEnvironMap(allocator);
    errdefer environment.deinit();
    if (!config.inherit_provider_environment) {
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(allocator);
        var iterator = environment.iterator();
        while (iterator.next()) |entry| {
            for (provider_prefixes) |prefix| if (std.mem.startsWith(u8, entry.key_ptr.*, prefix)) {
                try names.append(allocator, entry.key_ptr.*);
                break;
            };
        }
        // `swapRemove` frees the key, so the names are copied first.
        var copied: usize = 0;
        defer for (names.items[0..copied]) |name| allocator.free(name);
        while (copied < names.items.len) : (copied += 1) names.items[copied] = try allocator.dupe(u8, names.items[copied]);
        for (names.items) |name| _ = environment.swapRemove(name);
    }
    for (config.environment) |entry| try environment.put(entry.key, entry.value);
    for (config.environment) |entry| try putAlias(allocator, &environment, entry.key, entry.value);
    try environment.put("HOME", config.home);
    try environment.put("FX_EMBEDDED_RUNTIME", "1");
    if (config.api_key) |key| try environment.put("OPENAI_API_KEY", key);
    if (config.responses_base_url) |url| try environment.put("FX_RESPONSES_BASE_URL", url);
    return environment;
}

/// Adds the name fx reads for an older fixture name (`FX_E2E_*` reads as
/// `FX_TEST_*`), unless the config sets that name itself.
fn putAlias(allocator: std.mem.Allocator, environment: *std.process.Environ.Map, key: []const u8, value: []const u8) !void {
    const e2e = "FX_E2E_";
    if (std.mem.startsWith(u8, key, e2e)) {
        const name = try allocator.print("FX_TEST_{s}", .{key[e2e.len..]});
        defer allocator.free(name);
        if (environment.get(name) == null) try environment.put(name, value);
        return;
    }
    for (environment_aliases) |alias| if (std.mem.eql(u8, key, alias[0])) {
        if (environment.get(alias[1]) == null) try environment.put(alias[1], value);
    };
}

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
        // A program fx starts gets the starting runtime's environment.
        io_mod.setIo(environment_scope.wrapIo(threaded_io.?.io()));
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
    try std.testing.expectError(error.UnknownField, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"apiKey\":\"k\"}"));
    try std.testing.expectError(error.InvalidApiKey, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"api_key\":\"\"}"));
    try std.testing.expectError(error.InvalidProvider, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"provider\":\"Not A Provider\"}"));
    try std.testing.expectError(error.InvalidPath, Runtime.create(alloc, "{\"home\":\"h\",\"workspace_root\":\"/w\"}"));
    try std.testing.expectError(error.InvalidProvider, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"provider\":\"\"}"));
    try std.testing.expectError(error.InvalidEnvironmentEntry, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"environment\":[{\"key\":\"A=B\",\"value\":\"x\"}]}"));
    try std.testing.expectError(error.InvalidConfigSize, Runtime.create(alloc, ""));
}

test "embedded environment keeps its own provider settings and maps fixture names" {
    const alloc = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Config, alloc,
        \\{"home":"/state/a","workspace_root":"/w","provider":"gateway","api_key":"key-a",
        \\ "responses_base_url":"http://127.0.0.1:9/v1","instructions":null,"native_tools":false,"tools":[],
        \\ "environment":[{"key":"FX_E2E_CHATGPT_ISSUER_URL","value":"http://127.0.0.1:7"},
        \\                {"key":"FX_CODEX_ACCOUNT_BASE_URL","value":"http://127.0.0.1:8"}]}
    , .{ .allocate = .alloc_always });
    defer parsed.deinit();
    var environment = try runtimeEnvironment(alloc, parsed.value);
    defer environment.deinit();
    try std.testing.expectEqualStrings("/state/a", environment.get("HOME").?);
    try std.testing.expectEqualStrings("key-a", environment.get("OPENAI_API_KEY").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:9/v1", environment.get("FX_RESPONSES_BASE_URL").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:7", environment.get("FX_TEST_CHATGPT_ISSUER_URL").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:8", environment.get("FX_TEST_CHATGPT_ORIGIN").?);
    try std.testing.expectEqualStrings("1", environment.get("FX_EMBEDDED_RUNTIME").?);
    var iterator = environment.iterator();
    while (iterator.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.startsWith(u8, key, "OPENAI_")) try std.testing.expectEqualStrings("OPENAI_API_KEY", key);
    }
}
