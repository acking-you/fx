//! fork(byok): fx's full ACP kernel inside a native host process
//! (libfx_core, `include/fx.h`). The host speaks ACP over two byte queues
//! instead of stdin and stdout. Unlike the libfx Node addon, this runs the
//! full kernel: fx's native tools, its own HTTP stack and the host's tools,
//! declared in the runtime config (`tools`, called as `_infx/tool/call`) or
//! at initialize (`clientCapabilities.libfx.tools`).
const std = @import("std");
const acp = @import("../../acp/server.zig");
const jsonrpc = @import("../../acp/jsonrpc.zig");
const io_mod = @import("../shared/io.zig");
const environment_scope = @import("../shared/environment_scope.zig");
const provider_control = @import("../../acp/provider_control.zig");
const byok_binding = @import("../auth/byok_binding.zig");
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
const builtin_tools = @import("../../builtins/tools.zig");
const prompt_policy_contract = @import("../config/prompt_policy.zig");
const recovery = @import("../recovery/recovery.zig");

const queue_limit = 8 * 1024 * 1024;
/// fork(byok): input takes one whole frame the ACP reader accepts
/// (`jsonrpc.Reader.frame_resource_byte_limit`) with its newline; a host that
/// gets code 4 (Backpressure) writes the frame again once fx has read.
const input_queue_limit = jsonrpc.Reader.frame_resource_byte_limit + 1;
const max_config_bytes = 1024 * 1024;
const max_environment_entries = 256;
const max_host_tools = 128;
const max_host_tool_name_bytes = 128;
const max_host_tool_description_bytes = 4096;
const max_host_tool_schema_bytes = 64 * 1024;
const max_instructions_bytes = 256 * 1024;

/// fork(byok): a tool the embedding host implements (infx `ToolSpec`).
pub const HostToolSpec = struct {
    name: []const u8,
    description: []const u8,
    /// The tool's JSON Schema; its `type` must be `object`.
    parameters: std.json.Value,
    /// Only a tool without side effects says so. Any other runs after
    /// approval.
    read_only: bool = false,
};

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
    /// under `<home>/.fx`. fork(byok): the programs fx starts keep the host's
    /// `HOME`, and so do `~` paths and the home the model is told.
    home: []const u8,
    workspace_root: []const u8,
    model: ?[]const u8 = null,
    /// A provider's wire name (`provider_control.launchProviderFromWire`):
    /// `gateway` is the host's own endpoint (`byok`), `vercel` AI Gateway,
    /// else `codex`, `grok`, `google` or a connection in `<home>/.fx`
    /// settings.
    provider: ?[]const u8 = null,
    /// The host's key for `gateway`: this runtime's `OPENAI_API_KEY`.
    /// fork(byok): only fx reads it; no program fx starts gets it.
    api_key: ?[]const u8 = null,
    /// The host's Responses base URL for `gateway`, such as
    /// `https://api.openai.com/v1`: this runtime's `FX_RESPONSES_BASE_URL`.
    /// fork(byok): only fx reads it; no program fx starts gets it. It uses
    /// https, or http to 127.0.0.1, [::1] or localhost, with no user, query
    /// or fragment, in at most 2048 bytes after trimming; create refuses any
    /// other, whatever provider is selected. `environment` entries are not
    /// checked at create, since an `OPENAI_BASE_URL` there may be meant for
    /// a program fx starts; a URL there that fx will not use leaves
    /// `gateway` without a key.
    responses_base_url: ?[]const u8 = null,
    /// Lets fx read the host's provider variables (`provider_prefixes`),
    /// which are left out by default so one runtime's settings stay its own.
    /// fork(byok): no program fx starts gets them either way.
    inherit_provider_environment: bool = false,
    /// Replaces fx's own system prompt.
    instructions: ?[]const u8 = null,
    /// False advertises only `tools`, none of fx's native tools.
    native_tools: bool = true,
    /// The host's tools, called as `_infx/tool/call`. None may take a
    /// native tool's name, even with `native_tools` off.
    tools: []const HostToolSpec = &.{},
    /// fork(byok): CodeMode, where commands call fx's and the host's tools
    /// with `fxtool`. Null follows the `code_mode` setting, which is on
    /// unless set off.
    code_mode: ?bool = null,
    effort: ?[]const u8 = null,
    fast: ?bool = null,
    /// The mode every new session starts in, as `FX_PERMISSION_MODE` takes
    /// it (`ask`, `auto`, `yolo`). Null starts in the saved mode.
    permission: ?[]const u8 = null,
    /// fork(byok): how long, in milliseconds from a model request's first
    /// failure that is not the request's fault, fx may still resend it
    /// (`recovery.hostRetryBudget`). It covers every request of a turn and
    /// of its subagents. Null keeps `recovery.default_retry_budget_ms`, 0
    /// resends none, and more than `recovery.max_host_retry_budget_ms` is
    /// refused.
    retry_budget_ms: ?u64 = null,
    /// Entries added to the environment fx reads. fork(byok): the programs
    /// fx starts get the entries whose name has no provider prefix
    /// (`provider_prefixes`). An entry replaces the host's value, so an
    /// empty value blanks a host variable for fx and its programs; give a
    /// connection's key variable an `FX_` name to keep it from programs.
    /// The host's own environment is left unchanged.
    environment: []const EnvironmentEntry = &.{},
};

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    parsed: std.json.Parsed(Config),
    provider: ?model_provider.ProviderId,
    permission: ?types.PermissionMode,
    /// This runtime's environment. Its threads read it in place of the
    /// process's (`environment_scope`), so runtimes in one process keep
    /// their own keys and endpoints. fork(byok): it holds two maps
    /// (`Environments`): what a program this runtime starts inherits, and
    /// what only fx reads.
    environment: *environment_scope.Environment,
    /// `tools` in `host_tool_runtime`'s JSON shape, or null when none.
    tools_json: ?[]u8,
    /// fork(byok): `Config.retry_budget_ms` as every model request gets it.
    retry_budget_ms: u64,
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
        if (config.responses_base_url) |url| {
            if (!validText(url, 16 * 1024)) return error.InvalidBaseUrl;
            // fork(byok): never a silent fall back to another URL (R4.8).
            try byok_binding.checkNamedBaseUrl(url);
        }
        const permission: ?types.PermissionMode = if (config.permission) |value|
            types.PermissionMode.parse(value) orelse return error.InvalidPermission
        else
            null;
        if (config.instructions) |value| if (value.len > max_instructions_bytes or
            std.mem.findScalar(u8, value, 0) != null) return error.InvalidInstructions;
        const retry_budget_ms = try recovery.hostRetryBudget(config.retry_budget_ms);
        try validateHostTools(config.tools);
        if (config.environment.len > max_environment_entries) return error.TooManyEnvironmentEntries;
        for (config.environment) |entry| {
            if (entry.key.len == 0 or entry.key.len > 256 or entry.value.len > 64 * 1024 or
                std.mem.findScalar(u8, entry.key, '=') != null or
                std.mem.findScalar(u8, entry.key, 0) != null or std.mem.findScalar(u8, entry.value, 0) != null)
                return error.InvalidEnvironmentEntry;
        }

        const tools_json = try hostToolsJson(allocator, config.tools);
        errdefer if (tools_json) |json| allocator.free(json);

        // Process-wide state changes only after the config proved valid.
        ensureIo();

        // libc's environment is copied once, so the host may change its own
        // later without moving memory fx still reads.
        var environments = try runtimeEnvironments(allocator, try io_mod.cloneEnvironMap(allocator), config);
        const environment = environment_scope.Environment.createSplit(allocator, environments.inherited, environments.own) catch |err| {
            environments.deinit();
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
            .tools_json = tools_json,
            .retry_budget_ms = retry_budget_ms,
            .input = byte_queue.Queue.init(allocator, input_queue_limit),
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
        // fork(byok): a worker waiting for output room (`writeWait`) ends too.
        self.output.abort();
        if (self.thread) |thread| thread.join();
        // A thread fx left running, such as a connect that never returned,
        // keeps its own reference.
        self.environment.release();
        self.input.deinit();
        self.output.deinit();
        if (self.tools_json) |json| allocator.free(json);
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
            // The host's instructions replace fx's system prompt.
            .prompt_policy = if (config.instructions) |instructions| prompt_policy_contract.Policy{
                .system_prompt = instructions,
                .model_prompt_overlay_fn = builtin_context.prompt_policy.model_prompt_overlay_fn,
            } else builtin_context.prompt_policy,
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
            .embedded_tools_json = self.tools_json,
            .embedded_native_tools = config.native_tools,
            .code_mode_override = config.code_mode,
            .recovery_retry_budget_ms = self.retry_budget_ms,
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

    /// fork(byok): output waits for the host to read (backpressure), and a
    /// frame larger than the queue limit goes through in pieces. Only a
    /// closed queue or a failed allocation ends the runtime.
    fn writeOutput(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        const self: *Runtime = @ptrCast(@alignCast(raw.?));
        self.output.writeWait(bytes) catch |err| {
            self.exit_code.store(1, .release);
            self.input.abort();
            self.output.close();
            return err;
        };
    }
};

/// The host's variables that pick or reach a provider. A runtime leaves them
/// out unless its config asks for them, so it reads only its own.
/// fork(byok): the gateway, Vercel, Gemini/Google, xAI and OpenRouter names
/// too, so a host's own keys never sign a runtime in. Proxy variables stay.
const provider_prefixes = [_][]const u8{
    "FX_",     "OPENAI_", "GROK_",   "CODEX_", "AI_GATEWAY_",
    "VERCEL_", "GEMINI_", "GOOGLE_", "XAI_",   "OPENROUTER_",
};

fn isProviderVariable(name: []const u8) bool {
    for (provider_prefixes) |prefix| if (std.mem.startsWith(u8, name, prefix)) return true;
    return false;
}

/// Fixture variables older SDK tests set, under the names fx reads.
const environment_aliases = [_]struct { []const u8, []const u8 }{
    .{ "FX_CODEX_ACCOUNT_BASE_URL", "FX_TEST_CHATGPT_ORIGIN" },
};

/// fork(byok): a runtime's two environments. A program the runtime starts
/// gets `inherited`, and fx reads it for every name `own` lacks. Only fx
/// reads `own`, so the runtime's home, key and endpoint reach no program.
const Environments = struct {
    inherited: std.process.Environ.Map,
    own: std.process.Environ.Map,

    fn deinit(self: *Environments) void {
        self.inherited.deinit();
        self.own.deinit();
    }
};

/// fork(byok): `host` split in two. `inherited` is the host's environment
/// less its provider variables, then the config's entries without a provider
/// prefix. `own` is the host's provider variables when
/// `inherit_provider_environment`, then the config's entries with a provider
/// prefix, then the values fx derives from the config. Takes `host`; the
/// caller owns the result. No I/O, so it tests without the process's
/// environment.
fn runtimeEnvironments(allocator: std.mem.Allocator, host_map: std.process.Environ.Map, config: Config) !Environments {
    var environments: Environments = .{ .inherited = host_map, .own = .init(allocator) };
    errdefer environments.deinit();
    try moveProviderVariables(allocator, &environments, config.inherit_provider_environment);
    for (config.environment) |entry| {
        const target = if (isProviderVariable(entry.key)) &environments.own else &environments.inherited;
        try target.put(entry.key, entry.value);
    }
    for (config.environment) |entry| try putAlias(allocator, &environments.own, entry.key, entry.value);
    try environments.own.put("HOME", config.home);
    try environments.own.put("FX_EMBEDDED_RUNTIME", "1");
    if (config.api_key) |key| try environments.own.put("OPENAI_API_KEY", key);
    if (config.responses_base_url) |url| try environments.own.put("FX_RESPONSES_BASE_URL", url);
    return environments;
}

/// fork(byok): takes the host's provider variables out of `inherited`, so no
/// program gets them. With `keep` they become fx's own.
fn moveProviderVariables(allocator: std.mem.Allocator, environments: *Environments, keep: bool) !void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(allocator);
    var iterator = environments.inherited.iterator();
    while (iterator.next()) |entry| {
        if (isProviderVariable(entry.key_ptr.*)) try names.append(allocator, entry.key_ptr.*);
    }
    // `swapRemove` frees the key, so the names are copied first.
    var copied: usize = 0;
    defer for (names.items[0..copied]) |name| allocator.free(name);
    while (copied < names.items.len) : (copied += 1) names.items[copied] = try allocator.dupe(u8, names.items[copied]);
    for (names.items) |name| {
        if (keep) try environments.own.put(name, environments.inherited.get(name).?);
        _ = environments.inherited.swapRemove(name);
    }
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

/// byok's limits: at most 128 tools, names of 1 to 128 bytes from
/// `[A-Za-z0-9_-]`, none a native tool's name or `run_command`, unique,
/// descriptions up to 4 KiB, and an object schema of at most 64 KiB.
fn validateHostTools(tools: []const HostToolSpec) !void {
    if (tools.len > max_host_tools) return error.TooManyHostTools;
    var schema_bytes: std.Io.Writer.Discarding = .init(&.{});
    for (tools, 0..) |tool, index| {
        if (tool.name.len == 0 or tool.name.len > max_host_tool_name_bytes) return error.InvalidHostTool;
        for (tool.name) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-')
            return error.InvalidHostTool;
        if (tool.description.len > max_host_tool_description_bytes or
            std.mem.findScalar(u8, tool.description, 0) != null) return error.InvalidHostTool;
        if (std.mem.eql(u8, tool.name, "run_command")) return error.ReservedToolName;
        for (builtin_tools.registry.tools) |native| if (std.mem.eql(u8, native.name, tool.name))
            return error.ReservedToolName;
        for (tools[0..index]) |earlier| if (std.mem.eql(u8, earlier.name, tool.name))
            return error.DuplicateToolName;
        if (tool.parameters != .object) return error.InvalidToolSchema;
        const kind = tool.parameters.object.get("type") orelse return error.InvalidToolSchema;
        if (kind != .string or !std.mem.eql(u8, kind.string, "object")) return error.InvalidToolSchema;
        schema_bytes.count = 0;
        std.json.Stringify.value(tool.parameters, .{}, &schema_bytes.writer) catch return error.InvalidToolSchema;
        if (schema_bytes.count > max_host_tool_schema_bytes) return error.ToolSchemaTooLarge;
    }
}

/// The tools as `host_tool_runtime` reads them. A tool that only reads is
/// idempotent and runs beside others; any other writes and needs approval.
fn hostToolsJson(allocator: std.mem.Allocator, tools: []const HostToolSpec) !?[]u8 {
    if (tools.len == 0) return null;
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    var json: std.json.Stringify = .{ .writer = &out.writer };
    try json.beginArray();
    for (tools) |tool| {
        try json.beginObject();
        try json.objectField("name");
        try json.write(tool.name);
        try json.objectField("description");
        try json.write(tool.description);
        try json.objectField("inputSchema");
        try json.write(tool.parameters);
        try json.objectField("writes");
        try json.write(!tool.read_only);
        try json.objectField("idempotent");
        try json.write(tool.read_only);
        try json.objectField("readOnly");
        try json.write(tool.read_only);
        try json.endObject();
    }
    try json.endArray();
    return try out.toOwnedSlice();
}

fn validPath(path: []const u8) bool {
    return path.len > 0 and path.len <= 16 * 1024 and std.Io.Dir.path.isAbsolute(path) and
        std.mem.findScalar(u8, path, 0) == null;
}

/// fork(byok): what a config field refused with `err` must hold, for
/// `fx_last_error`, or null when `err` has no stated rule.
pub fn createAdvice(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.InvalidBaseUrl, error.InsecureBaseUrl => |known| byok_binding.baseUrlAdvice(known),
        error.InvalidRetryBudget => std.fmt.comptimePrint("retry_budget_ms is at most {d}, one day in milliseconds", .{recovery.max_host_retry_budget_ms}),
        else => null,
    };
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
        // A program fx starts gets what the starting runtime's programs
        // inherit (`Environments.inherited`), never the runtime's own values.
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
    try std.testing.expectError(error.ReservedToolName, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"native_tools\":false,\"tools\":[{\"name\":\"exec_command\",\"description\":\"x\",\"parameters\":{\"type\":\"object\"}}]}"));
    try std.testing.expectError(error.ReservedToolName, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"tools\":[{\"name\":\"run_command\",\"description\":\"x\",\"parameters\":{\"type\":\"object\"}}]}"));
    try std.testing.expectError(error.InvalidToolSchema, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"tools\":[{\"name\":\"a\",\"description\":\"x\",\"parameters\":{\"type\":\"string\"}}]}"));
    try std.testing.expectError(error.DuplicateToolName, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"tools\":[{\"name\":\"a\",\"description\":\"x\",\"parameters\":{\"type\":\"object\"}},{\"name\":\"a\",\"description\":\"y\",\"parameters\":{\"type\":\"object\"}}]}"));
    try std.testing.expectError(error.InvalidHostTool, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"tools\":[{\"name\":\"bad name\",\"description\":\"x\",\"parameters\":{\"type\":\"object\"}}]}"));
}

/// Expects `Runtime.create` to refuse a config whose `responses_base_url` is
/// `url`, with `expected`. `url` holds no character JSON escapes.
fn expectBaseUrlRefused(url: []const u8, expected: anyerror) !void {
    var buffer: [256]u8 = undefined;
    const config = try std.mem.print(&buffer, "{{\"home\":\"/h\",\"workspace_root\":\"/w\",\"responses_base_url\":\"{s}\"}}", .{url});
    try std.testing.expectError(expected, Runtime.create(std.testing.allocator, config));
}

test "fork(byok): an embedded runtime refuses a base URL fx will not send to" {
    for ([_][]const u8{ "http://192.168.77.77:9/v1", "http://0.0.0.0:9/v1" }) |url| try expectBaseUrlRefused(url, error.InsecureBaseUrl);
    for ([_][]const u8{ "not a url", "", "   " }) |url| try expectBaseUrlRefused(url, error.InvalidBaseUrl);
    const advice = createAdvice(error.InsecureBaseUrl) orelse return error.TestExpectedAdvice;
    try std.testing.expect(std.mem.find(u8, advice, "http only for localhost, 127.0.0.1, or [::1]") != null);
    try std.testing.expect(createAdvice(error.InvalidPath) == null);
}

test "fork(byok): an embedded runtime takes a retry budget up to a day and says why it refuses a longer one" {
    const alloc = std.testing.allocator;
    const zero = try std.json.parseFromSlice(Config, alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"retry_budget_ms\":0}", .{ .allocate = .alloc_always });
    defer zero.deinit();
    try std.testing.expectEqual(@as(?u64, 0), zero.value.retry_budget_ms);
    const unset = try std.json.parseFromSlice(Config, alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\"}", .{ .allocate = .alloc_always });
    defer unset.deinit();
    try std.testing.expectEqual(@as(?u64, null), unset.value.retry_budget_ms);
    try std.testing.expectError(error.InvalidRetryBudget, Runtime.create(alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"retry_budget_ms\":86400001}"));
    const advice = createAdvice(error.InvalidRetryBudget) orelse return error.TestExpectedAdvice;
    try std.testing.expectEqualStrings("retry_budget_ms is at most 86400000, one day in milliseconds", advice);
}

test "fork(byok): a runtime config may set code_mode, and leaving it out follows the setting" {
    const alloc = std.testing.allocator;
    const off = try std.json.parseFromSlice(Config, alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\",\"code_mode\":false}", .{ .allocate = .alloc_always });
    defer off.deinit();
    try std.testing.expectEqual(@as(?bool, false), off.value.code_mode);
    const unset = try std.json.parseFromSlice(Config, alloc, "{\"home\":\"/h\",\"workspace_root\":\"/w\"}", .{ .allocate = .alloc_always });
    defer unset.deinit();
    try std.testing.expectEqual(@as(?bool, null), unset.value.code_mode);
}

test "fork(byok): embedded host tools become host_tool_runtime entries that need approval unless read-only" {
    const alloc = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Config, alloc,
        \\{"home":"/h","workspace_root":"/w","native_tools":false,"instructions":"Be brief.","tools":[
        \\ {"name":"lookup_inventory","description":"Read inventory","parameters":{"type":"object","properties":{"sku":{"type":"string"}}},"read_only":true},
        \\ {"name":"approved_action","description":"Act","parameters":{"type":"object"}}]}
    , .{ .allocate = .alloc_always });
    defer parsed.deinit();
    try validateHostTools(parsed.value.tools);
    const json = (try hostToolsJson(alloc, parsed.value.tools)).?;
    defer alloc.free(json);
    const value = try std.json.parseFromSlice(std.json.Value, alloc, json, .{});
    defer value.deinit();
    var host_runtime = try @import("../tooling/host_tool_runtime.zig").Runtime.init(alloc, value.value);
    defer host_runtime.deinit();
    const set = host_runtime.toolSet();
    try std.testing.expectEqual(@as(usize, 2), set.registry.tools.len);
    try std.testing.expect(!set.registry.lookup("lookup_inventory").?.requires_approval);
    try std.testing.expect(set.registry.lookup("approved_action").?.requires_approval);
    try std.testing.expectEqual(@as(usize, 1), set.read_only_tool_names.len);
    try std.testing.expectEqualStrings("sku", host_runtime.dynamic_tools[0].input_schema.object.get("properties").?.object.keys()[0]);
    try std.testing.expect(try hostToolsJson(alloc, &.{}) == null);
}

test "fork(byok): an embedded runtime drops the host's provider variables and keeps its proxy" {
    for ([_][]const u8{
        "FX_PROVIDER",        "OPENAI_API_KEY", "AI_GATEWAY_API_KEY", "VERCEL_OIDC_TOKEN",
        "VERCEL_TOKEN",       "GEMINI_API_KEY", "GOOGLE_API_KEY",     "XAI_API_KEY",
        "OPENROUTER_API_KEY", "CODEX_HOME",     "GROK_API_KEY",
    }) |name| try std.testing.expect(isProviderVariable(name));
    for ([_][]const u8{ "HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "PATH", "HOME" }) |name|
        try std.testing.expect(!isProviderVariable(name));
}

/// A host's environment for the tests below. `runtimeEnvironments` takes it.
fn testHostEnvironment(allocator: std.mem.Allocator) !std.process.Environ.Map {
    var host_map = std.process.Environ.Map.init(allocator);
    errdefer host_map.deinit();
    for ([_][2][]const u8{
        .{ "HOME", "/Users/example" },                .{ "PATH", "/usr/bin" },
        .{ "HTTPS_PROXY", "http://127.0.0.1:3128" },  .{ "OPENAI_API_KEY", "host-key" },
        .{ "OPENAI_BASE_URL", "http://127.0.0.1:5" }, .{ "GROK_API_KEY", "host-grok" },
        .{ "MY_KEY", "host-secret" },
    }) |pair| try host_map.put(pair[0], pair[1]);
    return host_map;
}

fn expectNoProviderVariable(environment: *const std.process.Environ.Map) !void {
    var iterator = environment.iterator();
    while (iterator.next()) |entry| try std.testing.expect(!isProviderVariable(entry.key_ptr.*));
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
    var environments = try runtimeEnvironments(alloc, try testHostEnvironment(alloc), parsed.value);
    defer environments.deinit();
    const own = &environments.own;
    try std.testing.expectEqualStrings("/state/a", own.get("HOME").?);
    try std.testing.expectEqualStrings("key-a", own.get("OPENAI_API_KEY").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:9/v1", own.get("FX_RESPONSES_BASE_URL").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:7", own.get("FX_TEST_CHATGPT_ISSUER_URL").?);
    try std.testing.expectEqualStrings("http://127.0.0.1:8", own.get("FX_TEST_CHATGPT_ORIGIN").?);
    try std.testing.expectEqualStrings("1", own.get("FX_EMBEDDED_RUNTIME").?);
    var iterator = own.iterator();
    while (iterator.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.startsWith(u8, key, "OPENAI_")) try std.testing.expectEqualStrings("OPENAI_API_KEY", key);
    }
}

test "fork(byok): a program an embedded runtime starts keeps the host's home and gets no provider variable" {
    const alloc = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Config, alloc,
        \\{"home":"/state/a","workspace_root":"/w","provider":"gateway","api_key":"key-a",
        \\ "responses_base_url":"http://127.0.0.1:9/v1",
        \\ "environment":[{"key":"RUSTUP_TOOLCHAIN","value":"stable"},{"key":"XAI_API_KEY","value":"entry-key"},
        \\                {"key":"MY_KEY","value":""},{"key":"FX_E2E_CHATGPT_ISSUER_URL","value":"http://127.0.0.1:7"}]}
    , .{ .allocate = .alloc_always });
    defer parsed.deinit();
    var config = parsed.value;
    {
        var environments = try runtimeEnvironments(alloc, try testHostEnvironment(alloc), config);
        defer environments.deinit();
        const inherited = &environments.inherited;
        try std.testing.expectEqualStrings("/Users/example", inherited.get("HOME").?);
        try std.testing.expectEqualStrings("/usr/bin", inherited.get("PATH").?);
        try std.testing.expectEqualStrings("http://127.0.0.1:3128", inherited.get("HTTPS_PROXY").?);
        try std.testing.expectEqualStrings("stable", inherited.get("RUSTUP_TOOLCHAIN").?);
        // An entry replaces the host's value, so an empty one hides it.
        try std.testing.expectEqualStrings("", inherited.get("MY_KEY").?);
        try expectNoProviderVariable(inherited);
        try std.testing.expectEqual(@as(usize, 5), inherited.count());
        const own = &environments.own;
        try std.testing.expectEqualStrings("/state/a", own.get("HOME").?);
        try std.testing.expectEqualStrings("key-a", own.get("OPENAI_API_KEY").?);
        try std.testing.expectEqualStrings("http://127.0.0.1:9/v1", own.get("FX_RESPONSES_BASE_URL").?);
        try std.testing.expectEqualStrings("entry-key", own.get("XAI_API_KEY").?);
        try std.testing.expectEqualStrings("http://127.0.0.1:7", own.get("FX_TEST_CHATGPT_ISSUER_URL").?);
        try std.testing.expectEqualStrings("1", own.get("FX_EMBEDDED_RUNTIME").?);
        try std.testing.expect(own.get("GROK_API_KEY") == null);
        try std.testing.expect(own.get("OPENAI_BASE_URL") == null);
        try std.testing.expect(own.get("PATH") == null);
    }
    {
        // The host's provider variables are for fx alone, even when asked for.
        config.inherit_provider_environment = true;
        var environments = try runtimeEnvironments(alloc, try testHostEnvironment(alloc), config);
        defer environments.deinit();
        try std.testing.expectEqualStrings("host-grok", environments.own.get("GROK_API_KEY").?);
        try std.testing.expectEqualStrings("http://127.0.0.1:5", environments.own.get("OPENAI_BASE_URL").?);
        try std.testing.expectEqualStrings("key-a", environments.own.get("OPENAI_API_KEY").?);
        try expectNoProviderVariable(&environments.inherited);
        try std.testing.expectEqualStrings("/Users/example", environments.inherited.get("HOME").?);
    }
    {
        // An entry named HOME is the programs' home; fx keeps its own.
        const entries = [_]EnvironmentEntry{.{ .key = "HOME", .value = "/work/home" }};
        var environments = try runtimeEnvironments(alloc, try testHostEnvironment(alloc), .{
            .home = "/state/a",
            .workspace_root = "/w",
            .environment = &entries,
        });
        defer environments.deinit();
        try std.testing.expectEqualStrings("/work/home", environments.inherited.get("HOME").?);
        try std.testing.expectEqualStrings("/state/a", environments.own.get("HOME").?);
    }
}
