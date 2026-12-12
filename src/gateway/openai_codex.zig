const std = @import("std");
const text_utils = @import("../core/shared/text_utils.zig");
const debug_trace = @import("../core/shared/debug_trace.zig");
const chatgpt_oauth = @import("../core/auth/chatgpt_oauth.zig");
const image_attachments = @import("../core/images/image_attachments.zig");
const secret = @import("../core/auth/secret.zig");
const stream_provider = @import("../core/agent/stream_provider.zig");
const io_mod = @import("../core/shared/io.zig");
const types = @import("../core/shared/types.zig");
const durable_model = @import("../core/shared/durable_model.zig");
const gateway_client = @import("client.zig");
const chat_completions_protocol = @import("chat_completions_protocol.zig");
const responses_protocol = @import("responses_protocol.zig");
const vercel_model_policy = @import("vercel_model_policy.zig");
const tool_call_ids = @import("tool_call_ids.zig");
const sse_stream = @import("sse.zig");
const model_tool_schema = @import("../core/tooling/model_tool_schema.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const model_capabilities = @import("../core/config/model_capabilities.zig");

const Allocator = std.mem.Allocator;
const endpoint = "https://chatgpt.com/backend-api/codex/responses";
const e2e_endpoint_env = "FX_TEST_OPENAI_CODEX_RESPONSES_URL";
/// fork(byok): a Codex API root (or one of its endpoints) every Codex
/// request goes to in place of chatgpt.com: https, or http on loopback.
pub const base_url_env = "FX_CODEX_BASE_URL";
const max_error_body_bytes: usize = 1024 * 1024;
const max_sse_line_bytes: usize = 32 * 1024 * 1024;
const max_sse_aggregate_bytes: usize = 64 * 1024 * 1024;
const max_sse_events: usize = 100_000;
const max_tool_calls: usize = 128;
const max_tool_identity_bytes: usize = 1024;
const max_tool_arguments_bytes: usize = 4 * 1024 * 1024;
const max_provider_state_bytes: usize = 4 * 1024 * 1024;
const transfer_buffer_bytes: usize = 256 * 1024;
const connect_timeout_ms: i64 = 30_000;

const CodexLimits = struct {
    aggregate_bytes: usize = max_sse_aggregate_bytes,
    events: usize = max_sse_events,
    tool_calls: usize = max_tool_calls,
    tool_identity_bytes: usize = max_tool_identity_bytes,
    tool_arguments_bytes: usize = max_tool_arguments_bytes,
    provider_state_bytes: usize = max_provider_state_bytes,
};

pub const agent_stream_provider = stream_provider.Provider{
    .stream_fn = streamCompletion,
    .build_request_fn = buildRequestForProvider,
    .project_replay_fn = responses_protocol.selectReplayParts,
    // Codex sends its replies' encrypted reasoning back, and GPT-6 and later
    // keep it only after the exact messages it was written after.
    .binds_reasoning_fn = vercel_model_policy.bindsReasoningAnyForm,
    .from_openai_or_anthropic_fn = vercel_model_policy.fromOpenAIOrAnthropic,
    .provider_compaction_fn = providerCompaction,
    .holds_compaction_block_fn = holdsCompactionBlock,
};

/// fork(byok): Codex remote compaction V2 (byok
/// `src/core/gateway/responses_compaction.zig`). A compaction request is the
/// conversation's normal streamed request with one `compaction_trigger` item
/// appended last and the `remote_compaction_v2` beta feature; its reply ends
/// with one opaque `compaction` item, which later requests send back in
/// place of the turns it compacted.
pub const compaction_trigger_type = "compaction_trigger";
pub const compaction_beta_feature = "remote_compaction_v2";
pub const compaction_item_type = "compaction";

/// Every model the Codex catalog serves compacts remotely, as in byok.
pub fn providerCompaction(model: []const u8) ?model_capabilities.ProviderCompaction {
    _ = model;
    return .responses_trigger;
}

pub const CompactionReplyError = error{
    InvalidCompactionReply,
    MissingCompactionItem,
    MultipleCompactionItems,
    InvalidCompactionItem,
    CompactionTriggerInReply,
};

/// The reply's kept items are a compaction block: exactly one `compaction`
/// item, last, with non-empty `encrypted_content`, and no trigger.
pub fn validateCompactionReply(alloc: Allocator, parts_json: []const u8) (CompactionReplyError || Allocator.Error)!void {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, parts_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCompactionReply,
    };
    defer parsed.deinit();
    if (parsed.value != .array) return error.InvalidCompactionReply;
    const items = parsed.value.array.items;
    var found: ?usize = null;
    for (items, 0..) |item, index| {
        if (item != .object) return error.InvalidCompactionReply;
        const kind = item.object.get("type") orelse return error.InvalidCompactionReply;
        if (kind != .string) return error.InvalidCompactionReply;
        if (std.mem.eql(u8, kind.string, compaction_trigger_type)) return error.CompactionTriggerInReply;
        if (!std.mem.eql(u8, kind.string, compaction_item_type)) continue;
        if (found != null) return error.MultipleCompactionItems;
        found = index;
    }
    const index = found orelse return error.MissingCompactionItem;
    if (index + 1 != items.len) return error.InvalidCompactionItem;
    const content = items[index].object.get("encrypted_content") orelse return error.InvalidCompactionItem;
    if (content != .string or content.string.len == 0) return error.InvalidCompactionItem;
}

pub fn holdsCompactionBlock(alloc: Allocator, parts_json: []const u8) bool {
    validateCompactionReply(alloc, parts_json) catch |err| {
        debug_trace.logf("compaction", "codex compaction reply refused err={s} parts_bytes={d}", .{ @errorName(err), parts_json.len });
        return false;
    };
    return true;
}

fn validateModel(model: []const u8) !void {
    if (model.len == 0 or model.len > durable_model.max_bytes) return error.InvalidOpenAICodexModel;
    for (model) |byte| {
        if (byte <= 0x20 or byte == 0x7f) return error.InvalidOpenAICodexModel;
    }
}

/// The capabilities every Codex provider bundle declares, in the CLI and in
/// libfx. `buildRequest` never writes an output limit, so a resend that only
/// raises the limit would repeat the request. The Codex models catalog lists
/// every model the account can use, so it checks subagent overrides.
pub const bundle_capabilities: provider_set.Bundle.Capabilities = .{
    .sends_output_limit = false,
    .authoritative_model_catalog = true,
};

pub fn buildRequest(
    alloc: Allocator,
    request: stream_provider.RequestData,
) ![]u8 {
    try request.validatePrompt();
    try validateModel(request.model);
    const budget: image_attachments.CaptureBudget = if (request.budget) |value|
        .{ .deadline = value.deadline, .cancel_flag = value.cancel_flag }
    else
        .{};
    try budget.check();
    const projected = try types.projectProviderReplay(alloc, request.messages, .{ .provider = .codex, .model = request.model });
    defer if (projected) |messages| alloc.free(messages);
    if (projected != null) debug_trace.logf("gateway", "provider_replay_omitted provider=codex reason=source_mismatch", .{});

    var instructions: std.Io.Writer.Allocating = .init(alloc);
    defer instructions.deinit();
    for (request.instructions) |instruction| {
        const text = instruction.content.?;
        if (text.len == 0) continue;
        if (instructions.written().len > 0) try instructions.writer.writeAll("\n\n");
        try instructions.writer.writeAll(text);
    }
    if (instructions.written().len == 0) try instructions.writer.writeAll("You are a helpful assistant.");

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const writer = &out.writer;
    try writer.writeAll("{\"model\":");
    try text_utils.writeJsonCompact(request.model, writer);
    try writer.writeAll(",\"store\":false,\"stream\":true,\"input\":[");
    // The stable prompt leads `input`, so later requests share its bytes as a cached prefix.
    try writer.writeAll("{\"role\":\"developer\",\"content\":[{\"type\":\"input_text\",\"text\":");
    try text_utils.writeJsonCompact(instructions.written(), writer);
    try writer.writeAll("}]}");
    const developer_end = out.written().len;
    try writer.writeByte(',');
    const items_start = out.written().len;
    try writeResponsesInput(writer, std.heap.c_allocator, projected orelse request.messages, request.verified_images, budget, request.tools.advertisedFunction("web_search") != null);
    if (request.provider_options.compaction) |kind| {
        // fork(byok): remote compaction V2 asks with one trigger, the last
        // input item. A stored replay never writes one (`writeInput` refuses
        // the type), so it occurs once.
        if (kind != .responses_trigger) return error.UnsupportedOpenAICodexCompaction;
        if (out.written().len > items_start) try writer.writeByte(',');
        try writer.writeAll("{\"type\":\"" ++ compaction_trigger_type ++ "\"}");
    }
    // No message wrote an item, so drop the separator: JSON has no trailing comma.
    if (out.written().len == items_start) out.shrinkRetainingCapacity(developer_end);
    try writer.writeByte(']');

    // fork(byok): Codex calls `web_search` through its reserved `web.run`
    // namespace, which fx runs through `/alpha/search`.
    _ = try responses_protocol.writeTools(writer, alloc, request.tools, .{ .web_search = .codex_namespace });
    try writer.writeAll(",\"tool_choice\":");
    try text_utils.writeJsonCompact(request.tool_choice.label(), writer);
    try writer.writeAll(",\"parallel_tool_calls\":true,\"include\":[\"reasoning.encrypted_content\"]");
    // fork(byok): Codex keys its prompt cache by the session, as its own
    // client does.
    if (request.session_id) |session_id| if (session_id.len > 0) {
        try writer.writeAll(",\"prompt_cache_key\":");
        try text_utils.writeJsonCompact(session_id, writer);
    };
    // Codex exposes Fast mode as its priority service tier for supported
    // ChatGPT subscription models.
    if (request.provider_options.fast) try writer.writeAll(",\"service_tier\":\"priority\"");

    try writer.writeAll(",\"text\":{\"verbosity\":\"low\"");
    if (request.response_format) |format| {
        if (format.schema != .object) return error.InvalidStructuredResponseSchema;
        try writer.writeAll(",\"format\":{\"type\":\"json_schema\",\"name\":");
        try text_utils.writeJsonCompact(format.name, writer);
        try writer.writeAll(",\"description\":");
        try text_utils.writeJsonCompact(format.description, writer);
        try writer.writeAll(",\"schema\":");
        try text_utils.writeJsonCompact(format.schema, writer);
        try writer.writeAll(",\"strict\":true}");
    }
    try writer.writeByte('}');

    if (request.provider_options.reasoning) |effort| {
        const label = if (std.mem.eql(u8, effort.label(), "minimal")) "low" else effort.label();
        try writer.writeAll(",\"reasoning\":{\"effort\":");
        try text_utils.writeJsonCompact(label, writer);
        try writer.writeAll(",\"summary\":\"auto\"}");
    }
    // The ChatGPT Codex endpoint chooses the model's output limit and rejects
    // the public Responses API max_output_tokens parameter.
    try writer.writeByte('}');
    return out.toOwnedSlice();
}

fn buildRequestForProvider(
    _: ?*anyopaque,
    alloc: Allocator,
    request: stream_provider.RequestData,
) anyerror![]u8 {
    return buildRequest(alloc, request);
}

fn writeResponsesInput(
    writer: *std.Io.Writer,
    alloc: Allocator,
    messages: []const types.ChatMessage,
    images: ?[]const image_attachments.VerifiedSnapshot,
    budget: image_attachments.CaptureBudget,
    replay_web_namespace: bool,
) !void {
    return responses_protocol.writeInput(writer, alloc, messages, images, .{
        .tool_calls = max_tool_calls,
        .tool_identity_bytes = max_tool_identity_bytes,
        .tool_arguments_bytes = max_tool_arguments_bytes,
        .provider_state_bytes = max_provider_state_bytes,
        .replay_web_namespace = replay_web_namespace,
    }, budget) catch |err| switch (err) {
        error.ProviderStateTooLarge => error.OpenAICodexProviderStateTooLarge,
        error.InvalidProviderState => error.InvalidOpenAICodexProviderState,
        error.ToolCallLimitExceeded => error.OpenAICodexToolCallLimitExceeded,
        error.ToolArgumentsTooLarge => error.OpenAICodexToolArgumentsTooLarge,
        else => err,
    };
}

fn streamCompletion(
    _: ?*anyopaque,
    alloc: Allocator,
    request: stream_provider.ModelRequest,
) !stream_provider.Result {
    if (request.cancel_flag.load(.seq_cst)) return stream_provider.failResult(error.Cancelled);
    if (!acceptsCredential(request.credential)) {
        return stream_provider.failResult(error.CodexSubscriptionCredentialRequired);
    }
    try validateModel(request.model);
    const payload = request.prepared_request_body orelse
        try buildRequest(alloc, request.data());
    defer if (request.prepared_request_body == null) alloc.free(payload);
    var operation = PreparedStreamOperation{
        .alloc = alloc,
        .request = request,
        .payload = payload,
    };
    return (if (request.deadline) |deadline|
        gateway_client.runBoundedHttpOperation(
            stream_provider.Result,
            alloc,
            request.cancel_flag,
            deadline,
            &operation,
        )
    else
        operation.run()) catch |err| {
        if (request.cancel_flag.load(.seq_cst)) return stream_provider.failResult(error.Cancelled);
        request.attempt_evidence.network_failure = gateway_client.networkFailureEvidence(err, request.delivery.load());
        return err;
    };
}

const PreparedStreamOperation = struct {
    alloc: Allocator,
    request: stream_provider.ModelRequest,
    payload: []const u8,

    pub fn run(self: *@This()) !stream_provider.Result {
        return streamPrepared(self.alloc, self.request, self.payload);
    }
};

/// True for the credentials a Codex request may use: a ChatGPT subscription,
/// or a host that authorizes the request itself.
pub fn acceptsCredential(lease: stream_provider.CredentialLease) bool {
    const source = lease.credentialSource() orelse return false;
    return source == .chatgpt_subscription or source == .host_managed;
}

pub const EndpointError = Allocator.Error || error{ InvalidE2EOpenAICodexEndpoint, InvalidCodexBaseUrl };

/// The Responses endpoint: a loopback test endpoint from the environment,
/// else `FX_CODEX_BASE_URL`'s, else chatgpt.com's. The caller owns it.
pub fn responsesEndpointAlloc(alloc: Allocator) EndpointError![]u8 {
    if (io_mod.getenv(e2e_endpoint_env)) |override| {
        if (!gateway_client.isLoopbackHttpUrl(override)) return error.InvalidE2EOpenAICodexEndpoint;
        return alloc.dupe(u8, override);
    }
    return codexEndpointAlloc(alloc, "/responses") orelse alloc.dupe(u8, endpoint);
}

/// fork(byok): `FX_CODEX_BASE_URL` as the endpoint at `suffix` (such as
/// `/responses` or `/alpha/search`), or null when it is unset. A base that
/// already names one of Codex's endpoints is cut back to its root first.
pub fn codexEndpointAlloc(alloc: Allocator, suffix: []const u8) ?EndpointError![]u8 {
    const base = io_mod.getenv(base_url_env) orelse return null;
    return codexEndpointFromBaseAlloc(alloc, base, suffix);
}

pub fn codexEndpointFromBaseAlloc(alloc: Allocator, base: []const u8, suffix: []const u8) EndpointError![]u8 {
    if (!validBaseUrl(base)) return error.InvalidCodexBaseUrl;
    var root = std.mem.trimEnd(u8, base, "/");
    for ([_][]const u8{ "/responses/compact", "/responses", "/alpha/search" }) |known| {
        if (std.mem.endsWith(u8, root, known)) {
            root = std.mem.trimEnd(u8, root[0 .. root.len - known.len], "/");
            break;
        }
    }
    return std.mem.concat(alloc, u8, &.{ root, suffix });
}

/// https anywhere, or http with a port on loopback; no user info, query or
/// fragment (byok `provider_route.validateBaseUrl`).
fn validBaseUrl(base: []const u8) bool {
    if (base.len == 0) return false;
    for (base) |byte| if (std.ascii.isWhitespace(byte) or std.ascii.isControl(byte)) return false;
    const uri = std.Uri.parse(base) catch return false;
    if (uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return false;
    const host_component = uri.host orelse return false;
    var host_buffer: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = host_component.toRaw(&host_buffer) catch return false;
    if (host.len == 0) return false;
    if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) return true;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") or uri.port == null) return false;
    return std.mem.eql(u8, host, "127.0.0.1") or std.ascii.eqlIgnoreCase(host, "localhost") or
        std.mem.eql(u8, host, "[::1]") or std.mem.eql(u8, host, "::1");
}

pub const max_extra_headers = 9;

/// What the Codex headers carry beside the fixed ones. Borrowed.
pub const HeaderOptions = struct {
    account_id: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    /// fork(byok): the account is a FedRAMP account.
    fedramp: bool = false,
    /// fork(byok): `x-codex-beta-features`, such as `remote_compaction_v2`.
    beta_features: ?[]const u8 = null,
};

/// Writes the Codex headers other than authorization and content type into
/// `buf` and returns the used prefix. Values are borrowed from the arguments.
pub fn extraHeaders(
    buf: *[max_extra_headers]std.http.Header,
    options: HeaderOptions,
) []std.http.Header {
    var count: usize = 0;
    if (options.account_id) |value| {
        buf[count] = .{ .name = "chatgpt-account-id", .value = value };
        count += 1;
    }
    if (options.fedramp) {
        buf[count] = .{ .name = "X-OpenAI-Fedramp", .value = "true" };
        count += 1;
    }
    buf[count] = .{ .name = "originator", .value = "fx" };
    count += 1;
    buf[count] = .{ .name = "OpenAI-Beta", .value = "responses=experimental" };
    count += 1;
    buf[count] = .{ .name = "accept", .value = "text/event-stream" };
    count += 1;
    if (options.beta_features) |value| if (value.len > 0) {
        buf[count] = .{ .name = "x-codex-beta-features", .value = value };
        count += 1;
    };
    if (options.session_id) |value| if (value.len > 0) {
        buf[count] = .{ .name = "session-id", .value = value };
        count += 1;
        // fork(byok): Codex's own client names the thread by the session.
        buf[count] = .{ .name = "thread-id", .value = value };
        count += 1;
        buf[count] = .{ .name = "x-client-request-id", .value = value };
        count += 1;
    };
    return buf[0..count];
}

/// fork(byok): the beta features a request with these options needs.
pub fn betaFeatures(options: model_capabilities.ResolvedProviderOptions) ?[]const u8 {
    const kind = options.compaction orelse return null;
    return if (kind == .responses_trigger) compaction_beta_feature else null;
}

pub const RequestAuthHeaders = struct {
    authorization: ?[]u8 = null,
    account_id: ?[]u8 = null,
    /// fork(byok): the token's account is a FedRAMP account.
    fedramp: bool = false,

    pub fn deinit(self: *RequestAuthHeaders, alloc: Allocator) void {
        if (self.authorization) |value| secret.zeroAndFree(alloc, value);
        if (self.account_id) |value| alloc.free(value);
        self.* = .{};
    }
};

/// Authorization for a direct ChatGPT credential; empty for a host-managed one,
/// whose host adds its own. The caller owns the result.
pub fn requestAuthHeaders(alloc: Allocator, auth: stream_provider.CredentialLease) !RequestAuthHeaders {
    return switch (auth) {
        .host_managed => .{},
        .direct => |direct| blk: {
            const authorization = try secret.allocPrint(alloc, "Bearer {s}", .{direct.secret_bytes});
            errdefer secret.zeroAndFree(alloc, authorization);
            const account_id = if (direct.account_id) |account|
                try alloc.dupe(u8, account)
            else
                try chatgpt_oauth.extractAccountId(alloc, direct.secret_bytes);
            errdefer alloc.free(account_id);
            if (!types.validCredentialAccountId(account_id)) {
                return error.InvalidChatGptSubscriptionAccount;
            }
            break :blk .{
                .authorization = authorization,
                .account_id = account_id,
                .fedramp = chatgpt_oauth.accountIsFedramp(alloc, direct.secret_bytes),
            };
        },
    };
}

pub fn streamPrepared(
    alloc: Allocator,
    request: stream_provider.ModelRequest,
    payload: []const u8,
) !stream_provider.Result {
    if (request.cancel_flag.load(.seq_cst)) return stream_provider.failResult(error.Cancelled);
    var auth_headers = try requestAuthHeaders(alloc, request.credential);
    defer auth_headers.deinit(alloc);
    const request_endpoint = responsesEndpointAlloc(alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return stream_provider.failResult(err),
    };
    defer alloc.free(request_endpoint);
    const uri = try std.Uri.parse(request_endpoint);

    var extra_headers_buf: [max_extra_headers]std.http.Header = undefined;
    const extra_headers = extraHeaders(&extra_headers_buf, .{
        .account_id = auth_headers.account_id,
        .session_id = request.session_id,
        .fedramp = auth_headers.fedramp,
        .beta_features = betaFeatures(request.provider_options),
    });

    const connect_deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{
        .clock = .awake,
        .raw = .fromMilliseconds(connect_timeout_ms),
    });
    try request.admission.admit();
    var opened = try gateway_client.openBoundedPost(request.cancel_flag, connect_deadline, .{
        .uri = uri,
        .authorization = auth_headers.authorization,
        .extra_headers = extra_headers,
    });
    defer opened.deinit();
    const http_request = &opened.request;
    var watch: gateway_client.ConnectionWatch = .init(.{
        .patient = true,
        .stall_timeout_ms = gateway_client.ConnectionWatch.bodyStallTimeoutMs(request.deadline),
    });
    defer watch.stop();
    if (http_request.connection) |connection|
        try watch.start(request.cancel_flag, null, connection.stream_writer.stream);
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;

    http_request.transfer_encoding = .{ .content_length = payload.len };
    var send_buffer: [8192]u8 = undefined;
    request.delivery.markPossiblySent();
    var body_writer = try http_request.sendBodyUnflushed(&send_buffer);
    try body_writer.writer.writeAll(payload);
    try body_writer.end();
    if (http_request.connection) |connection| try connection.flush();
    if (request.cancel_flag.load(.seq_cst)) return error.Cancelled;

    if (watch.armHead()) |err| return err;
    var response = http_request.receiveHead(&.{}) catch |err| return watch.failure(err);
    if (watch.commitHead()) |err| return err;
    if (response.head.status != .ok) {
        // Read before the body, whose reads reuse the buffer the head's
        // header bytes live in.
        const retry_after = gateway_client.retryAfterSeconds(response.head);
        var transfer: [16 * 1024]u8 = undefined;
        defer std.crypto.secureZero(u8, &transfer);
        const reader = response.reader(&transfer);
        const body = secret.allocRemaining(alloc, reader, .limited(max_error_body_bytes)) catch |err| switch (err) {
            error.StreamTooLong => try alloc.dupe(u8, "OpenAI Codex error response exceeded the local limit"),
            else => return err,
        };
        const kind = gateway_client.httpFailureKind(alloc, .fromHttpStatus(response.head.status), body);
        return .{
            .failed = .{
                .kind = kind,
                .http_status = response.head.status,
                // The body can quote the token this request sent, and the detail
                // reaches the transcript and the trace.
                .detail = try chat_completions_protocol.redactOwnedErrorBody(alloc, body, request.credential.secret()),
                .retry_after_seconds = retry_after,
                .ownership = .owned,
            },
        };
    }

    // Its frames, an error event's too, can quote the token.
    var transfer_buffer: [transfer_buffer_bytes]u8 = undefined;
    defer std.crypto.secureZero(u8, &transfer_buffer);
    var result = completeFromStream(alloc, request, response.reader(&transfer_buffer), watch.progress()) catch |err| return watch.failure(err);
    if (watch.finish()) |err| {
        result.deinit(alloc);
        return err;
    }
    return result;
}

/// Parses one successful Codex event stream into a completion with its
/// subscription usage. The result owns the completion.
pub fn completeFromStream(
    alloc: Allocator,
    request: stream_provider.ModelRequest,
    reader: *std.Io.Reader,
    progress: ?sse_stream.Progress,
) !stream_provider.Result {
    var events = request.events;
    var key_slot: [1][]const u8 = undefined;
    var completion = try consumeSse(
        alloc,
        reader,
        &events,
        stream_provider.EventSink.onContentChunk,
        stream_provider.EventSink.onToolStart,
        stream_provider.EventSink.onReasoningChunk,
        stream_provider.EventSink.onReasoningStart,
        stream_provider.EventSink.onToolInputChunk,
        request.cancel_flag,
        request.content_capture_limit,
        .{},
        progress,
        .{ .messages = request.messages, .current_turn_messages = request.current_turn_messages },
        chat_completions_protocol.secretList(&key_slot, request.credential.secret()),
    );
    errdefer {
        var owned = stream_provider.Result{ .completed = .{
            .completion = completion,
            .ownership = .owned,
        } };
        owned.deinit(alloc);
    }
    // An error event can quote the token this request sent, as an error body can.
    try chat_completions_protocol.redactCompletionFailureDetail(alloc, &completion, request.credential.secret());
    return .{ .completed = .{
        .completion = completion,
        .ownership = .owned,
    } };
}

fn consumeSse(
    alloc: Allocator,
    reader: *std.Io.Reader,
    callback_ctx: *anyopaque,
    on_content_chunk: stream_provider.StreamCallback,
    on_tool_start: ?stream_provider.ToolStartCallback,
    on_reasoning_chunk: ?stream_provider.StreamCallback,
    on_reasoning_start: ?stream_provider.ReasoningStartCallback,
    on_tool_input_chunk: ?stream_provider.StreamCallback,
    cancel_flag: *std.atomic.Value(bool),
    content_capture_limit: ?usize,
    limits: CodexLimits,
    progress: ?sse_stream.Progress,
    conversation: tool_call_ids.Conversation,
    /// The token the request sent, which the failure detail masks.
    secrets: []const []const u8,
) !types.ModelCompletion {
    var reducer = try responses_protocol.Reducer.init(alloc, conversation);
    defer reducer.deinit(alloc);
    reducer.secrets = secrets;
    var sse: sse_stream.Reader = .{ .max_event_bytes = max_sse_line_bytes, .progress = progress };
    defer sse.deinit(alloc);
    const callbacks = responses_protocol.StreamCallbacks{
        .context = callback_ctx,
        .on_content = on_content_chunk,
        .on_tool_start = on_tool_start,
        .on_reasoning = on_reasoning_chunk,
        .on_reasoning_start = on_reasoning_start,
        .on_tool_input = on_tool_input_chunk,
    };
    const stream_limits = responses_protocol.StreamLimits{
        .aggregate_bytes = limits.aggregate_bytes,
        .events = limits.events,
        .tool_calls = limits.tool_calls,
        .tool_identity_bytes = limits.tool_identity_bytes,
        .tool_arguments_bytes = limits.tool_arguments_bytes,
        .provider_state_bytes = limits.provider_state_bytes,
    };
    while (sse.next(alloc, reader, cancel_flag) catch |err| return mapReducerError(err)) |json_text| {
        if (std.mem.eql(u8, json_text, "[DONE]")) break;
        if (reducer.applyJson(
            alloc,
            json_text,
            callbacks,
            cancel_flag,
            content_capture_limit,
            stream_limits,
        ) catch |err| return mapReducerError(err)) break;
    }
    return reducer.finish(alloc, cancel_flag, stream_limits) catch |err|
        return mapReducerError(err);
}

fn mapReducerError(err: anyerror) anyerror {
    return switch (err) {
        error.EventTooLarge => error.OpenAICodexSseEventTooLarge,
        error.InvalidEvent => error.InvalidOpenAICodexSseEvent,
        error.MalformedEvent => error.MalformedOpenAICodexSseEvent,
        error.StreamIncomplete => error.OpenAICodexStreamIncomplete,
        error.ToolCallLimitExceeded => error.OpenAICodexToolCallLimitExceeded,
        error.ToolArgumentsTooLarge => error.OpenAICodexToolArgumentsTooLarge,
        error.ResourceLimitExceeded => error.OpenAICodexResourceLimitExceeded,
        else => err,
    };
}

test "OpenAI Codex replies bind their reasoning from GPT-6 on, and Codex writes a remote compaction block for every model" {
    try std.testing.expect(agent_stream_provider.bindsReasoning("gpt-6.1-sol"));
    try std.testing.expect(!agent_stream_provider.bindsReasoning("gpt-5.4-mini"));
    // fork(byok): remote compaction V2 for every Codex model.
    for ([_][]const u8{ "gpt-6.1-sol", "gpt-5.4-mini", "gpt-5.3-codex" }) |model| {
        try std.testing.expectEqual(@as(?model_capabilities.ProviderCompaction, .responses_trigger), agent_stream_provider.providerCompaction(model));
    }
}

test "every model Codex sign-in serves is OpenAI's" {
    for ([_][]const u8{ "gpt-6.1-sol", "gpt-5.4-mini", "gpt-5.3-codex", "codex-mini-latest" }) |model| {
        errdefer std.debug.print("failed case: {s}\n", .{model});
        try std.testing.expect(agent_stream_provider.fromOpenAIOrAnthropic(model));
    }
}

test "OpenAI Codex request uses Responses input and converts AI SDK tool schemas" {
    const read_file_schema = model_tool_schema.FunctionSchema{
        .name = "read_file",
        .description = "Read",
        .input_schema = .{},
    };
    const instructions = [_]types.ChatMessage{.{ .role = .system, .content = "Be concise." }};
    const messages = [_]types.ChatMessage{
        .{ .role = .user, .content = "Read it." },
        .{
            .role = .assistant,
            .tool_calls = &.{.{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"README.md\"}" }},
            .provider_replay = .{ .source = .{ .provider = .codex, .model = "gpt-5.4" }, .parts_json = "[{\"id\":\"rs_1\",\"type\":\"reasoning\",\"encrypted_content\":\"opaque\"}]" },
        },
        .{ .role = .tool, .tool_call_id = "call_1", .tool_name = "read_file", .content = "contents" },
    };
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.4",
        .instructions = &instructions,
        .messages = &messages,
        .tools = .{ .additional_functions = &.{read_file_schema} },
        .tool_choice = .auto,
        .provider_options = .{ .reasoning = types.ReasoningEffort.literal("high"), .fast = true },
    });
    defer std.testing.allocator.free(body);

    try std.testing.expect(std.mem.find(u8, body, "\"model\":\"gpt-5.4\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"input\":[{\"role\":\"developer\",\"content\":[{\"type\":\"input_text\",\"text\":\"Be concise.\"}]},") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"type\":\"function_call_output\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"encrypted_content\":\"opaque\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"parameters\":{\"type\":\"object\",\"properties\":{}}") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"reasoning\":{\"effort\":\"high\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"service_tier\":\"priority\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"max_output_tokens\"") == null);
}

test "OpenAI Codex sends the instructions as one developer item first in input" {
    const instructions = [_]types.ChatMessage{
        .{ .role = .system, .content = "Be concise." },
        .{ .role = .system, .content = "Use tools." },
    };
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .instructions = &instructions,
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), input.len);
    try std.testing.expectEqualStrings("developer", input[0].object.get("role").?.string);
    const part = input[0].object.get("content").?.array.items[0].object;
    try std.testing.expectEqualStrings("input_text", part.get("type").?.string);
    try std.testing.expectEqualStrings("Be concise.\n\nUse tools.", part.get("text").?.string);
    try std.testing.expectEqualStrings("user", input[1].object.get("role").?.string);
    try std.testing.expect(parsed.value.object.get("instructions") == null);
}

test "OpenAI Codex sends the default developer item when no instruction text is set" {
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), input.len);
    try std.testing.expectEqualStrings("developer", input[0].object.get("role").?.string);
    const part = input[0].object.get("content").?.array.items[0].object;
    try std.testing.expectEqualStrings("You are a helpful assistant.", part.get("text").?.string);
    try std.testing.expect(parsed.value.object.get("instructions") == null);
}

test "OpenAI Codex sends only the developer item when a request has no messages" {
    const instructions = [_]types.ChatMessage{.{ .role = .system, .content = "Be concise." }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .instructions = &instructions,
        .messages = &.{},
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), input.len);
    try std.testing.expectEqualStrings("developer", input[0].object.get("role").?.string);
    const part = input[0].object.get("content").?.array.items[0].object;
    try std.testing.expectEqualStrings("Be concise.", part.get("text").?.string);
    try std.testing.expect(parsed.value.object.get("instructions") == null);
}

test "OpenAI Codex keeps the body valid when no message writes an input item" {
    const messages = [_]types.ChatMessage{.{ .role = .assistant }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), input.len);
    try std.testing.expectEqualStrings("developer", input[0].object.get("role").?.string);
}

test "OpenAI Codex keeps the developer item byte-identical across turns of a session" {
    const instructions = [_]types.ChatMessage{.{ .role = .system, .content = "Be concise." }};
    const first_turn = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
    const later_turn = [_]types.ChatMessage{
        .{ .role = .user, .content = "Hello." },
        .{ .role = .assistant, .content = "Hi." },
        .{ .role = .user, .content = "More." },
    };
    const first = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .instructions = &instructions,
        .messages = &first_turn,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(first);
    const later = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .instructions = &instructions,
        .messages = &later_turn,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(later);

    const developer_first = "\"input\":[{\"role\":\"developer\",\"content\":[{\"type\":\"input_text\",\"text\":\"Be concise.\"}]},";
    try std.testing.expect(std.mem.find(u8, first, developer_first) != null);
    try std.testing.expect(std.mem.find(u8, later, developer_first) != null);
}

fn makeSizedProviderState(alloc: Allocator, size: usize) ![]u8 {
    const prefix = "[{\"type\":\"reasoning\",\"encrypted_content\":\"";
    const suffix = "\"}]";
    if (size < prefix.len + suffix.len) return error.TestProviderStateSizeTooSmall;
    const state = try alloc.alloc(u8, size);
    @memcpy(state[0..prefix.len], prefix);
    @memset(state[prefix.len .. size - suffix.len], 'x');
    @memcpy(state[size - suffix.len ..], suffix);
    return state;
}

fn makeSizedToolArguments(alloc: Allocator, size: usize) ![]u8 {
    const prefix = "{\"value\":\"";
    const suffix = "\"}";
    if (size < prefix.len + suffix.len) return error.TestToolArgumentsSizeTooSmall;
    const arguments = try alloc.alloc(u8, size);
    @memcpy(arguments[0..prefix.len], prefix);
    @memset(arguments[prefix.len .. size - suffix.len], 'x');
    @memcpy(arguments[size - suffix.len ..], suffix);
    return arguments;
}

fn buildOpenAICodexReplay(messages: []const types.ChatMessage) ![]u8 {
    return buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = messages,
        .tool_choice = .none,
        .provider_options = .{},
    });
}

fn expectOpenAICodexReplaySuccess(messages: []const types.ChatMessage) !void {
    const body = try buildOpenAICodexReplay(messages);
    std.testing.allocator.free(body);
}

fn expectOpenAICodexReplayError(expected: anyerror, messages: []const types.ChatMessage) !void {
    const result = buildOpenAICodexReplay(messages);
    if (result) |body| {
        std.testing.allocator.free(body);
        return error.TestExpectedOpenAICodexReplayError;
    } else |err| {
        try std.testing.expectEqual(expected, err);
    }
}

test "OpenAI Codex replay provider state accepts the limit and rejects one byte beyond" {
    {
        const provider_state = try makeSizedProviderState(std.testing.allocator, max_provider_state_bytes);
        defer std.testing.allocator.free(provider_state);
        const messages = [_]types.ChatMessage{.{
            .role = .assistant,
            .provider_replay = .{ .source = .{ .provider = .codex, .model = "gpt-5.6-sol" }, .parts_json = provider_state },
        }};
        try expectOpenAICodexReplaySuccess(&messages);
    }
    {
        const provider_state = try makeSizedProviderState(std.testing.allocator, max_provider_state_bytes + 1);
        defer std.testing.allocator.free(provider_state);
        const messages = [_]types.ChatMessage{.{
            .role = .assistant,
            .provider_replay = .{ .source = .{ .provider = .codex, .model = "gpt-5.6-sol" }, .parts_json = provider_state },
        }};
        try expectOpenAICodexReplayError(error.OpenAICodexProviderStateTooLarge, &messages);
    }
}

test "OpenAI Codex replay tool count accepts the limit and rejects one call beyond" {
    var calls: [max_tool_calls + 1]types.ToolCall = undefined;
    for (&calls) |*call| call.* = .{ .id = "call", .name = "read_file", .arguments_json = "{}" };
    var message: types.ChatMessage = .{ .role = .assistant, .tool_calls = calls[0..max_tool_calls] };
    try expectOpenAICodexReplaySuccess(&.{message});
    message.tool_calls = &calls;
    try expectOpenAICodexReplayError(error.OpenAICodexToolCallLimitExceeded, &.{message});
}

test "OpenAI Codex replay tool identities accept the limit and reject one byte beyond" {
    const identity = try std.testing.allocator.alloc(u8, max_tool_identity_bytes + 1);
    defer std.testing.allocator.free(identity);
    @memset(identity, 'i');
    var call: types.ToolCall = .{ .id = identity[0..max_tool_identity_bytes], .name = "read", .arguments_json = "{}" };
    var message: types.ChatMessage = .{ .role = .assistant, .tool_calls = &.{call} };
    try expectOpenAICodexReplaySuccess(&.{message});
    call.id = identity;
    message.tool_calls = &.{call};
    try expectOpenAICodexReplayError(error.OpenAICodexToolCallLimitExceeded, &.{message});

    call = .{ .id = "call", .name = identity[0..max_tool_identity_bytes], .arguments_json = "{}" };
    message.tool_calls = &.{call};
    try expectOpenAICodexReplaySuccess(&.{message});
    call.name = identity;
    message.tool_calls = &.{call};
    try expectOpenAICodexReplayError(error.OpenAICodexToolCallLimitExceeded, &.{message});
}

test "OpenAI Codex replay tool arguments accept the limit and reject one byte beyond" {
    {
        const arguments = try makeSizedToolArguments(std.testing.allocator, max_tool_arguments_bytes);
        defer std.testing.allocator.free(arguments);
        const calls = [_]types.ToolCall{.{ .id = "call", .name = "read", .arguments_json = arguments }};
        const messages = [_]types.ChatMessage{.{ .role = .assistant, .tool_calls = &calls }};
        try expectOpenAICodexReplaySuccess(&messages);
    }
    {
        const arguments = try makeSizedToolArguments(std.testing.allocator, max_tool_arguments_bytes + 1);
        defer std.testing.allocator.free(arguments);
        const calls = [_]types.ToolCall{.{ .id = "call", .name = "read", .arguments_json = arguments }};
        const messages = [_]types.ChatMessage{.{ .role = .assistant, .tool_calls = &calls }};
        try expectOpenAICodexReplayError(error.OpenAICodexToolArgumentsTooLarge, &messages);
    }
}

test "fork(byok): OpenAI Codex sends web_search as its web.run namespace and replays it there" {
    const schemas = [_]model_tool_schema.FunctionSchema{
        .{ .name = "web_search", .description = "Search", .input_schema = .{} },
        .{ .name = "read_file", .description = "Read", .input_schema = .{} },
    };
    const names = [_][]const u8{ "web_search", "read_file" };
    const messages = [_]types.ChatMessage{
        .{ .role = .user, .content = "Find current Zig news." },
        .{ .role = .assistant, .tool_calls = &.{.{ .id = "call_web", .name = "web_search", .arguments_json = "{\"query\":\"zig\"}" }} },
        .{ .role = .tool, .tool_call_id = "call_web", .tool_name = "web_search", .content = "results" },
    };
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = &messages,
        .tools = .{ .advertised_names = &names, .advertised_functions = &schemas },
        .tool_choice = .auto,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);
    try std.testing.expect(std.mem.find(u8, body, "{\"type\":\"namespace\",\"name\":\"web\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"name\":\"web_search\"") == null);
    try std.testing.expect(std.mem.find(u8, body, "\"name\":\"read_file\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"type\":\"function_call\",\"call_id\":\"call_web\",\"namespace\":\"web\",\"name\":\"run\"") != null);
    try std.testing.expect(std.mem.find(u8, body, "\"type\":\"function_call_output\",\"call_id\":\"call_web\",\"namespace\":\"web\",\"name\":\"run\"") != null);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{});
    parsed.deinit();
}

test "OpenAI Codex standard requests omit the priority service tier" {
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
    });
    defer std.testing.allocator.free(body);

    try std.testing.expect(std.mem.find(u8, body, "\"service_tier\"") == null);
}

test "OpenAI Codex serializes each verified image directly once" {
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Describe it." }};
    const images = [_]image_attachments.VerifiedSnapshot{.{
        .bytes = @constCast(&[_]u8{ 1, 2, 3, 4 }),
        .media_type = "image/png",
    }};
    const body = try buildRequest(std.testing.allocator, .{
        .model = "gpt-5.6-sol",
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
        .verified_images = &images,
    });
    defer std.testing.allocator.free(body);

    const marker = "\"type\":\"input_image\"";
    const first = std.mem.find(u8, body, marker) orelse return error.TestExpectedImage;
    try std.testing.expect(std.mem.findPos(u8, body, first + marker.len, marker) == null);
    try std.testing.expect(std.mem.find(u8, body, "data:image/png;base64,AQIDBA==") != null);
}

test "OpenAI Codex rejects a wrong-origin credential before network I/O" {
    var cancelled = std.atomic.Value(bool).init(false);
    var delivery = stream_provider.DeliveryCertainty.init();
    var evidence: stream_provider.AttemptEvidence = .{};
    var callback_context: u8 = 0;
    try std.testing.expectError(
        error.CodexSubscriptionCredentialRequired,
        agent_stream_provider.stream(std.testing.allocator, .{
            .credential = .{ .direct = .{ .secret_bytes = "gateway-key", .source = .ai_gateway_api_key } },
            .model = "gpt-5.6-sol",
            .retry_count = 1,
            .messages = &.{},
            .tool_choice = .none,
            .provider_options = .{},
            .trace_ctx = .{},
            .content_capture_limit = null,
            .delivery = &delivery,
            .attempt_evidence = &evidence,
            .events = .{ .context = &callback_context, .emit_fn = struct {
                fn ignore(_: *anyopaque, _: stream_provider.Event) void {}
            }.ignore },
            .cancel_flag = &cancelled,
        }),
    );
    try std.testing.expectEqual(stream_provider.DeliveryCertainty.State.definitely_unsent, delivery.load());
}

test "OpenAI Codex wipes the error body it reads and parses, over the limit too" {
    const raw_answer_testing = @import("raw_answer_testing.zig");
    const testing_allocator = @import("../core/shared/testing_allocator.zig");
    const alloc = std.testing.allocator;
    for ([_]usize{ 16 * 1024, max_error_body_bytes }) |pad| {
        errdefer std.debug.print("failed case: {d}\n", .{pad});
        // The mark stands for what a body can quote. It is not the token: the
        // token's Bearer header is built elsewhere.
        const body = try raw_answer_testing.echoingErrorBody(alloc, "SECRET_MARK", pad);
        defer alloc.free(body);
        const answer = try raw_answer_testing.httpAnswer(alloc, "429 Too Many Requests", body);
        defer alloc.free(answer);
        var server = try raw_answer_testing.AnswerServer.start(alloc, answer);
        const url = try server.url(alloc, "/responses");
        defer alloc.free(url);
        const environment = try raw_answer_testing.Env.install(alloc, &.{.{ e2e_endpoint_env, url }});
        defer environment.deinit();

        var scan: testing_allocator.ReleaseScan = .{ .needle = "SECRET_MARK" };
        var cancelled = std.atomic.Value(bool).init(false);
        var delivery = stream_provider.DeliveryCertainty.init();
        var evidence: stream_provider.AttemptEvidence = .{};
        var callback_context: u8 = 0;
        const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
        const streamed = agent_stream_provider.stream(scan.allocator(), .{
            .credential = .{ .direct = .{ .secret_bytes = "codex-test-token", .source = .chatgpt_subscription, .account_id = "acct_codex_test" } },
            .model = "gpt-5.6-sol",
            .retry_count = 1,
            .messages = &messages,
            .tool_choice = .none,
            .provider_options = .{},
            .trace_ctx = .{},
            .content_capture_limit = null,
            .delivery = &delivery,
            .attempt_evidence = &evidence,
            .events = .{ .context = &callback_context, .emit_fn = struct {
                fn ignore(_: *anyopaque, _: stream_provider.Event) void {}
            }.ignore },
            .admission = .{ .context = &callback_context, .admit_fn = struct {
                fn admit(_: *anyopaque) anyerror!void {}
            }.admit },
            .cancel_flag = &cancelled,
        });
        if (streamed) |_| try server.finish() else |_| server.abandon();
        var result = try streamed;
        try std.testing.expectEqual(stream_provider.FailureKind.rate_limited, result.failed.kind);
        // The detail is the caller's, past this adapter, so it goes back
        // around the scan.
        result.deinit(std.testing.allocator);
        try scan.expectWiped();
    }
}

test "OpenAI Codex masks the token that a reply's error event quotes" {
    const raw_answer_testing = @import("raw_answer_testing.zig");
    const testing_allocator = @import("../core/shared/testing_allocator.zig");
    const alloc = std.testing.allocator;
    for (responses_protocol.test_quoting_failures) |event| {
        errdefer std.debug.print("failed case: {s}\n", .{event});
        const wire = try alloc.print("data: {s}\n\n", .{event});
        defer alloc.free(wire);
        const answer = try raw_answer_testing.httpAnswer(alloc, "200 OK", wire);
        defer alloc.free(answer);
        var server = try raw_answer_testing.AnswerServer.start(alloc, answer);
        const url = try server.url(alloc, "/responses");
        defer alloc.free(url);
        const environment = try raw_answer_testing.Env.install(alloc, &.{.{ e2e_endpoint_env, url }});
        defer environment.deinit();

        // The scan looks for the unmasked detail, not the bare token, whose
        // Bearer header is built elsewhere.
        var scan: testing_allocator.ReleaseScan = .{ .needle = "refused SECRET_MARK" };
        var cancelled = std.atomic.Value(bool).init(false);
        var delivery = stream_provider.DeliveryCertainty.init();
        var evidence: stream_provider.AttemptEvidence = .{};
        var callback_context: u8 = 0;
        const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
        const streamed = agent_stream_provider.stream(scan.allocator(), .{
            .credential = .{ .direct = .{ .secret_bytes = "SECRET_MARK", .source = .chatgpt_subscription, .account_id = "acct_codex_test" } },
            .model = "gpt-5.6-sol",
            .retry_count = 1,
            .messages = &messages,
            .tool_choice = .none,
            .provider_options = .{},
            .trace_ctx = .{},
            .content_capture_limit = null,
            .delivery = &delivery,
            .attempt_evidence = &evidence,
            .events = .{ .context = &callback_context, .emit_fn = struct {
                fn ignore(_: *anyopaque, _: stream_provider.Event) void {}
            }.ignore },
            .admission = .{ .context = &callback_context, .admit_fn = struct {
                fn admit(_: *anyopaque) anyerror!void {}
            }.admit },
            .cancel_flag = &cancelled,
        });
        if (streamed) |_| try server.finish() else |_| server.abandon();
        var result = try streamed;
        const completion = result.completed.completion;
        const detail = completion.provider_failure_detail orelse "";
        const finished_failed = completion.finish_reason.? == .provider_error;
        const masked = std.mem.find(u8, detail, "refused") != null and std.mem.find(u8, detail, "SECRET_MARK") == null;
        result.deinit(scan.allocator());
        try std.testing.expect(finished_failed);
        try std.testing.expect(masked);
        try scan.expectWiped();
    }
}

/// The failure detail a Codex reply of `wire` hands out to a request that
/// sent `token`. The caller frees it.
fn testCodexDetail(alloc: Allocator, wire: []const u8, token: []const u8) ![]u8 {
    const raw_answer_testing = @import("raw_answer_testing.zig");
    const answer = try raw_answer_testing.httpAnswer(alloc, "200 OK", wire);
    defer alloc.free(answer);
    var server = try raw_answer_testing.AnswerServer.start(alloc, answer);
    const url = try server.url(alloc, "/responses");
    defer alloc.free(url);
    const environment = try raw_answer_testing.Env.install(alloc, &.{.{ e2e_endpoint_env, url }});
    defer environment.deinit();
    var cancelled = std.atomic.Value(bool).init(false);
    var delivery = stream_provider.DeliveryCertainty.init();
    var evidence: stream_provider.AttemptEvidence = .{};
    var callback_context: u8 = 0;
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "Hello." }};
    const streamed = agent_stream_provider.stream(alloc, .{
        .credential = .{ .direct = .{ .secret_bytes = token, .source = .chatgpt_subscription, .account_id = "acct_codex_test" } },
        .model = "gpt-5.6-sol",
        .retry_count = 1,
        .messages = &messages,
        .tool_choice = .none,
        .provider_options = .{},
        .trace_ctx = .{},
        .content_capture_limit = null,
        .delivery = &delivery,
        .attempt_evidence = &evidence,
        .events = .{ .context = &callback_context, .emit_fn = struct {
            fn ignore(_: *anyopaque, _: stream_provider.Event) void {}
        }.ignore },
        .admission = .{ .context = &callback_context, .admit_fn = struct {
            fn admit(_: *anyopaque) anyerror!void {}
        }.admit },
        .cancel_flag = &cancelled,
    });
    if (streamed) |_| try server.finish() else |_| server.abandon();
    var result = try streamed;
    defer result.deinit(alloc);
    return alloc.dupe(u8, result.completed.completion.provider_failure_detail.?);
}

test "OpenAI Codex shows none of the bytes of a token that the detail's cut splits" {
    const raw_answer_testing = @import("raw_answer_testing.zig");
    const alloc = std.testing.allocator;
    const token = "SECRET_MARK_0123456789";
    const stars: [token.len]u8 = @splat('*');
    // The detail keeps its first 253 bytes and marks the cut with "...".
    const cut = types.ModelFailureDiagnostic.max_bytes - "...".len;
    for ([_]bool{ false, true }) |escaped| for ([_]usize{ 1, 9, token.len - 1 }) |before_cut| {
        const wire = try raw_answer_testing.responsesErrorQuotingAt(alloc, token, cut - before_cut - "invalid_api_key: ".len, escaped, 400);
        defer alloc.free(wire);
        const detail = try testCodexDetail(alloc, wire, token);
        defer alloc.free(detail);
        try std.testing.expectEqual(types.ModelFailureDiagnostic.max_bytes, detail.len);
        try std.testing.expect(std.mem.endsWith(u8, detail, "..."));
        try std.testing.expectEqualStrings(stars[0..before_cut], detail[cut - before_cut .. cut]);
        try std.testing.expectEqual(@as(u8, ' '), detail[cut - before_cut - 1]);
    };
}

test "OpenAI Codex keeps every byte of a detail with no token near its cut" {
    const raw_answer_testing = @import("raw_answer_testing.zig");
    const alloc = std.testing.allocator;
    const token = "SECRET_MARK_0123456789";
    const wire = try raw_answer_testing.responsesErrorQuotingAt(alloc, token, 40, false, 400);
    defer alloc.free(wire);
    const detail = try testCodexDetail(alloc, wire, token);
    defer alloc.free(detail);
    const filler: [39]u8 = @splat('x');
    const stars: [token.len]u8 = @splat('*');
    const head = "invalid_api_key: " ++ &filler ++ " " ++ &stars ++ " ";
    const tail: [types.ModelFailureDiagnostic.max_bytes - "...".len - head.len]u8 = @splat('y');
    try std.testing.expectEqualStrings(head ++ &tail ++ "...", detail);
}

test "Codex request auth gives back wiped every block that held its Bearer header" {
    const testing_allocator = @import("../core/shared/testing_allocator.zig");
    var scan: testing_allocator.ReleaseScan = .{ .needle = "SECRET_MARK" };
    var headers = try requestAuthHeaders(scan.allocator(), .{ .direct = .{ .secret_bytes = "SECRET_MARK", .source = .chatgpt_subscription, .account_id = "acct_codex_test" } });
    const sent = std.mem.eql(u8, headers.authorization orelse "", "Bearer SECRET_MARK");
    headers.deinit(scan.allocator());
    try std.testing.expect(sent);
    try scan.expectWiped();
}

test "host-managed Codex request auth omits bearer and account headers" {
    var headers = try requestAuthHeaders(std.testing.allocator, .host_managed);
    defer headers.deinit(std.testing.allocator);

    try std.testing.expect(headers.authorization == null);
    try std.testing.expect(headers.account_id == null);
}

test "OpenAI Codex SSE maps text reasoning tools and usage" {
    const sse_text =
        "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\"}}\n\n" ++
        "data: {\"type\":\"response.reasoning_summary_text.delta\",\"output_index\":0,\"delta\":\"thinking\"}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"opaque\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"type\":\"message\"}}\n\n" ++
        "data: {\"type\":\"response.output_text.delta\",\"output_index\":1,\"delta\":\"hello\"}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":{\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"read_file\"}}\n\n" ++
        "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":2,\"delta\":\"{\\\"path\\\":\\\"README.md\\\"}\"}\n\n" ++
        "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":10,\"output_tokens\":4}}}\n\n";
    var reader: std.Io.Reader = .fixed(sse_text);
    var cancelled = std.atomic.Value(bool).init(false);
    const Capture = struct {
        content: std.ArrayList(u8) = .empty,
        reasoning: std.ArrayList(u8) = .empty,
        saw_read_file: bool = false,
        /// A chunk that could not be kept; the test reports it.
        append_error: ?std.mem.Allocator.Error = null,

        fn contentChunk(raw: *anyopaque, chunk: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.content.appendSlice(std.testing.allocator, chunk) catch |err| {
                self.append_error = err;
            };
        }
        fn reasoningChunk(raw: *anyopaque, chunk: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.reasoning.appendSlice(std.testing.allocator, chunk) catch |err| {
                self.append_error = err;
            };
        }
        fn toolStart(raw: *anyopaque, _: []const u8, name: []const u8, _: ?[]const u8, _: ?[]const u8) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.saw_read_file = std.mem.eql(u8, name, "read_file");
        }
    };
    var capture: Capture = .{};
    defer capture.content.deinit(std.testing.allocator);
    defer capture.reasoning.deinit(std.testing.allocator);
    const completion = try consumeSse(
        std.testing.allocator,
        &reader,
        &capture,
        Capture.contentChunk,
        Capture.toolStart,
        Capture.reasoningChunk,
        null,
        null,
        &cancelled,
        null,
        .{},
        null,
        .{},
        &.{},
    );
    defer {
        if (completion.content) |value| std.testing.allocator.free(@constCast(value));
        types.freeToolCallSlice(std.testing.allocator, @constCast(completion.tool_calls));
        if (completion.provider_state_json) |value| std.testing.allocator.free(@constCast(value));
    }
    if (capture.append_error) |err| return err;
    try std.testing.expectEqualStrings("hello", capture.content.items);
    try std.testing.expectEqualStrings("thinking", capture.reasoning.items);
    try std.testing.expect(capture.saw_read_file);
    try std.testing.expectEqual(@as(usize, 1), completion.tool_calls.len);
    try std.testing.expectEqualStrings("call_1", completion.tool_calls[0].id);
    try std.testing.expectEqualStrings("{\"path\":\"README.md\"}", completion.tool_calls[0].arguments_json);
    try std.testing.expectEqual(@as(?u64, 10), completion.usage.input_tokens);
    try std.testing.expect(completion.provider_state_json != null);
    try std.testing.expect(std.mem.find(u8, completion.provider_state_json.?, "\"encrypted_content\":\"opaque\"") != null);
    try std.testing.expectEqual(types.ProviderFinishReason.tool_calls, completion.finish_reason.?);
}

test "OpenAI Codex reasoning start: an encrypted reasoning item with no summary says so before the answer" {
    const Kinds = struct {
        names: std.ArrayList(u8) = .empty,
        failed: bool = false,
        fn emit(raw: *anyopaque, event: stream_provider.Event) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.names.print(std.testing.allocator, "{s};", .{@tagName(event)}) catch {
                self.failed = true;
            };
        }
    };
    const sse_text =
        "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[]}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"opaque\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"type\":\"message\"}}\n\n" ++
        "data: {\"type\":\"response.output_text.delta\",\"output_index\":1,\"delta\":\"hello\"}\n\n" ++
        "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":10,\"output_tokens\":4}}}\n\n";
    var reader: std.Io.Reader = .fixed(sse_text);
    var kinds: Kinds = .{};
    defer kinds.names.deinit(std.testing.allocator);
    var cancel = std.atomic.Value(bool).init(false);
    var delivery = stream_provider.DeliveryCertainty.init();
    var evidence: stream_provider.AttemptEvidence = .{};
    var result = try completeFromStream(std.testing.allocator, .{
        .credential = .{ .direct = .{ .source = .configured } },
        .model = "fixture-model",
        .retry_count = 0,
        .messages = &.{},
        .tool_choice = .auto,
        .provider_options = .{},
        .trace_ctx = .{},
        .content_capture_limit = null,
        .delivery = &delivery,
        .attempt_evidence = &evidence,
        .events = .{ .context = &kinds, .emit_fn = Kinds.emit },
        .cancel_flag = &cancel,
    }, &reader, null);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(!kinds.failed);
    try std.testing.expectEqualStrings("reasoning_started;content_delta;", kinds.names.items);
}

fn consumeOpenAICodexTestSse(sse_text: []const u8, limits: CodexLimits) !types.ModelCompletion {
    var reader: std.Io.Reader = .fixed(sse_text);
    var cancelled = std.atomic.Value(bool).init(false);
    var callback_context: u8 = 0;
    return consumeSse(
        std.testing.allocator,
        &reader,
        &callback_context,
        struct {
            fn ignore(_: *anyopaque, _: []const u8) void {}
        }.ignore,
        null,
        null,
        null,
        null,
        &cancelled,
        null,
        limits,
        null,
        .{},
        &.{},
    );
}

fn freeOpenAICodexTestCompletion(completion: types.ModelCompletion) void {
    if (completion.content) |value| std.testing.allocator.free(@constCast(value));
    types.freeToolCallSlice(std.testing.allocator, @constCast(completion.tool_calls));
    if (completion.generation_id) |value| std.testing.allocator.free(@constCast(value));
    if (completion.provider_state_json) |value| std.testing.allocator.free(@constCast(value));
}

fn expectOpenAICodexSseError(expected: anyerror, sse_text: []const u8, limits: CodexLimits) !void {
    const result = consumeOpenAICodexTestSse(sse_text, limits);
    if (result) |completion| {
        freeOpenAICodexTestCompletion(completion);
        return error.TestExpectedOpenAICodexSseError;
    } else |err| {
        try std.testing.expectEqual(expected, err);
    }
}

test "OpenAI Codex checked stream sizes accept the bound and reject overflow" {
    try std.testing.expectEqual(@as(usize, 7), try responses_protocol.checkedAccumulatedSize(6, 1, 7));
    try std.testing.expectError(
        error.ResourceLimitExceeded,
        responses_protocol.checkedAccumulatedSize(std.math.maxInt(usize), 1, std.math.maxInt(usize)),
    );
}

test "OpenAI Codex rejects cumulative event and byte limits" {
    const terminal_json = "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}";
    const terminal_event = "data: " ++ terminal_json ++ "\n\n";
    const completion = try consumeOpenAICodexTestSse(
        terminal_event,
        .{ .events = 1, .aggregate_bytes = terminal_json.len },
    );
    defer freeOpenAICodexTestCompletion(completion);

    const event = "data: {\"type\":\"response.reasoning_summary_part.done\"}\n\n";
    try expectOpenAICodexSseError(
        error.OpenAICodexResourceLimitExceeded,
        event ++ event,
        .{ .events = 1 },
    );
    try expectOpenAICodexSseError(
        error.OpenAICodexResourceLimitExceeded,
        terminal_event,
        .{ .aggregate_bytes = terminal_json.len - 1 },
    );
}

test "OpenAI Codex gives an oversized call id an fx id and rejects an oversized tool name" {
    const completion = try consumeOpenAICodexTestSse(
        "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"call_id\":\"call\",\"name\":\"ok\"}}\n\n" ++
            "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"call_id\":\"call\",\"name\":\"ok\",\"arguments\":\"{}\"}}\n\n" ++
            "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n",
        .{ .tool_identity_bytes = 3 },
    );
    defer freeOpenAICodexTestCompletion(completion);
    try std.testing.expectEqualStrings("fx_call_1", completion.tool_calls[0].id);
    try expectOpenAICodexSseError(
        error.OpenAICodexToolCallLimitExceeded,
        "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"call_id\":\"ok\",\"name\":\"read\"}}\n\n",
        .{ .tool_identity_bytes = 3 },
    );
}

test "OpenAI Codex bounds every streamed argument representation and cleans staged state" {
    const prefix =
        "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"call_id\":\"c1\",\"name\":\"read\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"type\":\"reasoning\",\"encrypted_content\":\"opaque\"}}\n\n";
    const cases = [_][]const u8{
        prefix ++ "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"delta\":\"four\"}\n\n",
        prefix ++ "data: {\"type\":\"response.function_call_arguments.done\",\"output_index\":0,\"arguments\":\"four\"}\n\n",
        prefix ++ "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"function_call\",\"arguments\":\"four\"}}\n\n",
    };
    for (cases) |sse_text| {
        // Only the event after the shared prefix tells the cases apart, and it
        // fits one line of the test runner's output.
        errdefer std.debug.print("failed case: {s}\n", .{std.mem.trimEnd(u8, sse_text[prefix.len..], "\n")});
        try expectOpenAICodexSseError(
            error.OpenAICodexToolArgumentsTooLarge,
            sse_text,
            .{ .tool_arguments_bytes = 3 },
        );
    }
}

test "OpenAI Codex rejects oversized encrypted provider state" {
    try expectOpenAICodexSseError(
        error.OpenAICodexResourceLimitExceeded,
        "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"encrypted_content\":\"opaque\"}}\n\n",
        .{ .provider_state_bytes = 16 },
    );
}

test "OpenAI Codex provider state accepts the exact framed limit" {
    const expected_state = "[{\"type\":\"reasoning\",\"encrypted_content\":\"a\"},{\"type\":\"reasoning\",\"encrypted_content\":\"b\"}]";
    const sse_text =
        "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"encrypted_content\":\"a\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"type\":\"reasoning\",\"encrypted_content\":\"b\"}}\n\n" ++
        "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n";
    const completion = try consumeOpenAICodexTestSse(
        sse_text,
        .{ .provider_state_bytes = expected_state.len },
    );
    defer freeOpenAICodexTestCompletion(completion);
    try std.testing.expectEqualStrings(expected_state, completion.provider_state_json.?);
    try expectOpenAICodexSseError(
        error.OpenAICodexResourceLimitExceeded,
        sse_text,
        .{ .provider_state_bytes = expected_state.len - 1 },
    );
}

test "OpenAI Codex rejects a 129th streamed tool call" {
    var stream: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer stream.deinit();
    for (0..129) |index| {
        try stream.writer.print(
            "data: {{\"type\":\"response.output_item.added\",\"output_index\":{d},\"item\":{{\"type\":\"function_call\",\"call_id\":\"call_{d}\",\"name\":\"read_file\"}}}}\n\n",
            .{ index, index },
        );
    }
    try stream.writer.writeAll("data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n");

    const result = consumeOpenAICodexTestSse(stream.written(), .{});
    if (result) |completion| {
        freeOpenAICodexTestCompletion(completion);
        return error.TestExpectedToolCallLimit;
    } else |err| {
        try std.testing.expectEqual(error.OpenAICodexToolCallLimitExceeded, err);
    }
}

const stream_fuzz = @import("stream_fuzz_testing.zig");

fn fuzzResponsesChunkedStream(_: void, smith: *std.testing.Smith) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var reasoning: stream_fuzz.Text = .{};
    try reasoning.generate(arena, smith, "", "", false);
    var content: stream_fuzz.Text = .{};
    try content.generate(arena, smith, "", "", false);
    const with_tool = smith.boolWeighted(1, 1);
    var arguments: stream_fuzz.Text = .{};
    try arguments.generate(arena, smith, "{\"path\":\"", "\"}", true);

    // Each output item has its own index. Its closing `output_item.done`
    // event is optional, and when sent it repeats the complete text.
    var wire_buffer: std.Io.Writer.Allocating = .init(arena);
    const wire = &wire_buffer.writer;
    var index: usize = 0;
    if (reasoning.text.items.len > 0) {
        try wire.print("data: {{\"type\":\"response.output_item.added\",\"output_index\":{d},\"item\":{{\"type\":\"reasoning\"}}}}\n\n", .{index});
        for (try reasoning.pieces(arena)) |piece| {
            try wire.print("data: {{\"type\":\"response.reasoning_summary_text.delta\",\"output_index\":{d},\"delta\":{f}}}\n\n", .{ index, std.json.fmt(piece, .{}) });
        }
        if (smith.boolWeighted(1, 1)) {
            try wire.print("data: {{\"type\":\"response.output_item.done\",\"output_index\":{d},\"item\":{{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"opaque\"}}}}\n\n", .{index});
        }
        index += 1;
    }
    if (content.text.items.len > 0) {
        try wire.print("data: {{\"type\":\"response.output_item.added\",\"output_index\":{d},\"item\":{{\"type\":\"message\"}}}}\n\n", .{index});
        for (try content.pieces(arena)) |piece| {
            if (smith.boolWeighted(1, 7)) try wire.writeAll(": ping\n\n");
            try wire.print("data: {{\"type\":\"response.output_text.delta\",\"output_index\":{d},\"delta\":{f}}}\n\n", .{ index, std.json.fmt(piece, .{}) });
        }
        if (smith.boolWeighted(1, 1)) {
            try wire.print("data: {{\"type\":\"response.output_item.done\",\"output_index\":{d},\"item\":{{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{{\"type\":\"output_text\",\"text\":{f}}}]}}}}\n\n", .{ index, std.json.fmt(content.text.items, .{}) });
        }
        index += 1;
    }
    if (with_tool) {
        try wire.print("data: {{\"type\":\"response.output_item.added\",\"output_index\":{d},\"item\":{{\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"read_file\"}}}}\n\n", .{index});
        for (try arguments.pieces(arena)) |piece| {
            try wire.print("data: {{\"type\":\"response.function_call_arguments.delta\",\"output_index\":{d},\"delta\":{f}}}\n\n", .{ index, std.json.fmt(piece, .{}) });
        }
        if (smith.boolWeighted(1, 1)) {
            try wire.print("data: {{\"type\":\"response.output_item.done\",\"output_index\":{d},\"item\":{{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"read_file\",\"arguments\":{f}}}}}\n\n", .{ index, std.json.fmt(arguments.text.items, .{}) });
        }
    }
    try wire.writeAll("data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":10,\"output_tokens\":4}}}\n\n");

    const read_buffer = try stream_fuzz.readBuffer(arena, smith);
    var fixed = std.Io.Reader.fixed(wire_buffer.written());
    var source = fixed.limited(.unlimited, read_buffer);
    var deltas: stream_fuzz.Deltas = .{ .alloc = arena };
    var cancelled = std.atomic.Value(bool).init(false);
    const completion = try consumeSse(std.testing.allocator, &source.interface, &deltas, stream_fuzz.Deltas.onContent, null, stream_fuzz.Deltas.onReasoning, null, null, &cancelled, null, .{}, null, .{}, &.{});
    defer {
        if (completion.content) |value| std.testing.allocator.free(@constCast(value));
        types.freeToolCallSlice(std.testing.allocator, @constCast(completion.tool_calls));
        if (completion.provider_state_json) |value| std.testing.allocator.free(@constCast(value));
    }

    try std.testing.expectEqualStrings(content.text.items, completion.content orelse "");
    try deltas.expectEqual(content.text.items, reasoning.text.items);
    try stream_fuzz.expectToolCall(completion.tool_calls, with_tool, "call_1", arguments.text.items);
}

test "Responses streams give the same result however they are cut into events and reads" {
    try std.testing.fuzz({}, fuzzResponsesChunkedStream, .{
        .corpus = &(.{""} ++ @import("fuzz_corpus").responses_stream.*),
    });
}

test "a Codex event that is not JSON resends, and a duplicate key still ends the turn" {
    const partial = "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"content_index\":0,\"delta\":\"partial\"}\n\n";
    try expectOpenAICodexSseError(error.MalformedOpenAICodexSseEvent, partial ++ "data: {not-json}\n\n", .{});
    try std.testing.expect(gateway_client.networkFailureEvidence(error.MalformedOpenAICodexSseEvent, .possibly_sent) != null);
    try expectOpenAICodexSseError(error.InvalidOpenAICodexSseEvent, partial ++ "data: {\"type\":\"a\",\"type\":\"b\"}\n\n", .{});
    try std.testing.expect(gateway_client.networkFailureEvidence(error.InvalidOpenAICodexSseEvent, .possibly_sent) == null);
}

test "eb03: ChatMessage.input_id leaves Codex request body byte-identical" {
    const alloc = std.testing.allocator;
    const instructions = [_]types.ChatMessage{.{ .role = .system, .content = "Be concise." }};
    const without_id = [_]types.ChatMessage{
        .{ .role = .user, .content = "initial prompt" },
        .{ .role = .assistant, .content = "working" },
        .{ .role = .user, .content = "follow up steer", .restored_steering = true },
    };
    var with_id = without_id;
    with_id[0].input_id = 42;
    with_id[2].input_id = 43;

    const body_without = try buildRequest(alloc, .{
        .model = "gpt-5",
        .instructions = &instructions,
        .messages = &without_id,
        .tool_choice = .auto,
        .provider_options = .{},
    });
    defer alloc.free(body_without);
    const body_with = try buildRequest(alloc, .{
        .model = "gpt-5",
        .instructions = &instructions,
        .messages = &with_id,
        .tool_choice = .auto,
        .provider_options = .{},
    });
    defer alloc.free(body_with);
    try std.testing.expectEqualStrings(body_without, body_with);
}

fn headerValueForTest(headers: []const std.http.Header, name: []const u8) ?[]const u8 {
    for (headers) |header| if (std.ascii.eqlIgnoreCase(header.name, name)) return header.value;
    return null;
}

test "fork(byok): Codex headers carry the thread id, FedRAMP and beta features as byok sent them" {
    var buf: [max_extra_headers]std.http.Header = undefined;
    const all = extraHeaders(&buf, .{ .account_id = "acct", .session_id = "sess_1", .fedramp = true, .beta_features = "remote_compaction_v2" });
    try std.testing.expectEqual(@as(usize, max_extra_headers), all.len);
    try std.testing.expectEqualStrings("acct", headerValueForTest(all, "chatgpt-account-id").?);
    try std.testing.expectEqualStrings("true", headerValueForTest(all, "X-OpenAI-Fedramp").?);
    try std.testing.expectEqualStrings("remote_compaction_v2", headerValueForTest(all, "x-codex-beta-features").?);
    try std.testing.expectEqualStrings("sess_1", headerValueForTest(all, "session-id").?);
    try std.testing.expectEqualStrings("sess_1", headerValueForTest(all, "thread-id").?);
    try std.testing.expectEqualStrings("sess_1", headerValueForTest(all, "x-client-request-id").?);
    try std.testing.expectEqualStrings("fx", headerValueForTest(all, "originator").?);

    var plain_buf: [max_extra_headers]std.http.Header = undefined;
    const plain = extraHeaders(&plain_buf, .{});
    try std.testing.expect(headerValueForTest(plain, "X-OpenAI-Fedramp") == null);
    try std.testing.expect(headerValueForTest(plain, "x-codex-beta-features") == null);
    try std.testing.expect(headerValueForTest(plain, "thread-id") == null);
}

test "fork(byok): a Codex request keys the prompt cache by its session" {
    const messages = [_]types.ChatMessage{.{ .role = .user, .content = "hi" }};
    const with_session = try buildRequest(std.testing.allocator, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{}, .session_id = "sess_42" });
    defer std.testing.allocator.free(with_session);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, with_session, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("sess_42", parsed.value.object.get("prompt_cache_key").?.string);
    const without = try buildRequest(std.testing.allocator, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{} });
    defer std.testing.allocator.free(without);
    try std.testing.expect(std.mem.find(u8, without, "prompt_cache_key") == null);
}

test "fork(byok): FX_CODEX_BASE_URL names Codex's root, https or loopback http" {
    const alloc = std.testing.allocator;
    const Case = struct { base: []const u8, suffix: []const u8, expected: ?[]const u8 };
    for ([_]Case{
        .{ .base = "https://codex.example.test/team/codex-proxy", .suffix = "/responses", .expected = "https://codex.example.test/team/codex-proxy/responses" },
        .{ .base = "http://127.0.0.1:43123/backend-api/codex/", .suffix = "/responses", .expected = "http://127.0.0.1:43123/backend-api/codex/responses" },
        .{ .base = "http://127.0.0.1:43123/backend-api/codex/responses/compact", .suffix = "/alpha/search", .expected = "http://127.0.0.1:43123/backend-api/codex/alpha/search" },
        .{ .base = "https://chatgpt.com/backend-api/codex/responses", .suffix = "/responses", .expected = "https://chatgpt.com/backend-api/codex/responses" },
        .{ .base = "http://codex.example.test:80/codex", .suffix = "/responses", .expected = null },
        .{ .base = "http://127.0.0.1/codex", .suffix = "/responses", .expected = null },
        .{ .base = "https://user:pw@codex.example.test/codex", .suffix = "/responses", .expected = null },
        .{ .base = "https://codex.example.test/codex?x=1", .suffix = "/responses", .expected = null },
        .{ .base = "", .suffix = "/responses", .expected = null },
    }) |case| {
        errdefer std.debug.print("failed case: {s}\n", .{case.base});
        if (case.expected) |expected| {
            const url = try codexEndpointFromBaseAlloc(alloc, case.base, case.suffix);
            defer alloc.free(url);
            try std.testing.expectEqualStrings(expected, url);
        } else {
            try std.testing.expectError(error.InvalidCodexBaseUrl, codexEndpointFromBaseAlloc(alloc, case.base, case.suffix));
        }
    }
}


test "fork(byok): a Codex compaction request ends its input with one trigger and asks for the V2 beta" {
    const alloc = std.testing.allocator;
    const messages = [_]types.ChatMessage{
        .{ .role = .user, .content = "hello" },
        .{ .role = .assistant, .content = "hi" },
    };
    const body = try buildRequest(alloc, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{ .compaction = .responses_trigger } });
    defer alloc.free(body);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 4), input.len);
    try std.testing.expectEqualStrings(compaction_trigger_type, input[input.len - 1].object.get("type").?.string);
    var triggers: usize = 0;
    for (input) |item| if (item.object.get("type")) |kind| if (kind == .string and std.mem.eql(u8, kind.string, compaction_trigger_type)) {
        triggers += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), triggers);
    // The rest of the request goes as the conversation's own.
    try std.testing.expect(parsed.value.object.get("stream").?.bool);
    try std.testing.expectEqualStrings("auto", parsed.value.object.get("tool_choice").?.string);
    try std.testing.expect(parsed.value.object.get("max_output_tokens") == null);
    try std.testing.expectEqualStrings(compaction_beta_feature, betaFeatures(.{ .compaction = .responses_trigger }).?);

    // A request with no input message still ends with the trigger.
    const bare = try buildRequest(alloc, .{ .model = "gpt-5.4", .messages = &.{}, .tool_choice = .auto, .provider_options = .{ .compaction = .responses_trigger } });
    defer alloc.free(bare);
    try std.testing.expect(std.mem.find(u8, bare, "}]}},{\"type\":\"compaction_trigger\"}]") != null or
        std.mem.find(u8, bare, "}]},{\"type\":\"compaction_trigger\"}]") != null);

    // A normal request has neither.
    const normal = try buildRequest(alloc, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{} });
    defer alloc.free(normal);
    try std.testing.expect(std.mem.find(u8, normal, compaction_trigger_type) == null);
    try std.testing.expect(betaFeatures(.{}) == null);
    // Another provider's compaction is no Codex request.
    try std.testing.expectError(error.UnsupportedOpenAICodexCompaction, buildRequest(alloc, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{ .compaction = .openai } }));
}

test "fork(byok): a stored trigger never replays, so a compaction request holds one" {
    const messages = [_]types.ChatMessage{
        .{ .role = .user, .content = "hello" },
        .{ .role = .assistant, .content = "", .provider_replay = .{ .source = .{ .provider = .codex, .model = "gpt-5.4" }, .parts_json = "[{\"type\":\"compaction_trigger\"},{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}]" } },
    };
    try std.testing.expectError(error.InvalidOpenAICodexProviderState, buildRequest(std.testing.allocator, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{ .compaction = .responses_trigger } }));
}

test "fork(byok): a Codex compaction reply is one final compaction item with encrypted content" {
    const alloc = std.testing.allocator;
    try validateCompactionReply(alloc, "[{\"id\":\"cmp_1\",\"type\":\"compaction\",\"encrypted_content\":\"opaque\",\"future\":true}]");
    try validateCompactionReply(alloc, "[{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"r\"},{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}]");
    const Case = struct { parts: []const u8, err: anyerror };
    for ([_]Case{
        .{ .parts = "[{\"type\":\"message\",\"role\":\"assistant\",\"content\":[]}]", .err = error.MissingCompactionItem },
        .{ .parts = "[]", .err = error.MissingCompactionItem },
        .{ .parts = "[{\"type\":\"compaction\",\"encrypted_content\":\"a\"},{\"type\":\"compaction\",\"encrypted_content\":\"b\"}]", .err = error.MultipleCompactionItems },
        .{ .parts = "[{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"},{\"type\":\"reasoning\",\"encrypted_content\":\"r\"}]", .err = error.InvalidCompactionItem },
        .{ .parts = "[{\"type\":\"compaction\",\"encrypted_content\":\"\"}]", .err = error.InvalidCompactionItem },
        .{ .parts = "[{\"type\":\"compaction\"}]", .err = error.InvalidCompactionItem },
        .{ .parts = "[{\"type\":\"compaction_trigger\"},{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}]", .err = error.CompactionTriggerInReply },
        .{ .parts = "{\"type\":\"compaction\"}", .err = error.InvalidCompactionReply },
        .{ .parts = "not json", .err = error.InvalidCompactionReply },
    }) |case| {
        errdefer std.debug.print("failed case: {s}\n", .{case.parts});
        try std.testing.expectError(case.err, validateCompactionReply(alloc, case.parts));
        try std.testing.expect(!agent_stream_provider.holdsCompactionBlock(alloc, case.parts));
    }
    try std.testing.expect(agent_stream_provider.holdsCompactionBlock(alloc, "[{\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}]"));
}

test "fork(byok): a Codex compaction reply's item is kept from the stream and replayed verbatim ahead of the kept turns" {
    const alloc = std.testing.allocator;
    const sse_text =
        "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"r\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"id\":\"cmp_1\",\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}}\n\n" ++
        "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"r\"},{\"id\":\"cmp_1\",\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":10,\"output_tokens\":4}}}\n\n";
    const completion = try consumeOpenAICodexTestSse(sse_text, .{});
    defer freeOpenAICodexTestCompletion(completion);
    const parts = completion.provider_state_json.?;
    try std.testing.expectEqualStrings(
        "[{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"r\"},{\"id\":\"cmp_1\",\"type\":\"compaction\",\"encrypted_content\":\"opaque\"}]",
        parts,
    );
    try std.testing.expect(agent_stream_provider.holdsCompactionBlock(alloc, parts));
    try std.testing.expectEqual(types.ProviderFinishReason.stop, completion.finish_reason.?);

    // The checkpoint replays as the block's assistant message, its items as
    // they came, before the turns kept after it.
    const replay: types.ProviderReplay = .{ .source = .{ .provider = .codex, .model = "gpt-5.4" }, .parts_json = parts };
    const messages = [_]types.ChatMessage{
        .{ .role = .assistant, .content = "", .provider_replay = replay, .replay_fallback = "fx text", .context_origin = .handoff },
        .{ .role = .user, .content = "next" },
    };
    const body = try buildRequest(alloc, .{ .model = "gpt-5.4", .messages = &messages, .tool_choice = .auto, .provider_options = .{} });
    defer alloc.free(body);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, body, .{});
    defer parsed.deinit();
    const input = parsed.value.object.get("input").?.array.items;
    try std.testing.expectEqual(@as(usize, 4), input.len);
    try std.testing.expectEqualStrings("reasoning", input[1].object.get("type").?.string);
    try std.testing.expectEqualStrings("compaction", input[2].object.get("type").?.string);
    try std.testing.expectEqualStrings("opaque", input[2].object.get("encrypted_content").?.string);
    try std.testing.expectEqualStrings("cmp_1", input[2].object.get("id").?.string);
    try std.testing.expectEqualStrings("user", input[3].object.get("role").?.string);

    // Replay that keeps only the text or only the reasoning still keeps the
    // compaction item, which stands for every turn before it.
    for ([_][2]bool{ .{ true, false }, .{ false, true } }) |flags| {
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const selected = (try agent_stream_provider.projectReplay(arena_state.allocator(), replay, &.{}, flags[0], flags[1])).?;
        try std.testing.expect(std.mem.find(u8, selected.parts_json, "\"compaction\"") != null);
    }

    // Another model reads fx's text of the same turns instead.
    const other = try buildRequest(alloc, .{ .model = "gpt-5.4-mini", .messages = &messages, .tool_choice = .auto, .provider_options = .{} });
    defer alloc.free(other);
    try std.testing.expect(std.mem.find(u8, other, "opaque") == null);
    try std.testing.expect(std.mem.find(u8, other, "fx text") != null);
}
