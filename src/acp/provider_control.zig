//! fork(byok): the `fx/provider/*` ACP methods. An embedding host (libfx_core,
//! the infx SDK) or an ACP client picks, signs in to, refreshes and signs out
//! of a model provider, and binds its own OpenAI-compatible endpoint.
//!
//! Wire names differ from fx's own provider ids: `gateway` is the host's own
//! endpoint (the configured connection `byok`, `byok_binding`), and `vercel`
//! is fx's Vercel AI Gateway (`.gateway`). `codex`, `grok` and `google` keep
//! their names, and any other name is a connection from the settings.
//!
//! `switch`, `logout`, `refresh` and `configure` reach the network, so they
//! run on a job thread: the request loop goes on reading, and answers the
//! methods a host polls with while it waits (`allowedDuringJob`). The job
//! applies its result under `State.reader_mutex`, which the request loop holds
//! whenever it is not waiting for input, then answers the request itself.
const std = @import("std");
const server = @import("server.zig");
const jsonrpc = @import("jsonrpc.zig");
const io_mod = @import("../core/shared/io.zig");
const host_target = @import("../core/hosts/target.zig");
const debug_trace = @import("../core/shared/debug_trace.zig");
const model_provider = @import("../core/config/model_provider.zig");
const configured_provider = @import("../core/config/configured_provider.zig");
const config_runtime = @import("../core/config/config_runtime.zig");
const credentials = @import("../core/auth/credentials.zig");
const secret = @import("../core/auth/secret.zig");
const auth_runtime = @import("../core/auth/auth_runtime.zig");
const byok_binding = @import("../core/auth/byok_binding.zig");
const login_flow = @import("../core/auth/login_flow.zig");
const chatgpt_oauth = @import("../core/auth/chatgpt_oauth.zig");
const grok_oauth = @import("../core/auth/grok_oauth.zig");
const google_oauth = @import("../core/auth/google_oauth.zig");
const oauth_transport = @import("../core/auth/oauth_transport.zig");
const provider_setup = @import("../core/auth/provider_setup.zig");
const provider_usage = @import("../core/session/provider_usage.zig");
const model_catalog = @import("../core/gateway/model_catalog.zig");
const catalog_failure_text = @import("../core/gateway/catalog_failure_text.zig");
const provider_set_mod = @import("../core/gateway/provider_set.zig");
const types = @import("../core/shared/types.zig");
const acp_runner = @import("../core/cli/acp_runner.zig");

const Allocator = std.mem.Allocator;
const ServerState = server.ServerState;
const ErrorCode = jsonrpc.ErrorCode;
const ProviderId = model_provider.ProviderId;

pub const unknown_provider_message = "provider must be gateway, codex, grok, google, vercel, or a configured provider";
const refresh_targets_message = "OAuth refresh requires codex, grok, google, or vercel";
const job_running_message = "Provider operation already in progress";

pub const Method = enum {
    switch_provider,
    status,
    logout,
    refresh,
    configure,
    login_start,
    login_status,
    login_submit_code,
    login_cancel,
    usage,
    setup_start,
    setup_status,

    pub fn parse(name: []const u8) ?Method {
        const prefix = "fx/provider/";
        if (!std.mem.startsWith(u8, name, prefix)) return null;
        const rest = name[prefix.len..];
        const table = [_]struct { []const u8, Method }{
            .{ "switch", .switch_provider },
            .{ "status", .status },
            .{ "logout", .logout },
            .{ "refresh", .refresh },
            .{ "configure", .configure },
            .{ "login/start", .login_start },
            .{ "login/status", .login_status },
            .{ "login/submitCode", .login_submit_code },
            .{ "login/cancel", .login_cancel },
            .{ "usage", .usage },
            .{ "setup/start", .setup_start },
            .{ "setup/status", .setup_status },
        };
        for (table) |entry| if (std.mem.eql(u8, rest, entry[0])) return entry[1];
        return null;
    }

    /// The methods that change the server's provider or credential run as a
    /// job, and wait for no prompt: a running prompt refuses them.
    pub fn isJob(self: Method) bool {
        return switch (self) {
            .switch_provider, .logout, .refresh, .configure => true,
            else => false,
        };
    }

    /// What a host may ask while a job runs: reads, and the sign-in and
    /// import methods, which own their own workers.
    pub fn allowedDuringJob(self: Method) bool {
        return !self.isJob();
    }
};

/// Wire names (`byok_binding`): `gateway` is the `byok` connection, `vercel`
/// is AI Gateway.
pub const providerFromWire = byok_binding.providerFromWire;
pub const launchProviderFromWire = byok_binding.launchProviderFromWire;
pub const providerToWire = byok_binding.providerToWire;
pub const isByok = byok_binding.isProvider;

const LoginProvider = enum {
    codex,
    grok,
    google,
    vercel,

    fn wire(self: LoginProvider) []const u8 {
        return @tagName(self);
    }
};

pub const State = struct {
    /// Held by the request loop whenever it is not waiting for input, and by
    /// a job while it applies its result.
    reader_mutex: std.Io.Mutex = .init,
    job: ?*Job = null,
    login: login_flow.SignInRuntime = .{},
    login_provider: ?LoginProvider = null,
    login_method: acp_runner.LoginMethod = .device_code,
    login_terminal: ?login_flow.SignInState = null,
    login_error: ?[]const u8 = null,
    setup: ?provider_setup.Runtime = null,
    /// Registries a `configure` replaced. Sessions and bundles may still
    /// borrow their definitions, so they live until the server ends.
    retired_registries: std.ArrayList(configured_provider.Registry) = .empty,

    pub fn deinit(self: *State, alloc: Allocator) void {
        if (self.job) |job| {
            job.cancel.store(true, .release);
            job.thread.join();
            job.destroy();
            self.job = null;
        }
        if (comptime !host_target.is_wasm) {
            // A sign-in worker may be inside a provider request: `deinit`
            // cancels and joins it.
            self.login.deinit(alloc);
            if (self.setup) |*setup| setup.deinit();
        }
        self.setup = null;
        for (self.retired_registries.items) |*registry| registry.deinit(alloc);
        self.retired_registries.deinit(alloc);
    }
};

pub fn lockReader(state: *ServerState) void {
    state.provider_control.reader_mutex.lockUncancelable(io_mod.getIo());
}

pub fn unlockReader(state: *ServerState) void {
    state.provider_control.reader_mutex.unlock(io_mod.getIo());
}

/// Whether a job runs. Frees a job that has answered. Call from the request
/// loop with the reader mutex held.
pub fn jobRunning(state: *ServerState) bool {
    const job = state.provider_control.job orelse return false;
    if (!job.done.load(.acquire)) return true;
    job.thread.join();
    job.destroy();
    state.provider_control.job = null;
    return false;
}

/// Cancels a running job's network step. A cancelled job answers with
/// `request_cancelled` and changes nothing.
pub fn cancelJob(state: *ServerState) void {
    if (state.provider_control.job) |job| job.cancel.store(true, .release);
}

/// `$/cancel_request` for a job's request. Returns whether it named the job.
pub fn cancelJobRequest(state: *ServerState, id: jsonrpc.RequestId) bool {
    const job = state.provider_control.job orelse return false;
    const own = job.id orelse return false;
    if (!own.eql(id)) return false;
    job.cancel.store(true, .release);
    return true;
}

/// Ends a running job before the server's last steps. Call without the
/// reader mutex: the job takes it to apply its result.
pub fn finishJob(state: *ServerState) void {
    const job = state.provider_control.job orelse return;
    job.cancel.store(true, .release);
    job.thread.join();
    job.destroy();
    state.provider_control.job = null;
}

pub fn dispatch(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message, method: Method) !void {
    if (comptime host_target.is_wasm) return writeUnavailable(state, alloc, msg);
    if (state.cfg.minimalKernel()) return writeUnavailable(state, alloc, msg);
    if (method.isJob()) {
        if (jobRunning(state)) return writeError(state, alloc, msg, ErrorCode.invalid_request, job_running_message);
        if (state.active_prompt != null) return writeError(state, alloc, msg, ErrorCode.invalid_request, "Prompt already in progress");
    }
    return switch (method) {
        .status => handleStatus(state, alloc, msg),
        .switch_provider => handleSwitch(state, alloc, msg),
        .logout => handleLogout(state, alloc, msg),
        .refresh => handleRefresh(state, alloc, msg),
        .configure => handleConfigure(state, alloc, msg),
        .login_start => handleLoginStart(state, alloc, msg),
        .login_status => handleLoginStatus(state, alloc, msg),
        .login_submit_code => handleLoginSubmitCode(state, alloc, msg),
        .login_cancel => handleLoginCancel(state, alloc, msg),
        .usage => handleUsage(state, alloc, msg),
        .setup_start => handleSetupStart(state, alloc, msg),
        .setup_status => handleSetupStatus(state, alloc, msg),
    };
}

fn writeUnavailable(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    return writeError(state, alloc, msg, ErrorCode.method_not_found, "Method not found");
}

fn writeError(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message, code: i64, message: []const u8) !void {
    return state.writer.writeError(alloc, msg.id, .{ .code = code, .message = message });
}

fn writeJson(state: *ServerState, alloc: Allocator, id: ?jsonrpc.RequestId, value: anytype) !void {
    const payload = try std.json.Stringify.valueAlloc(alloc, value, .{});
    defer alloc.free(payload);
    try state.writer.writeResponse(alloc, id, payload);
}

// ----------------------------------------------------------------------------
// Params

const Params = struct {
    parsed: ?std.json.Parsed(std.json.Value) = null,

    fn deinit(self: *Params) void {
        if (self.parsed) |*parsed| parsed.deinit();
    }

    fn string(self: *const Params, name: []const u8) ?[]const u8 {
        const parsed = self.parsed orelse return null;
        const value = parsed.value.object.get(name) orelse return null;
        return if (value == .string) value.string else null;
    }

    fn has(self: *const Params, name: []const u8) bool {
        const parsed = self.parsed orelse return false;
        const value = parsed.value.object.get(name) orelse return false;
        return value != .null;
    }
};

/// Parses the params object. Absent params read as `{}`. A `sessionId`, when
/// given, must name the active session. Writes the error reply itself and
/// returns null then.
fn parseParams(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !?Params {
    const raw = msg.params_raw orelse return .{};
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch {
        try writeError(state, alloc, msg, ErrorCode.invalid_params, "Invalid params");
        return null;
    };
    if (parsed.value == .null) {
        parsed.deinit();
        return .{};
    }
    if (parsed.value != .object) {
        parsed.deinit();
        try writeError(state, alloc, msg, ErrorCode.invalid_params, "Params must be object");
        return null;
    }
    if (parsed.value.object.get("sessionId")) |value| {
        const problem: ?[]const u8 = if (value != .string or value.string.len == 0)
            "sessionId must be a non-empty string"
        else if (state.active_session) |*active|
            (if (std.mem.eql(u8, active.session_id, value.string)) null else "Session is not active")
        else
            "Session is not active";
        if (problem) |message| {
            parsed.deinit();
            try writeError(state, alloc, msg, if (value != .string) ErrorCode.invalid_params else ErrorCode.invalid_request, message);
            return null;
        }
    }
    return .{ .parsed = parsed };
}

/// The `provider` param as a bound provider; null asks for the server's
/// provider when `optional`. Writes the error reply itself on failure.
fn targetFromParams(
    state: *ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    params: *const Params,
    optional: bool,
) !?ProviderId {
    const name = params.string("provider") orelse {
        if (optional and !params.has("provider")) return state.provider;
        try writeError(state, alloc, msg, ErrorCode.invalid_params, if (params.has("provider")) unknown_provider_message else "Missing provider");
        return null;
    };
    return providerFromWire(name, state.configured_providers) orelse {
        try writeError(state, alloc, msg, ErrorCode.invalid_params, unknown_provider_message);
        return null;
    };
}

// ----------------------------------------------------------------------------
// Reads

fn credentialSourceName(state: *const ServerState) ?[]const u8 {
    const source = state.credential_source orelse return null;
    if (isByok(state.provider) and source == .configured) return "openai_api_key";
    return @tagName(source);
}

fn authenticated(state: *const ServerState) bool {
    if (state.api_key.len > 0) return true;
    const source = state.credential_source orelse return false;
    return switch (source) {
        .host_managed => true,
        // A connection with `auth: none` needs no key; the BYOK one does.
        .configured => !isByok(state.provider),
        else => false,
    };
}

fn handleStatus(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer state.subagent_authority_mutex.unlock(io_mod.getIo());
    try writeJson(state, alloc, msg.id, .{
        .provider = providerToWire(&state.provider),
        .model = @as([]const u8, state.selected_model),
        .authenticated = authenticated(state),
        .credentialSource = credentialSourceName(state),
        .accountId = @as(?[]const u8, state.account_id),
    });
}

/// A provider-neutral summary from the active session's own counters: the
/// tokens and prompts it has run and its context. It asks no provider, so it
/// never waits, and it carries no account limits (`/usage` reads those).
fn handleUsage(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    var target = (try targetFromParams(state, alloc, msg, &params, true)) orelse return;
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer state.subagent_authority_mutex.unlock(io_mod.getIo());
    const current = target.eql(state.provider);
    var summary: provider_usage.Summary = .{
        .provider = providerToWire(&target),
        .credential_source = if (current) credentialSourceName(state) else null,
        .account_id_present = current and state.account_id != null,
    };
    if (current) if (state.active_session) |*active| {
        const totals = active.provider_usage_totals;
        summary.setCounters(totals.input_tokens orelse 0, totals.output_tokens orelse 0, active.provider_request_count);
        summary.context_used = active.context_used.load(.acquire);
    };
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try summary.writeJson(&out.writer);
    try state.writer.writeResponse(alloc, msg.id, out.writer.buffered());
}

// ----------------------------------------------------------------------------
// Jobs

const JobKind = enum { switch_provider, logout, refresh, configure };

const Failure = struct {
    code: i64,
    message: []const u8,
    owned: bool,

    fn deinit(self: Failure, alloc: Allocator) void {
        if (self.owned) alloc.free(self.message);
    }
};

/// What a job's network step found, for its apply step.
const Landed = struct {
    credential: ?credentials.Credential = null,
    catalog: ?std.ArrayList(model_catalog.ModelCatalogEntry) = null,
    catalog_provider: ?model_catalog.Provider = null,
    model: ?[]u8 = null,
    /// A `configure`'s new registry, and the binding to restore when the
    /// apply step fails.
    registry: ?configured_provider.Registry = null,
    previous_binding: ?byok_binding.Binding = null,
    had_binding: bool = false,
    response_url: ?[]u8 = null,

    fn deinit(self: *Landed, alloc: Allocator) void {
        if (self.credential) |*credential| credential.deinit(alloc);
        if (self.catalog) |*catalog| model_catalog.freeModelCatalog(alloc, catalog);
        if (self.model) |model| alloc.free(model);
        if (self.registry) |*registry| registry.deinit(alloc);
        if (self.previous_binding) |*binding| binding.deinit(alloc);
        if (self.response_url) |url| alloc.free(url);
        self.* = .{};
    }
};

const Job = struct {
    state: *ServerState,
    alloc: Allocator,
    kind: JobKind,
    id: ?jsonrpc.RequestId,
    target: ProviderId,
    thread: std.Thread = undefined,
    cancel: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    // What the job reads of the server, copied when it starts.
    provider_set: provider_set_mod.Set,
    definitions: []const configured_provider.Definition,
    workspace_root: []u8,
    home: ?[]const u8,
    current_model: ?[]u8,
    server_model: ?[]u8,
    gateway_source_preference: ?types.CredentialSource,
    account_id: ?[]u8,
    // `configure`'s pair; the key is a secret.
    base_url: ?[]u8 = null,
    api_key: ?[]u8 = null,

    fn destroy(self: *Job) void {
        const alloc = self.alloc;
        if (self.id) |id| if (id == .string) alloc.free(id.string);
        alloc.free(self.workspace_root);
        if (self.current_model) |model| alloc.free(model);
        if (self.server_model) |model| alloc.free(model);
        if (self.account_id) |account| alloc.free(account);
        if (self.base_url) |url| alloc.free(url);
        if (self.api_key) |key| secret.zeroAndFree(alloc, key);
        alloc.destroy(self);
    }

    fn cfg(self: *const Job) *const acp_runner.Config {
        return &self.state.cfg;
    }

    fn transport(self: *const Job) oauth_transport.Provider {
        return self.state.cfg.gateway_provider.oauth_transport;
    }
};

fn startJob(
    state: *ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    kind: JobKind,
    target: ProviderId,
    pair: ?byok_binding.ConfigureArgs,
) !void {
    const job = try alloc.create(Job);
    var owned = false;
    errdefer if (!owned) alloc.destroy(job);
    const id: ?jsonrpc.RequestId = if (msg.id) |value| switch (value) {
        .string => |text| .{ .string = try alloc.dupe(u8, text) },
        else => value,
    } else null;
    errdefer if (!owned) if (id) |value| if (value == .string) alloc.free(value.string);
    const workspace_root = try alloc.dupe(u8, state.workspace_root);
    errdefer if (!owned) alloc.free(workspace_root);
    job.* = .{
        .state = state,
        .alloc = alloc,
        .kind = kind,
        .id = id,
        .target = target,
        .provider_set = state.cfg.provider_set,
        .definitions = state.configured_providers.definitions,
        .workspace_root = workspace_root,
        .home = state.cfg.home_override orelse io_mod.homeDir(),
        .current_model = null,
        .server_model = null,
        .gateway_source_preference = state.gateway_source_preference,
        .account_id = null,
    };
    owned = true;
    errdefer job.destroy();
    if (state.active_session) |*active| job.current_model = try alloc.dupe(u8, active.model);
    if (state.process_model_override and state.selected_model.len > 0) job.server_model = try alloc.dupe(u8, state.selected_model);
    if (state.account_id) |account| if (target.eql(state.provider)) {
        job.account_id = try alloc.dupe(u8, account);
    };
    if (pair) |value| {
        job.base_url = try byok_binding.normalizeBaseUrl(alloc, value.base_url);
        job.api_key = try alloc.dupe(u8, value.api_key);
    }
    // The job inherits the embedded runtime's environment (`io_mod.spawn`).
    job.thread = try io_mod.spawn(.{}, jobMain, .{job});
    state.provider_control.job = job;
}

fn jobMain(job: *Job) void {
    const alloc = job.alloc;
    var landed: Landed = .{};
    defer landed.deinit(alloc);
    const outcome = runJob(job, &landed);
    const state = job.state;
    lockReader(state);
    defer {
        job.done.store(true, .release);
        unlockReader(state);
    }
    const failure: ?Failure = if (outcome) |_| null else |err| failure: {
        // A configure that failed before it applied restores the old pair.
        if (job.kind == .configure) restoreBinding(job, &landed);
        break :failure jobFailure(job, err);
    };
    if (failure) |value| {
        defer value.deinit(alloc);
        state.writer.writeError(alloc, job.id, .{ .code = value.code, .message = value.message }) catch {};
        return;
    }
    const response = applyJob(job, &landed) catch |err| {
        if (job.kind == .configure) restoreBinding(job, &landed);
        const late = jobFailure(job, err);
        defer late.deinit(alloc);
        state.writer.writeError(alloc, job.id, .{ .code = late.code, .message = late.message }) catch {};
        return;
    };
    defer alloc.free(response);
    state.writer.writeResponse(alloc, job.id, response) catch {};
}

/// The text a failed job answers with. Errors named in `JobError` carry the
/// message the network step wrote into `job_failure_text`.
fn jobFailure(job: *Job, err: anyerror) Failure {
    const alloc = job.alloc;
    if (job_failure_text) |text| {
        job_failure_text = null;
        return .{ .code = job_failure_code, .message = text, .owned = true };
    }
    const code: i64, const text: []const u8 = switch (err) {
        error.Cancelled => .{ ErrorCode.request_cancelled, "Request cancelled" },
        error.OutOfMemory => .{ ErrorCode.internal_error, "OutOfMemory" },
        else => .{
            if (auth_runtime.preparationFailureNotice(err) != null) ErrorCode.invalid_request else ErrorCode.internal_error,
            auth_runtime.preparationFailureNotice(err) orelse @errorName(err),
        },
    };
    _ = alloc;
    return .{ .code = code, .message = text, .owned = false };
}

/// A job's own reply text, owned by the job thread that wrote it.
threadlocal var job_failure_text: ?[]u8 = null;
threadlocal var job_failure_code: i64 = 0;

fn fail(job: *Job, code: i64, comptime fmt: []const u8, args: anytype) error{ JobFailed, OutOfMemory } {
    job_failure_text = try job.alloc.print(fmt, args);
    job_failure_code = code;
    return error.JobFailed;
}

fn runJob(job: *Job, landed: *Landed) !void {
    switch (job.kind) {
        .switch_provider => try prepareActivation(job, landed),
        .configure => try prepareConfigure(job, landed),
        .logout => try runLogout(job),
        .refresh => try runRefresh(job, landed),
    }
    if (job.cancel.load(.acquire)) return error.Cancelled;
}

fn stagedCredential(job: *Job, provider: ProviderId) !credentials.Credential {
    const state = job.state;
    if (state.cfg.auth_mode == .host_managed or server.hostManagesRoute(state.cfg, provider)) return server.hostManagedCredential();
    if (provider == .gateway) if (state.cfg.credential_override) |override| {
        return .{ .token = try job.alloc.dupe(u8, override), .source = .ai_gateway_api_key };
    };
    const prepared = auth_runtime.prepareCredential(
        job.alloc,
        job.transport(),
        state.cfg.secret_store,
        provider,
        if (provider == .gateway) job.gateway_source_preference else null,
    ) catch |err| switch (err) {
        error.GoogleSignInRequired => return fail(job, ErrorCode.invalid_request, "{s}", .{credentials.google_sign_in_required_message}),
        error.GoogleSessionDamaged => return fail(job, ErrorCode.invalid_request, "{s}", .{credentials.google_session_damaged_message}),
        else => return err,
    };
    return prepared orelse fail(job, ErrorCode.invalid_request, "{s}", .{missingCredentialText(provider)});
}

fn missingCredentialText(provider: ProviderId) []const u8 {
    if (isByok(provider)) return "Configure the gateway endpoint first: fx/provider/configure with baseUrl and apiKey";
    return server.missingCredentialMessage(provider);
}

/// Reads the target's credential and model list, and picks its model.
fn prepareActivation(job: *Job, landed: *Landed) !void {
    const alloc = job.alloc;
    const target = job.target;
    // A refresh stages the credential it renewed.
    if (landed.credential == null) landed.credential = try stagedCredential(job, target);
    const credential = &landed.credential.?;
    if (credential.source != .host_managed and !model_provider.authorizesCredential(target, credential.source)) {
        return fail(job, ErrorCode.invalid_request, "Credential cannot authorize the selected provider", .{});
    }
    if (credential.source != .host_managed and credential.source != .configured and credential.token.len == 0) {
        return fail(job, ErrorCode.invalid_request, "{s}", .{missingCredentialText(target)});
    }
    var set = job.provider_set;
    set.definitions = if (landed.registry) |registry| registry.definitions else job.definitions;
    const catalog_provider = set.select(target).model_catalog orelse
        return fail(job, ErrorCode.invalid_request, "Selected provider is unavailable in this host", .{});
    landed.catalog_provider = catalog_provider;
    const access = catalogAccess(job, credential);
    var fetched = try catalog_provider.fetch(alloc, .{
        .access = access,
        .endpoint = job.state.cfg.gateway_models_path,
        .cancel_flag = &job.cancel,
        .view = .picker,
    });
    if (job.cancel.load(.acquire)) {
        switch (fetched) {
            .catalog => |*catalog| model_catalog.freeModelCatalog(alloc, catalog),
            .failure => {},
        }
        return error.Cancelled;
    }
    const catalog = switch (fetched) {
        .catalog => |catalog| catalog,
        .failure => |failure| {
            debug_trace.logf("provider", "acp provider control catalog rejected provider={s} category={t}", .{ target.label(), failure.category });
            job_failure_text = try catalog_failure_text.reason(alloc, target, failure, .{
                .surface = .acp,
                .source = if (credential.source == .host_managed) .host_managed else credential.source,
            });
            job_failure_code = ErrorCode.invalid_request;
            return error.JobFailed;
        },
    };
    landed.catalog = catalog;
    if (target != .configured and catalog.items.len == 0) {
        return fail(job, ErrorCode.invalid_request, "Provider returned no supported models", .{});
    }
    var settings = try config_runtime.loadMergedSettingsFor(alloc, job.home, job.workspace_root, .chosen_by_caller);
    defer settings.deinit(alloc);
    const chosen = chooseModel(catalog.items, .{
        .current = job.current_model,
        .server = job.server_model,
        .saved = settings.models.get(target),
        .fallback = if (isByok(target)) byok_binding.default_model else null,
    }) orelse return fail(job, ErrorCode.invalid_request, "Configure a model for the selected provider", .{});
    landed.model = try alloc.dupe(u8, chosen);
}

fn catalogAccess(job: *const Job, credential: *const credentials.Credential) credentials.CatalogAccess {
    if (job.state.cfg.auth_mode == .host_managed or credential.source == .host_managed) return .host_managed;
    return credentials.catalogAccessForCredentialAndAccount(
        credential.source,
        credential.token,
        credential.gatewayTeam(),
        credential.account_id,
    );
}

const ModelChoice = struct {
    /// The active session's model.
    current: ?[]const u8 = null,
    /// A model the launch named (`--model`, the embedded `model`).
    server: ?[]const u8 = null,
    /// The settings' model for the target.
    saved: ?[]const u8 = null,
    /// A model to use when the list is empty and nothing else names one.
    fallback: ?[]const u8 = null,
};

/// The model a switch selects: the first of the session's, the launch's and
/// the settings' models that the list offers, else the list's first. A
/// connection that lists no models takes the launch's or the settings' model,
/// else `fallback`. Borrows from `entries` or `choice`.
fn chooseModel(entries: []const model_catalog.ModelCatalogEntry, choice: ModelChoice) ?[]const u8 {
    if (entries.len == 0) return choice.server orelse choice.saved orelse choice.fallback;
    for ([_]?[]const u8{ choice.current, choice.server, choice.saved }) |candidate| {
        const wanted = candidate orelse continue;
        for (entries) |entry| if (std.mem.eql(u8, entry.id, wanted)) return entry.id;
    }
    return entries[0].id;
}

fn prepareConfigure(job: *Job, landed: *Landed) !void {
    const alloc = job.alloc;
    const base_url = job.base_url.?;
    const api_key = job.api_key.?;
    // A pair that cannot be read cannot be put back if this configure fails,
    // so it is left as it is.
    landed.previous_binding = byok_binding.load(alloc) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            debug_trace.logf("auth", "BYOK binding read before save failed err={t}", .{err});
            return fail(job, ErrorCode.internal_error, "Failed to save Gateway URL and API key", .{});
        },
    };
    landed.had_binding = landed.previous_binding != null;
    byok_binding.save(alloc, base_url, api_key) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            debug_trace.logf("auth", "BYOK binding save failed err={t}", .{err});
            return fail(job, ErrorCode.internal_error, "Failed to save Gateway URL and API key", .{});
        },
    };
    landed.registry = try registryWithByok(alloc, job.definitions);
    job.target = (model_provider.parse(byok_binding.provider_id).?).bind(landed.registry.?) catch
        return fail(job, ErrorCode.internal_error, "The gateway connection is unavailable", .{});
    landed.response_url = try alloc.print("{s}/responses", .{base_url});
    try prepareActivation(job, landed);
}

/// A registry of `definitions` with the `byok` connection read again from the
/// saved binding. Other definitions are borrowed from the registry they came
/// from, which the server keeps (`State.retired_registries`).
fn registryWithByok(alloc: Allocator, definitions: []const configured_provider.Definition) !configured_provider.Registry {
    const arena = try alloc.create(std.heap.ArenaAllocator);
    arena.* = .init(alloc);
    var registry: configured_provider.Registry = .{ .arena = arena };
    errdefer registry.deinit(alloc);
    const owned = arena.allocator();
    var list: std.ArrayList(configured_provider.Definition) = .empty;
    try list.ensureTotalCapacity(owned, definitions.len + 1);
    for (definitions) |definition| {
        if (std.ascii.eqlIgnoreCase(definition.id, byok_binding.provider_id)) continue;
        list.appendAssumeCapacity(definition);
    }
    list.appendAssumeCapacity(try byok_binding.definition(owned, alloc));
    registry.definitions = list.items;
    return registry;
}

fn restoreBinding(job: *Job, landed: *Landed) void {
    if (landed.previous_binding) |binding| {
        byok_binding.save(job.alloc, binding.base_url, binding.api_key) catch |err| {
            debug_trace.logf("auth", "BYOK binding restore failed err={t}", .{err});
        };
    } else if (!landed.had_binding) {
        _ = byok_binding.delete() catch |err| {
            debug_trace.logf("auth", "BYOK binding removal failed err={t}", .{err});
        };
    }
}

fn runLogout(job: *Job) !void {
    const alloc = job.alloc;
    const target = job.target;
    switch (target) {
        .codex => _ = chatgpt_oauth.logout(alloc, job.transport(), null) catch |err| return logoutFailed(job, err),
        .grok => _ = grok_oauth.logout(alloc, job.transport(), null) catch |err| return logoutFailed(job, err),
        .google => _ = google_oauth.signOutOnDevice(alloc, null) catch |err| return logoutFailed(job, err),
        .gateway => _ = login_flow.logout(alloc, job.transport(), null) catch |err| return logoutFailed(job, err),
        .configured => {
            if (!isByok(target)) return fail(job, ErrorCode.invalid_params, "Configured providers have no stored sign-in", .{});
            _ = byok_binding.delete() catch |err| return logoutFailed(job, err);
        },
    }
}

fn logoutFailed(job: *Job, err: anyerror) error{ JobFailed, OutOfMemory } {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    debug_trace.logf("auth", "acp provider logout failed provider={s} err={t}", .{ job.target.label(), err });
    return fail(job, ErrorCode.internal_error, "Provider logout failed", .{});
}

fn runRefresh(job: *Job, landed: *Landed) !void {
    const alloc = job.alloc;
    const target = job.target;
    if (target == .configured) return fail(job, ErrorCode.invalid_params, "{s}", .{refresh_targets_message});
    var credential = try stagedCredential(job, target);
    if (credentials.sourceRefreshable(credential.source)) {
        const refreshed = auth_runtime.refreshCredentialForAccount(
            job.transport(),
            alloc,
            credential.source,
            .force,
            job.account_id orelse credential.account_id,
            credential.token,
        ) catch |err| {
            credential.deinit(alloc);
            if (err == error.OutOfMemory) return error.OutOfMemory;
            debug_trace.logf("auth", "acp provider refresh failed provider={s} err={t}", .{ target.label(), err });
            return fail(job, ErrorCode.invalid_request, "Provider credential refresh failed", .{});
        };
        if (refreshed) |value| {
            credential.deinit(alloc);
            credential = value;
        }
    }
    landed.credential = credential;
    // Like byok, a refresh activates the provider it renewed.
    try prepareActivation(job, landed);
}

/// Applies a job's result to the server, under the reader mutex. Returns the
/// reply.
fn applyJob(job: *Job, landed: *Landed) ![]u8 {
    const state = job.state;
    const alloc = job.alloc;
    var target = job.target;
    switch (job.kind) {
        .switch_provider, .configure, .refresh => {
            const model = landed.model.?;
            {
                // What can fail runs before the session moves, so a failure
                // leaves the server and the session as they were.
                try state.provider_control.retired_registries.ensureUnusedCapacity(alloc, 1);
                const model_copy = try alloc.dupe(u8, model);
                var model_kept = false;
                defer if (!model_kept) alloc.free(model_copy);
                state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
                defer state.subagent_authority_mutex.unlock(io_mod.getIo());
                if (state.active_session) |*session| {
                    server.commitActiveSessionProvider(alloc, session, target, model) catch
                        return fail(job, ErrorCode.internal_error, "Failed to persist session provider", .{});
                }
                if (landed.registry) |registry| {
                    state.provider_control.retired_registries.appendAssumeCapacity(state.configured_providers);
                    state.configured_providers = registry;
                    state.cfg.provider_set.definitions = registry.definitions;
                    landed.registry = null;
                }
                model_kept = true;
                if (state.selected_model.len > 0) alloc.free(state.selected_model);
                state.selected_model = model_copy;
                state.provider = target;
                // New sessions follow the selection (`planSessionPair`).
                state.process_provider_override = true;
                state.process_model_override = true;
                const credential = &landed.credential.?;
                const access = catalogAccess(job, credential);
                if (landed.catalog) |*catalog| {
                    state.capability_resolver.adoptOwnedCatalog(alloc, landed.catalog_provider.?, access, catalog);
                    landed.catalog = null;
                }
                server.supersedeStartupCredential(state);
                if (credential.source == .host_managed) {
                    clearServerCredential(state);
                    state.credential_source = .host_managed;
                    if (state.active_session) |*session| session.credential_source = .host_managed;
                } else {
                    server.adoptServerCredential(state, credential);
                }
                landed.credential.?.deinit(alloc);
                landed.credential = null;
                server.pointWebSearchAtSession(state);
            }
            // The binding now in use is the one to keep.
            if (landed.previous_binding) |*binding| binding.deinit(alloc);
            landed.previous_binding = null;
            landed.had_binding = true;
            if (job.kind == .configure) {
                return std.json.Stringify.valueAlloc(alloc, .{
                    .provider = "gateway",
                    .model = model,
                    .responseUrl = @as([]const u8, landed.response_url.?),
                    .credentialPersistence = "profile",
                }, .{});
            }
            return std.json.Stringify.valueAlloc(alloc, .{ .provider = providerToWire(&target), .model = model }, .{});
        },
        .logout => {
            if (target.eql(state.provider)) {
                state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
                defer state.subagent_authority_mutex.unlock(io_mod.getIo());
                clearServerCredential(state);
            }
            return std.json.Stringify.valueAlloc(alloc, .{ .provider = providerToWire(&target), .loggedOut = true }, .{});
        },
    }
}

/// Drops the server's credential, as after a sign-out of its provider. Call
/// with `subagent_authority_mutex` held.
fn clearServerCredential(state: *ServerState) void {
    const previous_key = state.api_key;
    const previous_team = state.gateway_team;
    const previous_account = state.account_id;
    state.api_key = &.{};
    state.credential_source = null;
    state.credential_refresh_after_ms = null;
    state.account_id = null;
    state.gateway_team = null;
    if (state.active_session) |*active| {
        active.api_key = &.{};
        active.credential_source = null;
        active.credential_refresh_after_ms = null;
        active.account_id = null;
    }
    server.pointWebSearchAtSession(state);
    if (previous_key.len > 0) secret.zeroAndFree(state.alloc, previous_key);
    if (previous_team) |team| state.alloc.free(team);
    if (previous_account) |account| state.alloc.free(account);
}

fn handleSwitch(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const target = (try targetFromParams(state, alloc, msg, &params, false)) orelse return;
    try startJob(state, alloc, msg, .switch_provider, target, null);
}

fn handleLogout(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const target = (try targetFromParams(state, alloc, msg, &params, false)) orelse return;
    if (target == .configured and !isByok(target)) {
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "Configured providers have no stored sign-in");
    }
    // A sign-in in flight would save a login right after the sign-out.
    if (state.provider_control.login.snapshot().state == .polling) {
        return writeError(state, alloc, msg, ErrorCode.invalid_request, "Cancel or complete the active login first");
    }
    try startJob(state, alloc, msg, .logout, target, null);
}

fn handleRefresh(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const target = (try targetFromParams(state, alloc, msg, &params, true)) orelse return;
    if (target == .configured) {
        return writeError(state, alloc, msg, ErrorCode.invalid_params, refresh_targets_message);
    }
    try startJob(state, alloc, msg, .refresh, target, null);
}

fn handleConfigure(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const base_url = params.string("baseUrl") orelse return writeError(state, alloc, msg, ErrorCode.invalid_params, "Missing baseUrl");
    const api_key = params.string("apiKey") orelse return writeError(state, alloc, msg, ErrorCode.invalid_params, "Missing apiKey");
    if (api_key.len == 0) return writeError(state, alloc, msg, ErrorCode.invalid_params, "apiKey must not be empty");
    if (configureRefusal(base_url, api_key)) |text| return writeError(state, alloc, msg, ErrorCode.invalid_params, text);
    const byok = model_provider.parse(byok_binding.provider_id).?;
    try startJob(state, alloc, msg, .configure, byok, .{ .base_url = base_url, .api_key = api_key });
}

/// fork(byok): why `fx/provider/configure` refuses the pair, or null. The
/// base URL's reason says what the URL must be, so a host can show it.
fn configureRefusal(base_url: []const u8, api_key: []const u8) ?[]const u8 {
    byok_binding.checkBaseUrl(base_url) catch |err| return switch (err) {
        inline else => |known| "Invalid baseUrl: " ++ comptime byok_binding.baseUrlAdvice(known),
    };
    if (!byok_binding.validApiKey(api_key)) return "Invalid apiKey";
    return null;
}

// ----------------------------------------------------------------------------
// Sign-in

fn handleLoginStart(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const control = &state.provider_control;
    const provider: LoginProvider = if (params.string("provider")) |name| provider: {
        if (std.mem.eql(u8, name, "gateway")) return writeError(state, alloc, msg, ErrorCode.invalid_params, "gateway takes an API key: use fx/provider/configure");
        break :provider std.meta.stringToEnum(LoginProvider, name) orelse
            return writeError(state, alloc, msg, ErrorCode.invalid_params, "provider must be codex, grok, google, or vercel");
    } else if (params.has("provider"))
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "provider must be codex, grok, google, or vercel")
    else
        .codex;
    const method: acp_runner.LoginMethod = if (params.string("method")) |name|
        std.meta.stringToEnum(acp_runner.LoginMethod, name) orelse
            return writeError(state, alloc, msg, ErrorCode.invalid_params, "method must be device_code or browser")
    else if (params.has("method"))
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "method must be device_code or browser")
    else switch (provider) {
        // Google offers only a browser sign-in, and Vercel only a device code.
        .google => .browser,
        .vercel => .device_code,
        else => state.cfg.default_login_method,
    };
    if (provider == .google and method == .device_code) {
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "google signs in with method browser");
    }
    if (provider == .vercel and method == .browser) {
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "vercel signs in with method device_code");
    }
    // A sign-in that ended and nobody read is reaped first.
    try reapLogin(state, alloc);
    const transport = state.cfg.gateway_provider.oauth_transport;
    const started = switch (provider) {
        .codex => if (method == .device_code)
            chatgpt_oauth.startDeviceSignIn(&control.login, alloc, transport)
        else
            chatgpt_oauth.startSignIn(&control.login, alloc, transport),
        .grok => if (method == .device_code)
            grok_oauth.startDeviceSignIn(&control.login, alloc, transport)
        else
            grok_oauth.startSignIn(&control.login, alloc, transport),
        .google => google_oauth.startSignIn(&control.login, alloc, transport),
        .vercel => control.login.start(alloc, transport),
    } catch |err| {
        if (err == error.OutOfMemory) return err;
        const text = try alloc.print("Could not start the sign-in: {s}", .{@errorName(err)});
        defer alloc.free(text);
        return writeError(state, alloc, msg, ErrorCode.invalid_request, text);
    };
    if (!started) return writeError(state, alloc, msg, ErrorCode.invalid_request, "Provider login already in progress");
    control.login_provider = provider;
    control.login_method = method;
    control.login_terminal = null;
    control.login_error = null;
    return writeLoginSnapshot(state, alloc, msg.id, control.login.snapshot(), null);
}

/// Records what an ended sign-in came to, and frees its worker.
fn reapLogin(state: *ServerState, alloc: Allocator) !void {
    const control = &state.provider_control;
    switch (control.login.pollTransition(alloc)) {
        .none => {},
        .cancelled => {
            control.login_terminal = .cancelled;
            control.login_error = null;
        },
        .failed => |err| {
            control.login_terminal = .failed;
            control.login_error = @errorName(err);
        },
        .succeeded => |completion| {
            var owned = completion;
            owned.deinit(alloc);
            control.login_terminal = .succeeded;
            control.login_error = null;
        },
    }
}

fn handleLoginStatus(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    const control = &state.provider_control;
    try reapLogin(state, alloc);
    const snapshot = control.login.snapshot();
    if (snapshot.state == .idle) if (control.login_terminal) |terminal| {
        return writeLoginSnapshot(state, alloc, msg.id, .{ .state = terminal }, control.login_error);
    };
    return writeLoginSnapshot(state, alloc, msg.id, snapshot, null);
}

fn handleLoginSubmitCode(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const code = params.string("code") orelse return writeError(state, alloc, msg, ErrorCode.invalid_params, "Missing code");
    if (code.len == 0 or code.len > login_flow.max_manual_code_bytes) {
        return writeError(state, alloc, msg, ErrorCode.invalid_params, "Invalid code");
    }
    if (!try state.provider_control.login.submitManualCode(alloc, code)) {
        return writeError(state, alloc, msg, ErrorCode.invalid_request, "This provider login is not accepting a manual code");
    }
    try state.writer.writeResponse(alloc, msg.id, "{\"accepted\":true}");
}

/// Asks the sign-in to stop and answers at once: the worker may be inside a
/// provider request, and `login/status` reads `cancelled` once it ends.
fn handleLoginCancel(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    const cancelled = state.provider_control.login.requestCancel();
    try state.writer.writeResponse(alloc, msg.id, if (cancelled) "{\"cancelled\":true}" else "{\"cancelled\":false}");
}

fn writeLoginSnapshot(
    state: *ServerState,
    alloc: Allocator,
    id: ?jsonrpc.RequestId,
    snapshot: login_flow.SignInSnapshot,
    failure: ?[]const u8,
) !void {
    const control = &state.provider_control;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    const writer = &out.writer;
    try writer.writeAll("{\"state\":");
    try jsonrpc.writeJsonStr(if (snapshot.preparing) "preparing" else @tagName(snapshot.state), writer);
    try writer.writeAll(",\"method\":");
    try jsonrpc.writeJsonStr(@tagName(control.login_method), writer);
    if (control.login_provider) |provider| {
        try writer.writeAll(",\"provider\":");
        try jsonrpc.writeJsonStr(provider.wire(), writer);
    }
    if (snapshot.verification_uri.len > 0) {
        if (control.login_method == .browser) {
            try writer.writeAll(",\"authorizationUrl\":");
            try jsonrpc.writeJsonStr(snapshot.verification_uri, writer);
        } else {
            try writer.writeAll(",\"verificationUri\":");
            try jsonrpc.writeJsonStr(snapshot.verification_uri, writer);
            if (snapshot.verification_uri_complete) |complete| {
                try writer.writeAll(",\"verificationUriComplete\":");
                try jsonrpc.writeJsonStr(complete, writer);
            }
        }
    }
    if (snapshot.user_code.len > 0) {
        try writer.writeAll(",\"userCode\":");
        try jsonrpc.writeJsonStr(snapshot.user_code, writer);
        try writer.print(",\"expiresIn\":{d}", .{@max(snapshot.expires_in, 0)});
    }
    try writer.print(",\"acceptsManualCode\":{s}", .{if (snapshot.accepts_manual_code) "true" else "false"});
    if (failure) |text| {
        try writer.writeAll(",\"error\":");
        try jsonrpc.writeJsonStr(text, writer);
    }
    try writer.writeByte('}');
    try state.writer.writeResponse(alloc, id, out.writer.buffered());
}

// ----------------------------------------------------------------------------
// Credential import

fn handleSetupStart(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    var params = (try parseParams(state, alloc, msg)) orelse return;
    defer params.deinit();
    const control = &state.provider_control;
    if (control.setup == null) control.setup = provider_setup.Runtime.init(state.alloc);
    if (!try control.setup.?.start()) {
        return writeError(state, alloc, msg, ErrorCode.invalid_request, "Provider setup already in progress or awaiting status");
    }
    try state.writer.writeResponse(alloc, msg.id, "{\"state\":\"running\"}");
}

fn handleSetupStatus(state: *ServerState, alloc: Allocator, msg: *jsonrpc.Message) !void {
    const setup = if (state.provider_control.setup) |*value| value else return state.writer.writeResponse(alloc, msg.id, "{\"state\":\"idle\"}");
    switch (setup.poll()) {
        .idle => try state.writer.writeResponse(alloc, msg.id, "{\"state\":\"idle\"}"),
        .running => try state.writer.writeResponse(alloc, msg.id, "{\"state\":\"running\"}"),
        .completed => |outcome| {
            var out: std.Io.Writer.Allocating = .init(alloc);
            defer out.deinit();
            switch (outcome) {
                .failed => |err| {
                    try out.writer.writeAll("{\"state\":\"failed\",\"error\":");
                    try jsonrpc.writeJsonStr(@errorName(err), &out.writer);
                },
                .report => |report| {
                    try out.writer.writeAll("{\"state\":\"completed\",\"report\":");
                    try report.writeJsonValue(&out.writer);
                },
            }
            try out.writer.writeByte('}');
            try state.writer.writeResponse(alloc, msg.id, out.writer.buffered());
        },
    }
}

// ----------------------------------------------------------------------------
// Tests

test "provider control parses every fx/provider method" {
    try std.testing.expectEqual(Method.switch_provider, Method.parse("fx/provider/switch").?);
    try std.testing.expectEqual(Method.login_submit_code, Method.parse("fx/provider/login/submitCode").?);
    try std.testing.expectEqual(Method.setup_status, Method.parse("fx/provider/setup/status").?);
    try std.testing.expectEqual(Method.usage, Method.parse("fx/provider/usage").?);
    try std.testing.expect(Method.parse("fx/provider/nope") == null);
    try std.testing.expect(Method.parse("fx/providers/switch") == null);
    try std.testing.expect(Method.switch_provider.isJob());
    try std.testing.expect(Method.configure.isJob());
    try std.testing.expect(Method.login_cancel.allowedDuringJob());
    try std.testing.expect(Method.status.allowedDuringJob());
    try std.testing.expect(!Method.logout.allowedDuringJob());
}

test "provider control maps wire names to providers and back" {
    const alloc = std.testing.allocator;
    var registry = try byok_binding.withDefinition(alloc, null);
    defer registry.deinit(alloc);

    var byok = providerFromWire("gateway", registry).?;
    try std.testing.expect(isByok(byok));
    try std.testing.expect(byok.configured.binding != null);
    try std.testing.expectEqualStrings("gateway", providerToWire(&byok));

    var vercel = providerFromWire("vercel", registry).?;
    try std.testing.expect(vercel == .gateway);
    try std.testing.expectEqualStrings("vercel", providerToWire(&vercel));

    for ([_][]const u8{ "codex", "grok", "google" }) |name| {
        var provider = providerFromWire(name, registry).?;
        try std.testing.expectEqualStrings(name, providerToWire(&provider));
    }
    try std.testing.expect(providerFromWire("Codex", registry) == null);
    try std.testing.expect(providerFromWire("missing", registry) == null);
    try std.testing.expect(providerFromWire("", registry) == null);

    try std.testing.expect(isByok(launchProviderFromWire("gateway").?));
    try std.testing.expect(launchProviderFromWire("vercel").? == .gateway);
    try std.testing.expect(launchProviderFromWire("codex").? == .codex);
    try std.testing.expectEqualStrings("lab", launchProviderFromWire("lab").?.label());
    try std.testing.expect(launchProviderFromWire("Codex") == null);
}

test "fork(byok): provider control says why it refuses a configure pair" {
    const insecure = configureRefusal("http://192.168.77.77:9/v1", "k") orelse return error.TestExpectedRefusal;
    try std.testing.expectEqualStrings("Invalid baseUrl: base_url uses https, or http only for localhost, 127.0.0.1, or [::1]", insecure);
    const invalid = configureRefusal("not a url", "k") orelse return error.TestExpectedRefusal;
    try std.testing.expectEqualStrings("Invalid baseUrl: base_url is an http or https URL with no user, query, or fragment", invalid);
    try std.testing.expectEqualStrings("Invalid apiKey", configureRefusal("https://api.example.test/v1", "a\nb").?);
    try std.testing.expect(configureRefusal("https://api.example.test/v1", "k") == null);
    try std.testing.expect(configureRefusal("http://127.0.0.1:9/v1", "k") == null);
}

test "provider control picks the session's model, then the saved one, then the list's first" {
    var ids = [_][3]u8{ "fst".*, "svd".*, "cur".* };
    var kind = "language".*;
    const entries = [_]model_catalog.ModelCatalogEntry{
        .{ .id = &ids[0], .model_type = &kind },
        .{ .id = &ids[1], .model_type = &kind },
        .{ .id = &ids[2], .model_type = &kind },
    };
    try std.testing.expectEqualStrings("cur", chooseModel(&entries, .{ .current = "cur", .saved = "svd" }).?);
    try std.testing.expectEqualStrings("svd", chooseModel(&entries, .{ .current = "gone", .saved = "svd" }).?);
    try std.testing.expectEqualStrings("svd", chooseModel(&entries, .{ .server = "svd", .saved = "cur" }).?);
    try std.testing.expectEqualStrings("fst", chooseModel(&entries, .{ .current = "gone" }).?);
    try std.testing.expectEqualStrings("launch", chooseModel(&.{}, .{ .server = "launch", .saved = "saved" }).?);
    try std.testing.expectEqualStrings("default", chooseModel(&.{}, .{ .fallback = "default" }).?);
    try std.testing.expect(chooseModel(&.{}, .{}) == null);
}
