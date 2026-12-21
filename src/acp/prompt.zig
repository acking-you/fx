const std = @import("std");
const collections = @import("../core/shared/collections.zig");
const observation = @import("../core/agent/runtime/observation.zig");
const testing_allocator = @import("../core/shared/testing_allocator.zig");
const std_builtin = @import("builtin");
const continuation = @import("../core/continuation/continuation.zig");
const command_admission = @import("../core/permissions/command_admission.zig");
const auth_runtime = @import("../core/auth/auth_runtime.zig");
const credentials = @import("../core/auth/credentials.zig");
const secret = @import("../core/auth/secret.zig");
const model_provider = @import("../core/config/model_provider.zig");
const host = @import("../core/hosts/host.zig");
const host_target = @import("../core/hosts/target.zig");
const session_title_generation = @import("../core/session/session_title_generation.zig");
const token_pass_team = @import("../core/gateway/token_pass_team.zig");
const js_host_tools = if (host_target.is_wasm)
    @import("../core/hosts/js_host_tools.zig")
else
    struct {};
const js_host_steering = if (host_target.is_wasm)
    @import("../core/hosts/js_host_steering.zig")
else
    struct {};
const io_mod = @import("../core/shared/io.zig");
const host_attachments = @import("../core/hosts/host_attachments.zig");
const image_attachments = @import("../core/images/image_attachments.zig");
const image_data = @import("../core/images/image_data.zig");
const jsonrpc = @import("jsonrpc.zig");
const acp_types = @import("types.zig");
const prompt_test_controls = @import("prompt_test_controls.zig");
const server = @import("server.zig");
const sessions = @import("sessions.zig");
const client_instructions = @import("client_instructions.zig");
const agent_runtime = @import("../core/agent/agent_runtime.zig");
const agent_execution_memory = @import("../core/agent/execution_memory.zig");
const diff_mod = @import("../core/output/diff.zig");
const file_mutation = @import("../core/tooling/file_mutation.zig");
const file_mutation_contract = @import("../core/tooling/file_mutation_contract.zig");
const schema_types = @import("../core/tool_repair/schema_types.zig");
const permission_auto_classifier = @import("../core/permissions/auto_classifier.zig");
const auto_classifier_context = @import("../core/permissions/auto_classifier_context.zig");
const permission_request = @import("../core/permissions/permission_request.zig");
const permission_prompter = @import("../core/permissions/permission_prompter.zig");
// fork(byok): bash-first CodeMode, a command's `fxtool` calls.
const tool_bridge_agent = @import("../core/tooling/tool_bridge_agent.zig");
const tool_bridge_capability = @import("../core/tool_bridge/tool_bridge.zig").capability;
const tool_bridge = @import("../core/tool_bridge/tool_bridge.zig").bridge;
const session_codec = @import("../core/session/session_codec.zig");
const session_store = @import("../core/session/session_store.zig");
const session_adapter = @import("../core/session/session_adapter.zig");
const session_sink = @import("../core/session/session_sink.zig");
const session_callbacks = @import("../core/agent/runtime/session_callbacks.zig");
const compaction_activity = @import("../core/output/compaction_activity.zig");
const activity_status = @import("../core/output/activity_status.zig");
const turn_capture = @import("../core/workspace/turn_capture.zig");
const libfx_steering = @import("libfx_steering.zig");
const session_child_store = @import("../core/session/session_child_store.zig");
const result_store = @import("../core/session/result_store.zig");
const session_runtime = @import("../core/session/session.zig");
const subagent_agent_adapter = @import("../core/subagent/agent_adapter.zig");
const subagent_domain = @import("../core/subagent/domain.zig");
const subagent_execution = @import("../core/subagent/execution.zig");
const subagent_model_contract = @import("../core/subagent/model_contract.zig");
const gateway_model_catalog = @import("../core/gateway/model_catalog.zig");
const gateway_provider = @import("../core/gateway/gateway_provider.zig");
const skill_runtime = @import("../core/skills/skill_runtime.zig");
const skill_invocation = @import("../core/skills/skill_invocation.zig");
const context_contract = @import("../core/workspace/context_contract.zig");
const config_runtime = @import("../core/config/config_runtime.zig");
const model_capabilities = @import("../core/config/model_capabilities.zig");
const web_search_provider = @import("../core/tooling/web_search_provider.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const mode_registry = @import("../core/modes/mode_registry.zig");
const debug_trace = @import("../core/shared/debug_trace.zig");
const display_width = @import("../core/shared/display_width.zig");
const text_utils = @import("../core/shared/text_utils.zig");
const command_output_text = @import("command_output_text.zig");
const CommandOutputText = command_output_text.CommandOutputText;
const tool_projection_mod = @import("../core/tooling/tool_projection.zig");
const model_tool_schema = @import("../core/tooling/model_tool_schema.zig");
const tool_admission = @import("../core/tooling/tool_admission.zig");
const tool_dispatch = @import("../core/tooling/tool_dispatch.zig");
const tool_set_contract = @import("../core/tooling/tool_set.zig");
const tool_presentation = @import("../core/tooling/tool_presentation.zig");
const toolbox = @import("../core/tooling/toolbox.zig");
const tool_call_presentation = @import("tool_call_presentation.zig");
const tool_result_errors = @import("../core/tooling/tool_result_errors.zig");
const tool_runtime = @import("../core/tooling/tool_runtime.zig");
const unified_exec_runtime = @import("../core/execution/unified_exec.zig");
const command_output_content = @import("../core/tooling/command_output_content.zig");
const exec_output_preview = @import("exec_output_preview.zig");
const builtin_tools = @import("../builtins/tools.zig");
const host_tool_runtime = @import("../core/tooling/host_tool_runtime.zig");
const shell_projection = @import("../builtins/shell_projection.zig");
const test_builtin_gateway = if (std_builtin.is_test)
    @import("../builtins/gateway.zig")
else
    struct {};
const types = @import("../core/shared/types.zig");
const history_range = @import("../core/shared/history_range.zig");
const recovery_rules = @import("../core/recovery/recovery.zig");
const worker_runtime = @import("../core/agent/worker_runtime.zig");
const AgentTurnSettings = worker_runtime.AgentTurnSettings;
const agent_stream_provider = @import("../core/agent/stream_provider.zig");
const libfx_hooks = @import("libfx_hooks.zig");

const Allocator = std.mem.Allocator;
const ErrorCode = jsonrpc.ErrorCode;

pub const no_active_session_rpc_error = jsonrpc.RpcError{
    .code = ErrorCode.invalid_params,
    .message = "No active session",
};
const ToolCall = types.ToolCall;
const ChatMessage = types.ChatMessage;
const HistoryTurn = types.HistoryTurn;
const PermissionGrant = types.PermissionGrant;
const PermissionMode = types.PermissionMode;
const ToolPermissionDecision = types.ToolPermissionDecision;
const ToolExecutionResult = agent_runtime.ToolExecutionResult;

pub const TerminalOutcome = union(enum) {
    stop_reason: acp_types.StopReason,
    rpc_error: jsonrpc.RpcError,
};

fn promptInputFailure(err: anyerror) anyerror!TerminalOutcome {
    return switch (err) {
        error.OutOfMemory => err,
        error.UnsupportedPromptImage => .{ .rpc_error = .{
            .code = ErrorCode.invalid_params,
            .message = "Image prompt blocks are not supported in this runtime",
        } },
        error.InvalidPromptImage,
        error.InvalidImageId,
        error.ImageIdOverflow,
        error.UnsupportedImageType,
        error.ImageSnapshotMediaTypeMismatch,
        => .{ .rpc_error = .{
            .code = ErrorCode.invalid_params,
            .message = "Invalid image prompt block",
        } },
        error.ImageTooLarge => .{ .rpc_error = .{
            .code = ErrorCode.invalid_params,
            .message = "Image prompt exceeds size limit",
        } },
        error.PromptImagesTooLarge => .{ .rpc_error = .{
            .code = ErrorCode.invalid_params,
            .message = "Prompt images exceed the libfx limit",
        } },
        else => err,
    };
}

/// Whether `images` fit one libfx prompt: at most
/// `image_attachments.max_libfx_prompt_images` of them, holding at most
/// `max_libfx_prompt_images_bytes` together. An open stages its open turn's
/// images on top of the session's image window, and counts on this.
fn fitsLibfxPrompt(images: []const PendingPromptImage) bool {
    if (images.len > image_attachments.max_libfx_prompt_images) return false;
    var bytes: usize = 0;
    for (images) |image| bytes += image.bytes.len;
    return bytes <= image_attachments.max_libfx_prompt_images_bytes;
}

test "a libfx prompt holds at most its limit of images and image bytes" {
    const alloc = std.testing.allocator;
    var media_type = "image/png".*;
    var byte: [1]u8 = .{0x89};
    var images: [image_attachments.max_libfx_prompt_images + 1]PendingPromptImage = @splat(.{ .id = 1, .bytes = &byte, .media_type = &media_type });
    try std.testing.expect(fitsLibfxPrompt(images[0..image_attachments.max_libfx_prompt_images]));
    try std.testing.expect(!fitsLibfxPrompt(&images));
    // Reference-only images count toward the number too.
    var references = images;
    for (&references) |*image| image.bytes = &.{};
    try std.testing.expect(!fitsLibfxPrompt(&references));

    const bytes = try alloc.alloc(u8, image_attachments.max_libfx_prompt_images_bytes + 1);
    defer alloc.free(bytes);
    const exact = [_]PendingPromptImage{.{ .id = 1, .bytes = bytes[1..], .media_type = &media_type }};
    try std.testing.expect(fitsLibfxPrompt(&exact));
    const over = [_]PendingPromptImage{
        .{ .id = 1, .bytes = bytes[0..1024], .media_type = &media_type },
        .{ .id = 2, .bytes = bytes[1024..], .media_type = &media_type },
    };
    try std.testing.expect(!fitsLibfxPrompt(&over));
}

fn promptExecutionFailure(err: anyerror) anyerror!TerminalOutcome {
    return switch (err) {
        error.ModelImageCapabilityUnavailable,
        error.SubscriptionNativeImageUnavailable,
        => .{ .rpc_error = .{
            .code = ErrorCode.invalid_params,
            .message = "Image prompts are unavailable for the selected model",
        } },
        // The guard's notice is the message; `crash_loop` tells a client why.
        // A server error code: the request's parameters were fine.
        error.CrashLoop => .{ .rpc_error = .{
            .code = ErrorCode.crash_loop,
            .message = recovery_rules.crash_loop_notice,
            .data = .{ .code = "crash_loop" },
        } },
        // Only a compaction's save reports it (`session_adapter.Session.commitCompaction`),
        // so a turn whose own compaction hit it says what `/compact` says.
        error.SessionPersistenceUncertain => .{ .rpc_error = .{
            .code = ErrorCode.internal_error,
            .message = manualCompactFailureMessage(err),
        } },
        else => err,
    };
}

/// A yielded turn stays open in the journal for its host to resume; ending
/// it would lose it (`tests/tla/recovery/Resume.tla` Relaunch).
fn yieldedTurnStop(err: anyerror) ?TerminalOutcome {
    return if (err == error.TurnYielded) .{ .stop_reason = .yielded } else null;
}

fn noInterruptedTurn() TerminalOutcome {
    return .{ .rpc_error = .{
        .code = ErrorCode.invalid_params,
        .message = "No interrupted turn to resume",
    } };
}

/// Sent to the client when the content filter blocked a reply and every
/// resend of it.
const content_filter_refusal_text = "Blocked by the content filter. Change your request and send it again.";

/// Whether a prompt that failed with `err` ends as refused: the content
/// filter blocked the reply and every resend of it, so `fx acp` lets the
/// user change the request, as the terminal does. libfx (`minimal_kernel`)
/// keeps the failed turn (`tests/e2e/acp.test.ts` "content filter that
/// blocks every resend ends the prompt as refused and leaves the server usable").
fn refusesAfterContentFilter(err: anyerror, content_filter_blocked: bool, minimal_kernel: bool) bool {
    return err == error.ModelError and content_filter_blocked and !minimal_kernel;
}

test "ACP refuses a prompt the content filter kept blocking only on fx acp" {
    try std.testing.expect(refusesAfterContentFilter(error.ModelError, true, false));
    // libfx keeps the failed turn.
    try std.testing.expect(!refusesAfterContentFilter(error.ModelError, true, true));
    // A ModelError without the content filter's status is another failure.
    try std.testing.expect(!refusesAfterContentFilter(error.ModelError, false, false));
    try std.testing.expect(!refusesAfterContentFilter(error.OutOfMemory, true, false));
}

/// Where an announced tool-call card stands. A card is open until ACP sends
/// its final update; a provider-executed search waits for its terminal
/// lifecycle event instead of a tool result.
const ToolCallCard = enum {
    open,
    awaiting_provider_terminal,
    finished,
};

/// What one call's command output holds back, per stream.
const CommandOutputTail = struct {
    /// Owned.
    call_id: []u8,
    streams: std.EnumArray(command_output_content.Stream, CommandOutputText) = .initFill(.{}),

    fn held(self: *const CommandOutputTail) bool {
        for (self.streams.values) |output| {
            if (output.pending_len > 0) return true;
        }
        return false;
    }
};

const PublishedToolCall = struct {
    card: ToolCallCard,
    state: enum { announcing, published, failed } = .announcing,
    err: anyerror = error.Unexpected,
    /// fork(byok): an `exec_command`/`write_stdin` card, whose output
    /// streams as an aggregated preview and whose final update merges the
    /// lifecycle title with the result (`AcpToolTerminal`).
    exec_presentation: bool = false,
};

const AcpToolTerminal = struct {
    title: ?[]const u8 = null,
    lifecycle_status: ?acp_types.ToolCallStatus = null,
    result_status: ?acp_types.ToolCallStatus = null,
    content_text: ?[]const u8 = null,
    command_result_json: ?[]const u8 = null,
    emitted: bool = false,

    fn deinit(self: *AcpToolTerminal, alloc: Allocator) void {
        if (self.title) |value| alloc.free(@constCast(value));
        if (self.content_text) |value| alloc.free(@constCast(value));
        if (self.command_result_json) |value| alloc.free(@constCast(value));
        self.* = .{};
    }
};

/// Pure final admission for every ACP model request. A persisted or
/// reconfigured session cannot issue an ultrafast request unless the current
/// Gateway catalog still verifies the selected model capability.
fn ultrafastPromptAllowed(
    state: *const server.ServerState,
    session: *const server.ActiveSessionState,
) bool {
    if (!session.turn_settings.ultrafast_mode) return true;
    const catalog_ready = state.capability_resolver.answered();
    const bundle = state.cfg.provider_set.select(session.provider);
    const capabilities = state.capability_resolver.available(
        session.model,
        bundle.fallbackModelCapabilities(session.model),
    );
    return ultrafastCapabilityAllowed(
        session.provider,
        session.model,
        catalog_ready,
        capabilities,
    );
}

fn ultrafastCapabilityAllowed(
    provider: model_provider.ProviderId,
    model: []const u8,
    catalog_ready: bool,
    capabilities: model_capabilities.Capabilities,
) bool {
    return catalog_ready and model_capabilities.ultrafastSupported(capabilities, provider, model);
}

test "ultrafastPromptAllowed requires a verified Gateway capability on the Ultrafast route" {
    const priced = model_capabilities.Capabilities{ .supports_ultrafast_mode = true };
    try std.testing.expect(ultrafastCapabilityAllowed(.gateway, "openai/gpt-6-astra", true, priced));
    try std.testing.expect(!ultrafastCapabilityAllowed(.codex, "openai/gpt-6-astra", true, priced));
    try std.testing.expect(!ultrafastCapabilityAllowed(.gateway, "openai/gpt-6-astra", false, priced));
    try std.testing.expect(!ultrafastCapabilityAllowed(.gateway, "openai/gpt-6-astra", true, .{}));
    try std.testing.expect(!ultrafastCapabilityAllowed(.gateway, "partner/gpt-6-astra", true, priced));
}

const NoticeSeverity = enum { info, warning };

const notice_space = " \t\r\n";

/// The title of the notice for `plain`, or null when it holds only
/// whitespace, such as the line break the runtime sends after a line. A
/// title stands alone, so the `[context]` tag, which is for the model, and
/// the whitespace around the text are left out (`tests/tla/acp/AcpNotices.tla`
/// OneNoticePerMessage).
fn noticeTitle(plain: []const u8) ?[]const u8 {
    const untagged = std.mem.cutPrefix(u8, plain, "[context]") orelse plain;
    const title = std.mem.trim(u8, untagged, notice_space);
    if (title.len > 0) return title;
    const whole = std.mem.trim(u8, plain, notice_space);
    return if (whole.len > 0) whole else null;
}

test "noticeTitle trims a notice and drops whitespace alone" {
    try std.testing.expectEqualStrings("Tool description for x", noticeTitle("[context] Tool description for x\n").?);
    try std.testing.expectEqualStrings("↻ Restarted the answer", noticeTitle("\n\n↻ Restarted the answer\n\n").?);
    try std.testing.expectEqualStrings("[context]", noticeTitle("[context]").?);
    try std.testing.expect(noticeTitle("\n") == null);
    try std.testing.expect(noticeTitle(" \t\r\n") == null);
    try std.testing.expect(noticeTitle("") == null);
}

/// The most bytes of an input that `fuzzNoticeTitle` reads. A saved input past it
/// reads as empty.
const acp_notice_title_buffer_bytes = 1024;

fn fuzzNoticeTitle(_: void, smith: *std.testing.Smith) !void {
    var buffer: [acp_notice_title_buffer_bytes]u8 = undefined;
    const len: usize = @intCast(smith.slice(&buffer));
    const text = buffer[0..len];
    const title = noticeTitle(text) orelse {
        try std.testing.expectEqual(@as(usize, 0), std.mem.trim(u8, text, notice_space).len);
        return;
    };
    try std.testing.expect(title.len > 0);
    try std.testing.expectEqual(title.len, std.mem.trim(u8, title, notice_space).len);
    const start = @intFromPtr(title.ptr) - @intFromPtr(text.ptr);
    try std.testing.expect(start + title.len <= text.len);
    if (!std.unicode.utf8ValidateSlice(title)) return;
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try acp_types.writeNotice(&out.writer, "info", title);
    // One frame line, and a client reads back the same title.
    try std.testing.expect(std.mem.findScalar(u8, out.written(), '\n') == null);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.written(), .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(title, parsed.value.object.get("title").?.string);
}

test "a notice title is trimmed text or none on fuzzed text" {
    try std.testing.fuzz({}, fuzzNoticeTitle, .{
        .corpus = &(@import("fuzz_seed").slices(.{
            "",
            "\n",
            "\n\n↻ Restarted the answer\n\n",
            "[context]",
            "[context] \t\r\n",
            "The model stopped without a reply (provider reason: \"\\\x01\x7f). Asking it to continue.",
        }) ++ @import("fuzz_corpus").acp_notice_title.*),
    });
}

test "every saved input of the acp_notice_title fuzz target starts with the length of the bytes it holds, within its buffer" {
    try @import("fuzz_seed").expectSavedSlicesWithin(@import("fuzz_corpus").acp_notice_title, acp_notice_title_buffer_bytes);
}

const AgentMessageKind = enum {
    assistant,
    operational,
};

/// How the agent text a request sent so far ends. A client without notices
/// reads fx's notice as agent text, and many join every message into one
/// text, so a notice is its own paragraph between the text before it and the
/// text after it (`AcpContext.sendAgentTextPart`).
const AgentTextEnd = enum {
    none,
    open_line,
    line_break,
    blank_line,

    /// The line breaks that end text with a blank line.
    const blank_line_breaks = "\n\n".len;

    /// How the text ends once `text` follows text that ended at `end`. Text
    /// streams in chunks, so a chunk of line breaks alone adds to the line
    /// breaks before it. Line breaks before any text show nothing. A `\r\n`
    /// counts as one line break, and a lone `\r` changes nothing.
    fn after(end: AgentTextEnd, text: []const u8) AgentTextEnd {
        if (text.len == 0) return end;
        const rest = std.mem.trimEnd(u8, text, "\r\n");
        const breaks = std.mem.count(u8, text[rest.len..], "\n");
        if (rest.len == 0) return if (breaks == 0) end else switch (end) {
            .none => .none,
            .open_line => if (breaks == 1) .line_break else .blank_line,
            .line_break, .blank_line => .blank_line,
        };
        return switch (breaks) {
            0 => .open_line,
            1 => .line_break,
            else => .blank_line,
        };
    }

    /// What goes before the next text so that it starts a new paragraph.
    fn paragraphBreak(end: AgentTextEnd) []const u8 {
        return switch (end) {
            .none, .blank_line => "",
            .line_break => "\n",
            .open_line => "\n\n",
        };
    }
};

/// How much of a notice's text to keep so that it ends with at most a blank
/// line, with `\r\n` as one line break.
fn keptForBlankLine(text: []const u8) usize {
    var end = std.mem.trimEnd(u8, text, "\r\n").len;
    var breaks: usize = 0;
    while (end < text.len and breaks < AgentTextEnd.blank_line_breaks) : (end += 1) {
        if (text[end] == '\n') breaks += 1;
    }
    return end;
}

/// What a turn reads of the session's model route.
const RouteView = struct {
    provider: model_provider.ProviderId,
    model: []const u8,
    turn_settings: AgentTurnSettings,
};

/// The sign-in one tool call sends. A refresh publishes a new credential and
/// frees the server's previous one (`src/acp/server.zig` `adoptServerCredential`),
/// so a call keeps its own copy while it runs (`src/acp/prompt.zig` "a tool call
/// keeps the sign-in a refresh replaces", "a refresh and a tool call share the
/// server's sign-in"), and a subagent's turn borrows the copy its run owns.
const ToolSignIn = struct {
    api_key: []const u8,
    credential_source: ?types.CredentialSource,
    account_id: ?[]const u8,
    gateway_team: ?[]const u8,
};

/// What a subagent's turn reads of the session's model route, copied under
/// `subagent_authority_mutex` when the turn starts, with its model catalog.
/// `session/set_config_option` sets the route under the same lock and frees
/// what it held: the model, the key, the account, the team and the catalog.
/// A turn that kept pointers into the session would read freed memory, so it
/// reads this copy, which a later switch leaves as it was. A switch does not
/// move a subagent that exists: it keeps the provider and model it was
/// created with, and a subagent created after the switch takes the new ones.
const ModelRoute = struct {
    provider: model_provider.ProviderId,
    model: []u8,
    /// The session's turn settings when the subagent's turn started; its
    /// lists borrow the server's.
    turn_settings: AgentTurnSettings,
    credential_source: ?types.CredentialSource,
    api_key: []u8,
    credential_refresh_after_ms: ?i64,
    account_id: ?[]u8,
    gateway_team: ?[]u8,
    resolver: gateway_provider.CapabilityResolver,

    /// Copies the active session's route. Call with `subagent_authority_mutex` held.
    fn take(alloc: Allocator, state: *const server.ServerState, active: *const server.ActiveSessionState) Allocator.Error!ModelRoute {
        const model = try alloc.dupe(u8, active.model);
        errdefer alloc.free(model);
        const api_key = try alloc.dupe(u8, active.api_key);
        errdefer secret.zeroAndFree(alloc, api_key);
        const account_id: ?[]u8 = if (active.account_id) |value| try alloc.dupe(u8, value) else null;
        errdefer if (account_id) |value| alloc.free(value);
        const gateway_team: ?[]u8 = if (state.gateway_team) |value| try alloc.dupe(u8, value) else null;
        errdefer if (gateway_team) |value| alloc.free(value);
        var resolver = try state.capability_resolver.snapshot(alloc);
        errdefer resolver.deinit(alloc);
        return .{
            .provider = active.provider,
            .model = model,
            .turn_settings = active.turn_settings,
            .credential_source = active.credential_source,
            .api_key = api_key,
            .credential_refresh_after_ms = active.credential_refresh_after_ms,
            .account_id = account_id,
            .gateway_team = gateway_team,
            .resolver = resolver,
        };
    }

    fn deinit(self: *ModelRoute, alloc: Allocator) void {
        self.resolver.deinit(alloc);
        if (self.gateway_team) |value| alloc.free(value);
        if (self.account_id) |value| alloc.free(value);
        secret.zeroAndFree(alloc, self.api_key);
        alloc.free(self.model);
        self.* = undefined;
    }
};

/// Gives each `session/prompt` its own id for remote setup's decline marks.
/// It is not the trace's turn counter, which the worker uses, so tracing is unchanged.
var prompt_turn_ids = std.atomic.Value(u64).init(0);

fn nextPromptTurnId() u64 {
    // WASM has no 64-bit atomics. A WASM host never runs remote setup (A4), so one id is enough.
    if (comptime std_builtin.target.os.tag == .wasi) return 1;
    return prompt_turn_ids.fetchAdd(1, .seq_cst) + 1;
}

const AcpContext = struct {
    alloc: Allocator,
    state: *server.ServerState,
    session_id: []const u8,
    /// The turn of this `session/prompt` request (spec U4 decline marks).
    user_turn_id: u64 = 0,
    /// Tool-call IDs already announced with a pending update, and where each
    /// card stands. Keys are owned copies of provider call ids so the ID
    /// stays stable from permission review through execution, and are freed
    /// only in `deinitPublishedToolCalls` at turn end (`RULES.md` R3.9).
    published_tool_calls: collections.StringArrayMap(PublishedToolCall) = .empty,
    published_tool_calls_mutex: std.Io.Mutex = .init,
    /// Calls whose command output ended partway through a character. A
    /// command's worker thread sends its output, and keeps sending after
    /// `yield_time_ms` while the turn goes on, so this list has its own lock.
    /// The output path never touches `published_tool_calls`. A card's final
    /// update takes `command_output_mutex` and then, once it is released,
    /// `published_tool_calls_mutex`; no code holds one while it takes the other.
    command_output_tails: std.ArrayList(CommandOutputTail) = .empty,
    command_output_mutex: std.Io.Mutex = .init,
    /// fork(byok): the newest output of each Unified Exec card, for ACP's
    /// replace-semantics `content`, and what of it no update carried yet.
    /// Keys borrow `published_tool_calls` keys. Guarded by
    /// `command_output_mutex`.
    command_output_previews: std.StringHashMapUnmanaged(exec_output_preview.Preview) = .empty,
    /// fork(byok): one terminal update per Unified Exec card, merged from
    /// the lifecycle's final title and the transport's result, either of
    /// which may arrive first. Keys borrow `published_tool_calls` keys.
    /// Its lock nests no other ACP lock.
    tool_terminals: std.StringHashMapUnmanaged(AcpToolTerminal) = .empty,
    tool_terminals_mutex: std.Io.Mutex = .init,
    published_tool_calls_cond: std.Io.Condition = .init,
    on_pending_wait: if (std_builtin.is_test) ?*const fn (?*anyopaque) void else void = if (std_builtin.is_test) null else {},
    on_pending_wait_ctx: if (std_builtin.is_test) ?*anyopaque else void = if (std_builtin.is_test) null else {},
    message_id: acp_types.MessageIdBuffer = undefined,
    message_kind: ?AgentMessageKind = null,
    text_end: AgentTextEnd = .none,
    /// The last agent text with more than line breaks in it was fx's notice,
    /// so the text after it starts a new paragraph.
    after_notice: bool = false,
    stop_reason: acp_types.StopReason = .end_turn,
    /// The request ended on fx's content-filter status: the filter blocked
    /// the reply and every resend of it.
    content_filter_blocked: bool = false,
    /// finalizeTurn saw fx keep this failed turn in its history. A stop after
    /// that, such as a content-filter block, keeps end_turn instead of refusal
    /// (`applyRefusalStopReason`).
    turn_kept: bool = false,
    /// A turn of this request, not a compacted summary, reached the session's
    /// history, so a native resume's taken copy of the stopped turn is no
    /// longer the only one in memory.
    history_committed: bool = false,
    auto_classifier: permission_auto_classifier.Classifier =
        permission_auto_classifier.Classifier.disabled(),
    /// Mode and permission policy captured at prompt dispatch so mid-turn
    /// session/set_mode changes never mutate a running turn.
    captured_mode: ?[]const u8 = null,
    captured_permission_mode: ?PermissionMode = null,
    /// fork(byok): bash-first preference captured with the prompt, so a
    /// mid-turn toggle applies only to the next turn.
    bash_first: types.BashFirstPreference = .auto,
    current_prompt_input: ?*ParsedPromptInput = null,
    observer: ?*observation.Observer = null,
    /// The web host's steering as this turn saw it: open at least once, and
    /// closed by the turn itself at its finalizing boundary. Steering that
    /// was open and that the host closed is the user's cancel; a host that
    /// never opened steering cancels nothing this way.
    saw_host_steering_open: bool = false,
    closed_host_steering: bool = false,
    /// The model route a subagent's turn reads, copied under the authority
    /// lock when it starts. Null for a prompt's own context, which reads the
    /// session's: a prompt and a switch of the provider never overlap.
    route: ?*ModelRoute = null,

    /// What this turn reads of the session's model route.
    fn routeView(self: *const AcpContext, session: *const server.ActiveSessionState) RouteView {
        if (self.route) |route| return .{
            .provider = route.provider,
            .model = route.model,
            .turn_settings = route.turn_settings,
        };
        return .{
            .provider = session.provider,
            .model = session.model,
            .turn_settings = session.turn_settings,
        };
    }

    /// The capability resolver this turn reads: a subagent's own copy, or the server's.
    fn capabilityResolver(self: *AcpContext) *gateway_provider.CapabilityResolver {
        if (self.route) |route| return &route.resolver;
        return &self.state.capability_resolver;
    }

    /// Frees the turn's tool-call state. It first detaches the turn from its
    /// commands' output, so no output reaches a freed turn, then sends each
    /// call's held character escaped, as a finished call's output would, and
    /// frees the published cards.
    fn deinitPublishedToolCalls(self: *AcpContext) void {
        const io = io_mod.getIo();
        // Before any ACP lock: a forwarded call holds its entry's output lock
        // while it waits for `command_output_mutex`.
        self.state.managed_executions.detachOutputContext(@ptrCast(self));
        self.flushToolTerminals() catch |err| {
            debug_trace.logf("acp", "exec terminal updates not sent at turn end err={s}", .{@errorName(err)});
        };
        {
            self.tool_terminals_mutex.lockUncancelable(io);
            defer self.tool_terminals_mutex.unlock(io);
            var terminals = self.tool_terminals.valueIterator();
            while (terminals.next()) |terminal| terminal.deinit(self.alloc);
            self.tool_terminals.deinit(self.alloc);
            self.tool_terminals = .empty;
        }
        {
            self.command_output_mutex.lockUncancelable(io);
            defer self.command_output_mutex.unlock(io);
            var previews = self.command_output_previews.valueIterator();
            while (previews.next()) |preview| preview.deinit(self.alloc);
            self.command_output_previews.deinit(self.alloc);
            self.command_output_previews = .empty;
        }
        {
            self.published_tool_calls_mutex.lockUncancelable(io);
            defer self.published_tool_calls_mutex.unlock(io);
            var keys = self.published_tool_calls.keyIterator();
            while (keys.next()) |key| self.alloc.free(key.*);
            self.published_tool_calls.deinit(self.alloc);
        }
        // Taken only after the card lock is released, so the two never nest.
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        while (self.command_output_tails.pop()) |popped| {
            var tail = popped;
            defer self.alloc.free(tail.call_id);
            for (&tail.streams.values) |*output| {
                if (output.pending_len == 0) continue;
                const text = output.finish(self.alloc) catch |err| {
                    debug_trace.logf("acp", "held command output dropped at turn end call_id={s} err={s}", .{ tail.call_id, @errorName(err) });
                    continue;
                };
                defer self.alloc.free(text);
                self.sendToolCallOutputText(tail.call_id, text) catch |err| {
                    debug_trace.logf("acp", "held command output not sent at turn end call_id={s} err={s}", .{ tail.call_id, @errorName(err) });
                };
            }
        }
        self.command_output_tails.deinit(self.alloc);
    }

    fn hasPublishedToolCall(self: *AcpContext, tool_call_id: []const u8) bool {
        self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
        defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
        const entry = self.published_tool_calls.get(tool_call_id) orelse return false;
        return entry.state == .published;
    }

    fn awaitPublishedToolCallLocked(self: *AcpContext, call_id: []const u8) !?[]const u8 {
        while (self.published_tool_calls.getEntry(call_id)) |entry| {
            switch (entry.value_ptr.state) {
                .announcing => {
                    if (comptime std_builtin.is_test) {
                        if (self.on_pending_wait) |hook| hook(self.on_pending_wait_ctx);
                    }
                    self.published_tool_calls_cond.waitUncancelable(io_mod.getIo(), &self.published_tool_calls_mutex);
                },
                .published => return entry.key_ptr.*,
                .failed => return entry.value_ptr.err,
            }
        }
        return null;
    }

    fn sendUpdate(self: *AcpContext, update_json: []const u8) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeSessionUpdate(&out.writer, self.session_id, update_json);
        try self.state.writer.writeNotification(self.alloc, "session/update", out.writer.buffered());
    }

    fn assistantMessageId(self: *AcpContext) []const u8 {
        return self.messageId(.assistant);
    }

    fn operationalMessageId(self: *AcpContext) []const u8 {
        return self.messageId(.operational);
    }

    fn messageId(self: *AcpContext, kind: AgentMessageKind) []const u8 {
        if (self.message_kind != kind) {
            _ = acp_types.generateMessageId(&self.message_id);
            self.message_kind = kind;
        }
        return &self.message_id;
    }

    /// fx's own text that stays in the conversation, such as why a turn
    /// failed or stopped, starts a line of its own in the agent text. For a
    /// client that shows notices, the line break before it can go out with a
    /// notice, as before the Ultrafast notice, so the agent text's line can
    /// still be open.
    fn sendOwnText(self: *AcpContext, message_id: []const u8, text: []const u8) !void {
        if (text.len > 0 and text[0] != '\n' and self.text_end == .open_line) try self.sendAgentText(message_id, "\n");
        try self.sendAgentText(message_id, text);
    }

    fn sendAgentText(self: *AcpContext, message_id: []const u8, text: []const u8) !void {
        try self.sendAgentTextPart(message_id, text, .text);
    }

    /// fx's notice as agent text, for a client without notices.
    fn sendNoticeAsText(self: *AcpContext, message_id: []const u8, text: []const u8) !void {
        try self.sendAgentTextPart(message_id, text, .notice);
    }

    fn sendAgentTextPart(self: *AcpContext, message_id: []const u8, text: []const u8, part: enum { text, notice }) !void {
        const plain = try stripAnsiAlloc(self.alloc, text);
        defer if (plain.ptr != text.ptr) self.alloc.free(plain);
        const content = std.mem.trimStart(u8, plain, "\r\n");
        const leading = plain[0 .. plain.len - content.len];
        // Line breaks alone start no paragraph: they only add to how the text
        // ends. fx sets the line breaks around its notice itself, so the
        // notice sits one blank line from the text around it, however the
        // agent loop framed it: a notice drops the line breaks it starts
        // with, ends with at most a blank line, and a part of only line
        // breaks sends no more than the text needs for a blank line.
        const lead = if (content.len == 0)
            ""
        else if (part == .notice)
            self.text_end.paragraphBreak()
        else if (self.after_notice)
            self.text_end.after(leading).paragraphBreak()
        else
            "";
        const body = switch (part) {
            .text => plain,
            .notice => if (content.len == 0)
                plain[0..@min(plain.len, self.text_end.paragraphBreak().len)]
            else
                content[0..keptForBlankLine(content)],
        };
        const chunk = if (lead.len == 0) body else try std.mem.concat(self.alloc, u8, &.{ lead, body });
        defer if (lead.len > 0) self.alloc.free(chunk);
        // A part that sends no chunk has no text, so it leaves the text's
        // end as it was.
        const sent = acp_types.ChunkText.of(chunk) orelse return;
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeAgentMessageChunk(&out.writer, message_id, sent);
        try self.sendUpdate(out.writer.buffered());
        self.text_end = self.text_end.after(chunk);
        if (content.len > 0) self.after_notice = part == .notice;
    }

    /// A notice the client shows outside the conversation (ACP v1). Text
    /// that is only whitespace sends nothing.
    fn sendNotice(self: *AcpContext, severity: NoticeSeverity, text: []const u8) !void {
        const plain = try stripAnsiAlloc(self.alloc, text);
        defer if (plain.ptr != text.ptr) self.alloc.free(plain);
        const title = noticeTitle(plain) orelse return;
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeNotice(&out.writer, @tagName(severity), title);
        try self.sendUpdate(out.writer.buffered());
    }

    fn sendModelRecoveryStatus(
        self: *AcpContext,
        status: types.RouteRecoveryStatus,
    ) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeModelRecoveryInfoUpdate(&out.writer, status);
        try self.sendUpdate(out.writer.buffered());
    }

    fn clearModelRecoveryStatus(self: *AcpContext) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeModelRecoveryInfoUpdate(&out.writer, null);
        try self.sendUpdate(out.writer.buffered());
    }

    /// Makes a stop after a failed turn refused, unless fx kept that turn: a
    /// kept turn stays end_turn, so ACP keeps it in the next prompt
    /// (`tests/tla/acp/AcpStopReasons.tla` RefusalLeavesTurnOut).
    fn applyRefusalStopReason(self: *AcpContext) void {
        if (!self.turn_kept) self.stop_reason = .refused;
    }

    /// Tells the user to change the request after the content filter blocked
    /// the reply. The notice stays for a kept turn, since it says why the reply
    /// stopped; only the stop reason differs.
    fn refuseAfterContentFilter(self: *AcpContext) void {
        self.applyRefusalStopReason();
        self.sendOwnText(self.operationalMessageId(), content_filter_refusal_text) catch |err| {
            debug_trace.logf("acp", "content filter refusal text not sent err={s}", .{@errorName(err)});
        };
    }

    fn sendToolCallPending(self: *AcpContext, arena: Allocator, call: ToolCall) ![]const u8 {
        {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
            if (try self.awaitPublishedToolCallLocked(call.id)) |published| return published;
        }
        const registry = self.toolRegistry();
        // A toolbox run shows as the tool it runs.
        const shown = try tool_call_presentation.shownCall(arena, call);
        const presentation = try tool_call_presentation.describeToolCall(registry, arena, shown);
        const name = acpToolName(shown.name);
        const kind = mapToolKind(name);
        const masked_arguments = try agent_execution_memory.redactToolArgumentsJson(
            arena,
            shown.name,
            shown.arguments_json,
        );
        defer arena.free(masked_arguments);
        var parsed_arguments: ?std.json.Parsed(std.json.Value) = std.json.parseFromSlice(
            std.json.Value,
            arena,
            masked_arguments,
            .{},
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => null,
        };
        defer if (parsed_arguments) |*parsed| parsed.deinit();
        const raw_input = if (parsed_arguments) |*parsed| parsed.value else null;

        // A check for another agent's call says whose it is, so main's screen
        // never shows it as main's own.
        var titled: std.Io.Writer.Allocating = .init(arena);
        defer titled.deinit();
        const title = if (subagentCardAgent(call.id)) |agent| blk: {
            titled.writer.print("{s}: {s}", .{ agent, presentation.title }) catch return error.OutOfMemory;
            break :blk titled.writer.buffered();
        } else presentation.title;

        var tool_update_out: std.Io.Writer.Allocating = .init(arena);
        defer tool_update_out.deinit();
        acp_types.writeToolCall(&tool_update_out.writer, call.id, name, title, kind, .pending, raw_input, presentation.meta) catch return error.OutOfMemory;
        var session_update_out: std.Io.Writer.Allocating = .init(arena);
        defer session_update_out.deinit();
        acp_types.writeSessionUpdate(&session_update_out.writer, self.session_id, tool_update_out.writer.buffered()) catch return error.OutOfMemory;

        const card_state: ToolCallCard = if (tool_presentation.isProviderSearchAlias(call.name))
            .awaiting_provider_terminal
        else
            .open;
        const owned_id = blk: {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
            if (try self.awaitPublishedToolCallLocked(call.id)) |published| return published;
            try self.published_tool_calls.ensureUnusedCapacity(self.alloc, 1);
            const id_copy = try self.alloc.dupe(u8, call.id);
            self.published_tool_calls.putAssumeCapacity(id_copy, .{
                .card = card_state,
                .state = .announcing,
                .exec_presentation = isUnifiedExecToolName(shown.name),
            });
            break :blk id_copy;
        };

        if (self.state.writer.writeNotification(self.alloc, "session/update", session_update_out.writer.buffered())) |_| {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            if (self.published_tool_calls.getPtr(owned_id)) |entry| entry.state = .published;
            self.published_tool_calls_cond.broadcast(io_mod.getIo());
            self.published_tool_calls_mutex.unlock(io_mod.getIo());
            return owned_id;
        } else |err| {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            if (self.published_tool_calls.getPtr(owned_id)) |entry| {
                entry.state = .failed;
                entry.err = err;
            }
            self.published_tool_calls_cond.broadcast(io_mod.getIo());
            self.published_tool_calls_mutex.unlock(io_mod.getIo());
            return err;
        }
    }

    fn sendProviderTerminal(
        self: *AcpContext,
        tool_call_id: []const u8,
        outcome: types.ToolOutcome,
        result: ?[]const u8,
    ) !void {
        const card = blk: {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
            const entry = self.published_tool_calls.get(tool_call_id) orelse return;
            if (entry.state != .published) return;
            break :blk entry.card;
        };
        if (card != .awaiting_provider_terminal) return;
        const status = providerTerminalStatus(outcome.kind) orelse return;

        const detail = if (self.state.cfg.minimalKernel()) result else null;
        switch (status) {
            .completed => try self.sendToolCallCompletedWithCommandResult(tool_call_id, detail orelse "Web search completed", null),
            .failed => try self.sendToolCallErrorWithCommandResult(tool_call_id, detail orelse "Web search failed", null),
            .pending, .in_progress => unreachable,
        }
    }

    fn finalUpdateSent(self: *AcpContext, tool_call_id: []const u8) bool {
        self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
        defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
        const entry = self.published_tool_calls.get(tool_call_id) orelse return false;
        return entry.state == .published and entry.card == .finished;
    }

    fn markCardFinished(self: *AcpContext, tool_call_id: []const u8) void {
        self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
        defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
        if (self.published_tool_calls.getPtr(tool_call_id)) |entry| {
            if (entry.state == .published) entry.card = .finished;
        }
    }

    /// Sends a final failed update for every announced card that never got
    /// one. A cancel can stop a step before some of its calls run, and a
    /// failed or paused turn can end with a provider search still announced,
    /// so the turn's end is the last point where the client can learn that.
    fn finishOpenToolCalls(self: *AcpContext, text: []const u8) void {
        // An exec card whose result or title arrived sends what it has.
        self.flushToolTerminals() catch |err| {
            debug_trace.logf("acp", "exec terminal updates not sent err={s}", .{@errorName(err)});
        };
        var open_ids: std.ArrayList([]const u8) = .empty;
        defer open_ids.deinit(self.alloc);
        {
            self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
            defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
            var cards = self.published_tool_calls.iterator();
            while (cards.next()) |entry| {
                if (entry.value_ptr.state != .published or entry.value_ptr.card == .finished) continue;
                open_ids.append(self.alloc, entry.key_ptr.*) catch |err| {
                    debug_trace.logf("acp", "tool call card finish list truncated call_id={s} err={s}", .{ entry.key_ptr.*, @errorName(err) });
                    break;
                };
            }
        }
        for (open_ids.items) |call_id| {
            self.sendToolCallError(call_id, text) catch |err| {
                debug_trace.logf("acp", "tool call card left open call_id={s} err={s}", .{ call_id, @errorName(err) });
            };
        }
    }

    /// Shows a subagent's report on the call that sent its work, after that
    /// call's own result.
    fn sendReportUpdate(self: *AcpContext, tool_call_id: []const u8, text: []const u8) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallUpdate(&out.writer, tool_call_id, .completed, text);
        try self.sendUpdate(out.writer.buffered());
    }

    fn sendToolCallProgressText(self: *AcpContext, tool_call_id: []const u8, text: ?[]const u8) !void {
        const plain = if (text) |value| try stripAnsiAlloc(self.alloc, value) else null;
        defer if (plain) |value| if (text) |original| {
            if (value.ptr != original.ptr) self.alloc.free(value);
        };
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallUpdate(&out.writer, tool_call_id, .in_progress, plain);
        try self.sendUpdate(out.writer.buffered());
    }

    fn sendToolCallOutputText(self: *AcpContext, tool_call_id: []const u8, text: []const u8) !void {
        const plain = try stripAnsiAlloc(self.alloc, text);
        defer if (plain.ptr != text.ptr) self.alloc.free(plain);
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallContentUpdate(&out.writer, tool_call_id, plain);
        try self.sendUpdate(out.writer.buffered());
    }

    fn sendWebSearchProgress(self: *AcpContext, tool_call_id: []const u8, progress: types.WebSearchProgress) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try writeWebSearchProgressUpdate(self.alloc, &out.writer, tool_call_id, progress);
        try self.sendUpdate(out.writer.buffered());
    }

    fn sendWebFetchProgress(self: *AcpContext, tool_call_id: []const u8, progress: types.WebFetchProgress) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try writeWebFetchProgressUpdate(self.alloc, &out.writer, tool_call_id, progress);
        try self.sendUpdate(out.writer.buffered());
    }

    /// Sends one chunk of a command's output as content, holding back a
    /// character the chunk cuts off. Runs on the command's worker thread.
    /// No status: a yielded `run` can print after its card completed, and a status would reopen it.
    fn sendCommandOutput(self: *AcpContext, call_id: []const u8, stream: command_output_content.Stream, chunk: []const u8) !void {
        const io = io_mod.getIo();
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        const held = self.commandOutputTailIndex(call_id);
        if (held == null and std.unicode.utf8ValidateSlice(chunk)) return self.sendToolCallOutputText(call_id, chunk);
        const index = held orelse index: {
            const owned_id = try self.alloc.dupe(u8, call_id);
            errdefer self.alloc.free(owned_id);
            try self.command_output_tails.append(self.alloc, .{ .call_id = owned_id });
            break :index self.command_output_tails.items.len - 1;
        };
        const tail = &self.command_output_tails.items[index];
        const text = try tail.streams.getPtr(stream).append(self.alloc, chunk);
        defer self.alloc.free(text);
        if (!tail.held()) self.alloc.free(self.command_output_tails.swapRemove(index).call_id);
        if (text.len > 0) try self.sendToolCallOutputText(call_id, text);
    }

    /// Sends what a call's command output held back, escaped, once its
    /// output ends or its card gets its final update. A yielded command that
    /// still runs keeps its held character: its next bytes complete it, and
    /// `deinitPublishedToolCalls` sends what is left at the turn's end.
    fn finishCommandOutput(self: *AcpContext, call_id: []const u8) !void {
        if (self.state.managed_executions.commandRunningForOutputContext(@ptrCast(self), call_id)) return;
        const io = io_mod.getIo();
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        const index = self.commandOutputTailIndex(call_id) orelse return;
        var tail = self.command_output_tails.swapRemove(index);
        defer self.alloc.free(tail.call_id);
        for (&tail.streams.values) |*output| {
            if (output.pending_len == 0) continue;
            const text = try output.finish(self.alloc);
            defer self.alloc.free(text);
            try self.sendToolCallOutputText(call_id, text);
        }
    }

    /// Caller holds `command_output_mutex`.
    fn commandOutputTailIndex(self: *const AcpContext, call_id: []const u8) ?usize {
        for (self.command_output_tails.items, 0..) |tail, index| {
            if (std.mem.eql(u8, tail.call_id, call_id)) return index;
        }
        return null;
    }

    /// fork(byok): the stable id of a published Unified Exec card.
    fn execCardId(self: *AcpContext, tool_call_id: []const u8) ?[]const u8 {
        self.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
        defer self.published_tool_calls_mutex.unlock(io_mod.getIo());
        const entry = self.published_tool_calls.getEntry(tool_call_id) orelse return null;
        if (entry.value_ptr.state != .published or !entry.value_ptr.exec_presentation) return null;
        return entry.key_ptr.*;
    }

    /// fork(byok): keeps a chunk of an exec card's output in its preview
    /// and sends nothing; the drain tick (`refreshCommandOutputPreview`) and
    /// the card's end (`finishCommandOutputPreview`) send it.
    fn appendCommandOutput(
        self: *AcpContext,
        stable_id: []const u8,
        stream: command_output_content.Stream,
        chunk: []const u8,
    ) !void {
        const io = io_mod.getIo();
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        const entry = try self.command_output_previews.getOrPut(self.alloc, stable_id);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        try entry.value_ptr.append(self.alloc, stream, chunk);
    }

    /// fork(byok): sends an exec card's new output when it is due
    /// (`exec_output_preview.refreshDue`) at `now_ms`, the drain tick's
    /// clock. A failed send is still stamped, so the next try waits an
    /// interval, and its text stays unsent.
    fn refreshCommandOutputPreview(self: *AcpContext, call_id: []const u8, now_ms: u64) !void {
        const io = io_mod.getIo();
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        const entry = self.command_output_previews.getEntry(call_id) orelse return;
        const preview = entry.value_ptr;
        if (!exec_output_preview.refreshDue(preview.unsent_len, preview.last_update_ms, now_ms)) return;
        self.sendCommandOutputPreview(entry.key_ptr.*, preview) catch |err| {
            preview.markUpdate(now_ms, false);
            return err;
        };
        preview.markUpdate(now_ms, true);
    }

    /// fork(byok): one output update with the card's preview and the text
    /// added since its previous update. Caller holds `command_output_mutex`.
    fn sendCommandOutputPreview(self: *AcpContext, tool_call_id: []const u8, preview: *const exec_output_preview.Preview) !void {
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeCommandOutputUpdate(
            &out.writer,
            tool_call_id,
            @tagName(preview.newest_stream),
            preview.unsent(),
            preview.bytes.items,
            preview.truncated,
        );
        try self.sendUpdate(out.writer.buffered());
    }

    /// Sends what the card's preview has not sent, with what the decoders
    /// held back, and drops the preview.
    fn finishCommandOutputPreview(self: *AcpContext, stable_id: []const u8) !void {
        const io = io_mod.getIo();
        self.command_output_mutex.lockUncancelable(io);
        defer self.command_output_mutex.unlock(io);
        const preview = self.command_output_previews.getPtr(stable_id) orelse return;
        defer {
            if (self.command_output_previews.fetchRemove(stable_id)) |removed| {
                var owned = removed.value;
                owned.deinit(self.alloc);
            }
        }
        try preview.finish(self.alloc);
        if (preview.unsent_len > 0) try self.sendCommandOutputPreview(stable_id, preview);
    }

    /// fork(byok): the card's last output update before its terminal one.
    /// That frame is display only, and the terminal update that follows
    /// replaces the card's content, so a failure is traced and dropped
    /// rather than holding back the result.
    fn flushCommandOutputPreview(self: *AcpContext, stable_id: []const u8) void {
        self.finishCommandOutputPreview(stable_id) catch |err| {
            debug_trace.logf("acp", "exec card output flush failed err={s}", .{@errorName(err)});
        };
    }

    fn sendToolCallTerminalPresentation(
        self: *AcpContext,
        stable_id: []const u8,
        outcome: types.ToolOutcome,
    ) !void {
        const plain = try stripAnsiAlloc(self.alloc, outcome.summary);
        defer if (plain.ptr != outcome.summary.ptr) self.alloc.free(plain);
        const owned_title = try self.alloc.dupe(u8, plain);
        const status: acp_types.ToolCallStatus = switch (outcome.kind) {
            .completed, .deferred => .completed,
            .denied, .cancelled, .failed => .failed,
        };
        const io = io_mod.getIo();
        var emitted = false;
        {
            self.tool_terminals_mutex.lockUncancelable(io);
            defer self.tool_terminals_mutex.unlock(io);
            const entry = self.tool_terminals.getOrPut(self.alloc, stable_id) catch |err| {
                self.alloc.free(owned_title);
                return err;
            };
            if (!entry.found_existing) entry.value_ptr.* = .{};
            if (entry.value_ptr.emitted) {
                self.alloc.free(owned_title);
                return;
            }
            if (entry.value_ptr.title) |old| self.alloc.free(@constCast(old));
            entry.value_ptr.title = owned_title;
            entry.value_ptr.lifecycle_status = status;
            emitted = try self.publishToolTerminal(stable_id, entry.value_ptr, false);
        }
        if (emitted) self.markCardFinished(stable_id);
    }

    fn stageToolTerminalResult(
        self: *AcpContext,
        stable_id: []const u8,
        status: acp_types.ToolCallStatus,
        content_text: ?[]const u8,
        command_result_json: ?[]const u8,
    ) !void {
        const owned_content = if (content_text) |value| try self.alloc.dupe(u8, value) else null;
        const owned_command_result = if (command_result_json) |value|
            self.alloc.dupe(u8, value) catch |err| {
                if (owned_content) |owned| self.alloc.free(owned);
                return err;
            }
        else
            null;

        const io = io_mod.getIo();
        var emitted = false;
        {
            self.tool_terminals_mutex.lockUncancelable(io);
            defer self.tool_terminals_mutex.unlock(io);
            const entry = self.tool_terminals.getOrPut(self.alloc, stable_id) catch |err| {
                if (owned_content) |value| self.alloc.free(value);
                if (owned_command_result) |value| self.alloc.free(value);
                return err;
            };
            if (!entry.found_existing) entry.value_ptr.* = .{};
            if (entry.value_ptr.emitted) {
                if (owned_content) |value| self.alloc.free(value);
                if (owned_command_result) |value| self.alloc.free(value);
                return;
            }
            if (entry.value_ptr.content_text) |old| self.alloc.free(@constCast(old));
            if (entry.value_ptr.command_result_json) |old| self.alloc.free(@constCast(old));
            entry.value_ptr.content_text = owned_content;
            entry.value_ptr.command_result_json = owned_command_result;
            entry.value_ptr.result_status = status;
            emitted = try self.publishToolTerminal(stable_id, entry.value_ptr, false);
        }
        if (emitted) self.markCardFinished(stable_id);
    }

    /// Caller holds `tool_terminals_mutex`. Whether this call sent it.
    fn publishToolTerminal(
        self: *AcpContext,
        stable_id: []const u8,
        terminal: *AcpToolTerminal,
        force: bool,
    ) !bool {
        if (terminal.emitted) return false;
        if (terminal.lifecycle_status == null and terminal.result_status == null) return false;
        if (!force and (terminal.lifecycle_status == null or terminal.result_status == null)) return false;
        const status: acp_types.ToolCallStatus = if (terminal.lifecycle_status == .failed or
            terminal.result_status == .failed)
            .failed
        else
            terminal.lifecycle_status orelse terminal.result_status.?;
        const content = if (terminal.content_text) |text| try stripAnsiAlloc(self.alloc, text) else null;
        defer if (content) |value| if (value.ptr != terminal.content_text.?.ptr) self.alloc.free(value);
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallTerminalUpdate(
            &out.writer,
            stable_id,
            status,
            terminal.title,
            content,
            terminal.command_result_json,
        );
        try self.sendUpdate(out.writer.buffered());
        terminal.emitted = true;
        return true;
    }

    fn flushToolTerminals(self: *AcpContext) !void {
        var finished: std.ArrayList([]const u8) = .empty;
        defer finished.deinit(self.alloc);
        {
            const io = io_mod.getIo();
            self.tool_terminals_mutex.lockUncancelable(io);
            defer self.tool_terminals_mutex.unlock(io);
            var entries = self.tool_terminals.iterator();
            while (entries.next()) |entry| {
                if (try self.publishToolTerminal(entry.key_ptr.*, entry.value_ptr, true)) {
                    try finished.append(self.alloc, entry.key_ptr.*);
                }
            }
        }
        for (finished.items) |id| self.markCardFinished(id);
    }

    fn sendToolCallCompletedWithCommandResult(self: *AcpContext, tool_call_id: []const u8, result_text: ?[]const u8, command_result_json: ?[]const u8) !void {
        if (self.execCardId(tool_call_id)) |stable_id| {
            self.flushCommandOutputPreview(stable_id);
            return self.stageToolTerminalResult(stable_id, .completed, result_text, command_result_json);
        }
        try self.finishCommandOutput(tool_call_id);
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallUpdateWithCommandResult(&out.writer, tool_call_id, .completed, result_text, command_result_json);
        try self.sendUpdate(out.writer.buffered());
        self.markCardFinished(tool_call_id);
    }

    fn sendToolCallError(self: *AcpContext, tool_call_id: []const u8, err_text: []const u8) !void {
        try self.sendToolCallErrorWithCommandResult(tool_call_id, err_text, null);
    }

    fn sendToolCallErrorWithCommandResult(self: *AcpContext, tool_call_id: []const u8, err_text: []const u8, command_result_json: ?[]const u8) !void {
        if (self.execCardId(tool_call_id)) |stable_id| {
            self.flushCommandOutputPreview(stable_id);
            return self.stageToolTerminalResult(stable_id, .failed, err_text, command_result_json);
        }
        try self.finishCommandOutput(tool_call_id);
        var out: std.Io.Writer.Allocating = .init(self.alloc);
        defer out.deinit();
        try acp_types.writeToolCallUpdateWithCommandResult(&out.writer, tool_call_id, .failed, err_text, command_result_json);
        try self.sendUpdate(out.writer.buffered());
        self.markCardFinished(tool_call_id);
    }

    /// Copies the route this turn sends as `alloc`'s, in one step under the
    /// lock a refresh holds while it replaces the server's credential.
    fn toolSignIn(self: *AcpContext, alloc: Allocator) !ToolSignIn {
        self.state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
        defer self.state.subagent_authority_mutex.unlock(io_mod.getIo());
        return self.toolSignInLocked(alloc);
    }

    /// The same copy with `subagent_authority_mutex` already held. A turn with
    /// a route copies the route it owns; every other turn copies the session's
    /// sign-in the way `TurnSignIn.captureLocked` does.
    fn toolSignInLocked(self: *AcpContext, alloc: Allocator) !ToolSignIn {
        const session = if (self.state.active_session) |*active| active else unreachable;
        if (self.route) |route| {
            const api_key = try alloc.dupe(u8, route.api_key);
            errdefer secret.zeroAndFree(alloc, api_key);
            const account_id = if (route.account_id) |value| try alloc.dupe(u8, value) else null;
            errdefer if (account_id) |value| alloc.free(value);
            const gateway_team = if (route.gateway_team) |value| try alloc.dupe(u8, value) else null;
            return .{
                .api_key = api_key,
                .credential_source = route.credential_source,
                .account_id = account_id,
                .gateway_team = gateway_team,
            };
        }
        const captured = try TurnSignIn.captureLocked(alloc, self.state, session);
        return .{
            .api_key = captured.api_key,
            .credential_source = captured.credential_source,
            .account_id = captured.account_id,
            .gateway_team = captured.gateway_team,
        };
    }

    /// The tool context a call uses, whose sign-in belongs to `alloc`.
    ///
    /// The shared web search runtime is configured inside the same locked
    /// section, because a refresh publishes and re-points it under
    /// `subagent_authority_mutex` (`server.publishRefreshedCredential`): a
    /// configure after the unlock would overwrite that newer key with this
    /// older copy.
    fn toolContext(self: *AcpContext, alloc: Allocator) !tool_runtime.Context {
        self.state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
        defer self.state.subagent_authority_mutex.unlock(io_mod.getIo());
        const sign_in = try self.toolSignInLocked(alloc);
        const session = if (self.state.active_session) |*active| active else unreachable;
        const grants_copy = try types.dupePermissionGrantSlice(alloc, session.session_grants);
        const route = self.routeView(session);
        const search_route = self.state.cfg.provider_set.select(route.provider).web_search;
        // The runtime copies what it is configured with, so a lease, an
        // adoption or a switch of the model can free the slices afterwards
        // (`src/core/tooling/web_search_runtime.zig` "web search keeps its own
        // copy of what it is configured with").
        if (self.route == null) {
            const inputs: web_search_provider.Inputs = .{
                .api_key = sign_in.api_key,
                .credential_source = sign_in.credential_source,
                .gateway_team = sign_in.gateway_team,
                .account_id = sign_in.account_id,
                .worker_model = route.model,
                .gateway_retry_count = self.state.cfg.gateway_retry_count,
                .gateway_chat_url = self.state.cfg.gateway_chat_url,
            };
            // fork(byok): a route that runs `web_search` locally rebinds the
            // shared runtime to its own executor (Codex `/alpha/search`, the
            // Responses fallback); the gateway keeps its search worker.
            if (search_route.executionProvider(sessionModelCapabilities(self.state, route.provider, route.model))) |provider| {
                self.state.web_search_runtime.configureForProvider(provider, inputs);
            } else if (search_route.gateway_advertisement) {
                self.state.web_search_runtime.configure(inputs);
            }
        }
        return self.toolContextWithSignIn(sign_in, grants_copy);
    }

    /// The tool context a call uses, with a sign-in and grants slice the
    /// caller already owns: a subagent's turn passes its own route copy and an
    /// empty grants slice (overwritten by `admission.grants` in
    /// `subagent_agent_adapter.run`), which lives as long as the run and is
    /// zeroed when it ends (`ModelRoute.deinit`).
    fn toolContextWithSignIn(
        self: *AcpContext,
        sign_in: ToolSignIn,
        permission_grants: []const PermissionGrant,
    ) tool_runtime.Context {
        const session = if (self.state.active_session) |*active| active else unreachable;
        const route = self.routeView(session);
        const provider_capabilities = self.state.cfg.provider_set.select(route.provider).capabilities;
        const search_route = self.state.cfg.provider_set.select(route.provider).web_search;
        // fork(byok): a subagent's route (`self.route`) never borrows the
        // session's runtime, which is bound to the session's route.
        const local_search = self.route == null and
            search_route.executionProvider(sessionModelCapabilities(self.state, route.provider, route.model)) != null;
        const tc: tool_runtime.Context = .{
            .observer = self.observer,
            .workspace_root = self.state.workspace_root,
            .sandbox_policy = if (comptime !host_target.is_wasm) self.state.sandbox_policy else null,
            .access_scope = self.state.workspace_access.scope(self.state.workspace_root),
            .ignored_list_entries = self.state.cfg.ignored_list_entries,
            .max_list_entries = self.state.cfg.max_list_entries,
            .max_read_file_bytes = self.state.cfg.max_read_file_bytes,
            .max_read_file_lines = self.state.cfg.max_read_file_lines,
            .max_read_file_line_len = self.state.cfg.max_read_file_line_len,
            .max_command_output_bytes = self.state.cfg.max_command_output_bytes,
            .agent_settings = route.turn_settings,
            .api_key = sign_in.api_key,
            .agent_stream_provider = server.streamProviderFor(self.state, route.provider),
            .credential_source = sign_in.credential_source,
            .account_id = sign_in.account_id,
            .provider = route.provider,
            .provider_capabilities = provider_capabilities,
            .oauth_transport = self.state.cfg.gateway_provider.oauth_transport,
            .secret_store = self.state.cfg.secret_store,
            .gateway_team = sign_in.gateway_team,
            .model = route.model,
            .gateway_retry_count = self.state.cfg.gateway_retry_count,
            .gateway_chat_url = self.state.cfg.gateway_chat_url,
            .gateway_models_path = self.state.cfg.gateway_models_path,
            .agent_step_limit = session.agent_step_limit,
            .recovery_retry_budget_ms = self.state.cfg.recovery_retry_budget_ms,
            .permission_mode = self.captured_permission_mode orelse session.permission_mode,
            .permission_grants = permission_grants,
            .permission_rules = session.permission_rules,
            .tool_registry = self.toolRegistry(),
            .host_tool_provider = hostToolProvider(self.state),
            .permission_reviewer_provider = self.state.cfg.provider_set.select(route.provider).permission_reviewer,
            .auto_classifier = self.auto_classifier,
            .subagent_host = self.state.subagent_host,
            .subagent_caller_id = session.session_id,
            .user_turn_id = self.user_turn_id,
            .worker = &self.state.worker,
            .permission_prompter = if (self.state.initialized) .{
                .observer = self.observer,
                .cancel_flag = &session.cancel_flag,
                .context = @ptrCast(self),
                .request_fn = requestAcpPermission,
                .retain_grant_fn = retainAcpGrant,
                .person_answers = true,
            } else null,
            .cancel_flag = &session.cancel_flag,
            .session = &session.session_rt,
            .session_allocator = self.alloc,
            .skills_dir = if (!self.state.cfg.minimalKernel()) self.state.skills.dir else "",
            .context_limits = self.state.context_limits,
            .context_enabled = self.state.context_enabled,
            .context_registry = self.state.cfg.context_registry,
            .output_chunk_ctx = @ptrCast(self),
            .on_output_chunk = onCommandOutputChunk,
            .on_output_drained = onCommandOutputDrained,
            .session_child_capability = sessionChildCapability(session),
            .terminal_client = &self.state.terminal_client,
            .managed_executions = &self.state.managed_executions,
            .unified_exec = &self.state.unified_exec,
            .ephemeral_command_replay = self.state.managed_executions.replayStore(),
            .web_fetch_runtime = &self.state.web_fetch_runtime,
            .web_fetch_artifact_store = session.session_rt.webFetchArtifactStore(),
            .web_fetch_artifact_error = session.session_rt.webFetchArtifactError(),
            .web_search_runtime_ready = local_search,
            .web_search_backend = if (local_search or search_route.gateway_advertisement)
                self.state.web_search_runtime.dispatchBackend()
            else
                null,
            .model_capability_resolver = .{
                .ctx = @ptrCast(self),
                .resolve_fn = resolveModelCapabilities,
            },
            .model_override_resolver = .{
                .context = @ptrCast(self),
                .resolve_fn = resolveModelOverride,
            },
            .interactive = false,
            .lifecycle_view = self.state.lifecycle_view,
            .lifecycle_scope = .{
                .kind = .acp,
                .workspace_root = session.workspace_root,
                .session_id = session.session_id,
            },
            .agent_trace = .{ .kind = .main },
        };
        // fork(byok): main's own calls lend their commands the session's
        // agent. A subagent's run, and a bridge request's context, which has
        // a route of its own, lend none.
        var lent = tc;
        if (self.route == null and toolBridgeServes(self.state)) lent.tool_bridge_agent = toolBridgeAgent(self.state);
        return lent;
    }

    fn modelVisibleProjectContext(self: *const AcpContext) []const u8 {
        if (!self.state.context_enabled) return "";
        return self.state.context_snapshot.modelVisibleBytes();
    }

    fn toolRegistry(self: *const AcpContext) tool_dispatch.Registry {
        return activeToolSet(self.state).registry;
    }
};

fn activeToolSet(state: *const server.ServerState) tool_set_contract.ToolSet {
    return tool_call_presentation.activeToolSet(state);
}

/// Runs again, through the host, the calls of a resumed turn the host asked
/// to run again, as the turn's tools run.
const ResumeRerun = struct {
    ctx: *AcpContext,
    cancel_flag: *std.atomic.Value(bool),
    max_result_bytes: usize,
    call_ids: []const []const u8,

    pub fn rerun(self: ResumeRerun, call: types.ToolCall) bool {
        for (self.call_ids) |id| {
            if (!std.mem.eql(u8, id, call.id)) continue;
            const tool = self.ctx.toolRegistry().lookup(call.name) orelse return false;
            return tool.executor_kind == .host and !tool.provider_executed;
        }
        return false;
    }

    /// Null when the turn is cancelled or handed off, or no host can run it.
    /// The client sees the call start and end as it would the first time.
    pub fn run(self: ResumeRerun, alloc: Allocator, call: types.ToolCall) !?tool_dispatch.ToolResult {
        const provider = hostToolProvider(self.ctx.state) orelse return null;
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const acp_id = try pendingToolCallId(self.ctx, arena_state.allocator(), call);
        if (self.ctx.observer) |observer| observer.emit(.{ .tool_start = .{ .call = call, .rerun = true } });
        const outcome = provider.call(alloc, call.name, call.id, call.arguments_json, self.max_result_bytes, self.cancel_flag) catch |err| {
            if (self.ctx.observer) |observer| observer.emit(.{ .tool_end = .{
                .call = call,
                .status = if (err == error.Cancelled) "cancelled" else "failure",
                .error_name = @errorName(err),
            } });
            if (err == error.Cancelled) return null;
            return err;
        };
        const failed = switch (outcome) {
            .success => false,
            .failure => true,
            .rich => |content| content.is_error,
        };
        const text: []const u8 = switch (outcome) {
            .success, .failure => |value| value,
            .rich => |content| content.text,
        };
        const shown = tool_call_presentation.toolUpdateContentText(failed, text);
        if (self.ctx.observer) |observer| observer.emit(.{ .tool_end = .{
            .call = call,
            .status = if (failed) "failure" else "success",
            .output = text,
        } });
        const sent = if (failed)
            self.ctx.sendToolCallErrorWithCommandResult(acp_id, shown, null)
        else
            self.ctx.sendToolCallCompletedWithCommandResult(acp_id, shown, null);
        sent catch |err| {
            debug_trace.logf("session", "event=libfx_resume_rerun_result_unpublished call={s} err={s}", .{ call.id, @errorName(err) });
        };
        return outcome;
    }
};

fn hostToolProvider(state: *server.ServerState) ?tool_dispatch.HostToolProvider {
    if (state.host_tools.tools.len == 0) return null;
    return .{
        .context = @ptrCast(state),
        .call_fn = callHostToolWithSchemaTypes,
    };
}

/// fork(byok): `hostToolProvider` for a command's `fxtool` call: its request
/// is not the turn's, so the turn's cancel neither refuses nor cancels it,
/// and its own cancel touches no turn (`callHostToolFrom`).
fn bridgeHostToolProvider(state: *server.ServerState) ?tool_dispatch.HostToolProvider {
    if (state.host_tools.tools.len == 0) return null;
    return .{
        .context = @ptrCast(state),
        .call_fn = callBridgeHostTool,
    };
}

fn callBridgeHostTool(
    raw_state: *anyopaque,
    alloc: Allocator,
    name: []const u8,
    call_id: []const u8,
    arguments_json: []const u8,
    max_result_bytes: usize,
    cancel_flag: ?*std.atomic.Value(bool),
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const state: *server.ServerState = @ptrCast(@alignCast(raw_state));
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const sent = try hostToolArguments(arena_state.allocator(), state.host_tools.dynamic_tools, name, arguments_json);
    return callHostToolFrom(raw_state, alloc, name, call_id, sent, max_result_bytes, cancel_flag, true);
}

/// Calls a host tool on this backend with `hostToolArguments`, so both
/// backends send the same input.
fn callHostToolWithSchemaTypes(
    raw_state: *anyopaque,
    alloc: Allocator,
    name: []const u8,
    call_id: []const u8,
    arguments_json: []const u8,
    max_result_bytes: usize,
    cancel_flag: ?*std.atomic.Value(bool),
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const state: *server.ServerState = @ptrCast(@alignCast(raw_state));
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const sent = try hostToolArguments(arena_state.allocator(), state.host_tools.dynamic_tools, name, arguments_json);
    if (comptime host_target.is_wasm) {
        const result = js_host_tools.provider().call(alloc, name, call_id, sent, max_result_bytes, cancel_flag);
        // The web core reads no ACP message while a host tool runs, so it
        // learns of a user cancel when the call comes back cancelled: the
        // cancel's journal mark goes now, before the turn's end.
        if (result) |_| {} else |err| {
            if (err == error.Cancelled and js_host_steering.state() == .closed) {
                if (state.active_session) |*session| server.markCancelling(session);
            }
        }
        return result;
    }
    return callHostTool(raw_state, alloc, name, call_id, sent, max_result_bytes, cancel_flag);
}

/// The arguments to send host tool `name`. A value the model wrote as JSON
/// text where the tool's `inputSchema` names another type is sent as that
/// type (`schema_types.repairArgumentTypes`); otherwise the model's own
/// bytes. Allocated in `arena`.
fn hostToolArguments(
    arena: Allocator,
    tools: []const agent_stream_provider.DynamicFunctionTool,
    name: []const u8,
    arguments_json: []const u8,
) Allocator.Error![]const u8 {
    const tool = for (tools) |tool| {
        if (std.mem.eql(u8, tool.name, name)) break tool;
    } else return arguments_json;
    if (jsonrpc.exceedsValueDepth(tool.input_schema)) return arguments_json;
    const schema_json = try std.json.Stringify.valueAlloc(arena, tool.input_schema, .{});
    const repaired = (try schema_types.repairArgumentTypes(arena, schema_json, arguments_json)) orelse return arguments_json;
    if (debug_trace.isScopeEnabled("acp")) {
        for (repaired.fields) |field| {
            debug_trace.logf("acp", "host tool argument sent as its schema's type tool={s} field={s} type={t}", .{ name, field.name, field.json_type });
        }
    }
    return repaired.arguments_json;
}

/// Fails every frame, as a closed client pipe does.
fn failEveryFrame(_: ?*anyopaque, _: []const u8) anyerror!void {
    return error.BrokenPipe;
}

/// Fails only the permission request, so the other frames are written.
fn failPermissionRequestFrame(_: ?*anyopaque, bytes: []const u8) anyerror!void {
    if (std.mem.find(u8, bytes, "session/request_permission") == null) return;
    return error.BrokenPipe;
}

test "a host tool request whose write fails leaves nothing in the outbound registry" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, failEveryFrame);

    const result = try callHostTool(&state, alloc, "todo", "call_1", "{}", 1024, null);
    try std.testing.expectEqualStrings("Host tool request failed", result.failure);
    try std.testing.expectEqual(@as(usize, 0), state.pending_outbound.count());
}

/// Stands in for a client that answers a host tool request and sends
/// `session/cancel` before the prompt thread wakes, in the order it names.
const AnswerAndCancel = struct {
    state: *server.ServerState,
    answers_first: bool,

    fn onFrame(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        if (std.mem.find(u8, bytes, "libfx/tool_call") == null) return;
        const self: *AnswerAndCancel = @ptrCast(@alignCast(raw.?));
        const id = self.state.next_outbound_request_id - 1;
        if (self.answers_first) {
            self.answer(id);
            self.cancel(id);
        } else {
            self.cancel(id);
            self.answer(id);
        }
    }

    /// The reader thread stores the answer only for a request nobody answered or cancelled.
    fn answer(self: *AnswerAndCancel, id: u64) void {
        const state = self.state;
        state.outbound_mutex.lockUncancelable(io_mod.getIo());
        defer state.outbound_mutex.unlock(io_mod.getIo());
        const pending = state.pending_outbound.getPtr(id) orelse return;
        if (pending.response != null) return;
        pending.response = .{ .result_json = state.alloc.dupe(u8, "{\"content\":\"host ok\"}") catch return };
        state.outbound_cond.broadcast(io_mod.getIo());
    }

    /// What `handleCancel` does: it sets the flags and marks each request nobody answered. The test marks the
    /// request here, without the `$/cancel_request` frame, because this runs inside the writer.
    fn cancel(self: *AnswerAndCancel, id: u64) void {
        const state = self.state;
        const session = &state.active_session.?;
        session.turn_cancel.store(true, .seq_cst);
        session.cancel_flag.store(true, .seq_cst);
        state.outbound_mutex.lockUncancelable(io_mod.getIo());
        defer state.outbound_mutex.unlock(io_mod.getIo());
        const pending = state.pending_outbound.getPtr(id) orelse return;
        if (pending.response != null) return;
        pending.response = .{ .cancelled = true };
        state.outbound_cond.broadcast(io_mod.getIo());
    }
};

test "a host tool answer that came before the cancel is kept, and one that came after is dropped" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    const flag = &state.active_session.?.cancel_flag;

    var answered_first = AnswerAndCancel{ .state = &state, .answers_first = true };
    state.writer = jsonrpc.Writer.initCallback(&answered_first, AnswerAndCancel.onFrame);
    const kept = try callHostTool(&state, alloc, "lookup", "call_1", "{}", 1024, flag);
    try std.testing.expectEqualStrings("host ok", kept.success);

    flag.store(false, .seq_cst);
    var cancelled_first = AnswerAndCancel{ .state = &state, .answers_first = false };
    state.writer = jsonrpc.Writer.initCallback(&cancelled_first, AnswerAndCancel.onFrame);
    try std.testing.expectError(error.Cancelled, callHostTool(&state, alloc, "lookup", "call_2", "{}", 1024, flag));
    try std.testing.expectEqual(@as(usize, 0), state.pending_outbound.count());
}

/// Answers a host tool request with `result_json`. When `once` is set, it arms
/// the allocator first, so the next allocation fails: the parse of the answer.
const AnswerHostToolResult = struct {
    state: *server.ServerState,
    result_json: []const u8,
    once: ?*testing_allocator.OneShotFailure = null,

    fn onFrame(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        if (std.mem.find(u8, bytes, "libfx/tool_call") == null) return;
        const self: *AnswerHostToolResult = @ptrCast(@alignCast(raw.?));
        if (self.once) |once| once.fail_index = once.index;
        const state = self.state;
        const io = io_mod.getIo();
        state.outbound_mutex.lockUncancelable(io);
        defer state.outbound_mutex.unlock(io);
        const pending = state.pending_outbound.getPtr(state.next_outbound_request_id - 1) orelse return;
        pending.response = .{ .result_json = try state.alloc.dupe(u8, self.result_json) };
        state.outbound_cond.broadcast(io);
    }
};

test "FXC-2206: a host tool result whose parse runs out of memory returns OutOfMemory, and bad JSON stays an invalid result" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var once: testing_allocator.OneShotFailure = .{ .child = testing_allocator.no_resize, .fail_index = std.math.maxInt(usize) };
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var answer: AnswerHostToolResult = .{ .state = &state, .result_json = "{\"content\":\"host ok\"}", .once = &once };
    state.writer = jsonrpc.Writer.initCallback(&answer, AnswerHostToolResult.onFrame);
    try std.testing.expectError(error.OutOfMemory, callHostTool(&state, once.allocator(), "lookup", "call_1", "{}", 1024, null));
    try std.testing.expect(once.induced);

    var bad = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer bad.deinit();
    var bad_answer: AnswerHostToolResult = .{ .state = &bad, .result_json = "{" };
    bad.writer = jsonrpc.Writer.initCallback(&bad_answer, AnswerHostToolResult.onFrame);
    const result = try callHostTool(&bad, alloc, "lookup", "call_2", "{}", 1024, null);
    switch (result) {
        .failure => |text| try std.testing.expectEqualStrings("Host tool returned an invalid result", text),
        else => return error.TestUnexpectedResult,
    }
}

/// fork(byok): answers an `_infx/tool/call` request the way infx does, after
/// checking the request's shape.
const AnswerInfxToolCall = struct {
    state: *server.ServerState,
    result_json: ?[]const u8,
    seen: bool = false,

    fn onFrame(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        if (std.mem.find(u8, bytes, "_infx/tool/call") == null) return;
        const self: *AnswerInfxToolCall = @ptrCast(@alignCast(raw.?));
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, bytes, .{});
        defer parsed.deinit();
        const params = parsed.value.object.get("params").?.object;
        try std.testing.expectEqualStrings("lookup_inventory", params.get("name").?.string);
        try std.testing.expectEqualStrings("call_1", params.get("toolCallId").?.string);
        try std.testing.expectEqualStrings("demo", params.get("arguments").?.object.get("sku").?.string);
        try std.testing.expect(params.get("input") == null);
        try std.testing.expect(params.get("sessionId") != null);
        self.seen = true;
        const state = self.state;
        const io = io_mod.getIo();
        state.outbound_mutex.lockUncancelable(io);
        defer state.outbound_mutex.unlock(io);
        const pending = state.pending_outbound.getPtr(state.next_outbound_request_id - 1) orelse return;
        pending.response = if (self.result_json) |json|
            .{ .result_json = try state.alloc.dupe(u8, json) }
        else
            .{ .error_json = try state.alloc.dupe(u8, "{\"code\":-32600,\"message\":\"ACP frame exceeds 1 MiB\"}") };
        state.outbound_cond.broadcast(io);
    }
};

test "fork(byok): infx host tools go out as _infx/tool/call and answer output and is_error" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const cases = [_]struct { reply: ?[]const u8, success: ?[]const u8, failure: ?[]const u8 }{
        .{ .reply = "{\"output\":\"inventory=7\",\"is_error\":false}", .success = "inventory=7", .failure = null },
        .{ .reply = "{\"output\":\"no such sku\",\"is_error\":true}", .success = null, .failure = "no such sku" },
        .{ .reply = null, .success = null, .failure = "Host tool request failed" },
        .{ .reply = "{\"content\":\"upstream shape\"}", .success = null, .failure = "Host tool request failed" },
        .{ .reply = "{\"output\":\"0123456789abcdef\",\"is_error\":false}", .success = null, .failure = "Host tool result exceeded the configured limit" },
    };
    for (cases) |case| {
        var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
        defer state.deinit();
        state.host_tool_wire = .infx;
        var answer: AnswerInfxToolCall = .{ .state = &state, .result_json = case.reply };
        state.writer = jsonrpc.Writer.initCallback(&answer, AnswerInfxToolCall.onFrame);
        const result = try callHostTool(&state, alloc, "lookup_inventory", "call_1", "{\"sku\":\"demo\"}", 12, null);
        try std.testing.expect(answer.seen);
        switch (result) {
            .success => |text| try std.testing.expectEqualStrings(case.success.?, text),
            .failure => |text| try std.testing.expectEqualStrings(case.failure.?, text),
            else => return error.TestUnexpectedResult,
        }
    }
}

test "fork(byok): a command's host tool call takes the whole result, past the turn's limit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.host_tool_wire = .infx;
    var answer: AnswerInfxToolCall = .{ .state = &state, .result_json = "{\"output\":\"0123456789abcdef\",\"is_error\":false}" };
    state.writer = jsonrpc.Writer.initCallback(&answer, AnswerInfxToolCall.onFrame);
    // The model's limit (12 bytes) is for the turn's own call; the bridge
    // checks a command's result against what `fxtool` takes from one call.
    const result = try callHostToolFrom(&state, alloc, "lookup_inventory", "call_1", "{\"sku\":\"demo\"}", 12, null, true);
    try std.testing.expect(answer.seen);
    try std.testing.expectEqualStrings("0123456789abcdef", result.success);
}

test "a permission request whose write fails leaves nothing in the outbound registry" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, failPermissionRequestFrame);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();

    const call: ToolCall = .{ .id = "call_1", .name = "shell", .arguments_json = "{}" };
    try std.testing.expectError(
        error.BrokenPipe,
        requestAcpPermission(&ctx, alloc, .{ .label = "run a command" }, call, null, null),
    );
    try std.testing.expectEqual(@as(usize, 0), state.pending_outbound.count());
}

test "a journal flush whose write fails leaves nothing in the outbound registry" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, failEveryFrame);

    try std.testing.expectError(error.JournalFlushFailed, flushJournal(&state, alloc, "session_1"));
    try std.testing.expectEqual(@as(usize, 0), state.pending_outbound.count());
}

test "host tool arguments are sent unchanged when the tool's schema nests 257 levels deep" {
    const alloc = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const text = try arena.allocator().alloc(u8, 2 * 257);
    @memset(text[0..257], '[');
    @memset(text[257..], ']');
    const schema = try std.json.parseFromSlice(std.json.Value, arena.allocator(), text, .{});
    const tools = [_]agent_stream_provider.DynamicFunctionTool{.{ .name = "count", .description = "", .input_schema = schema.value }};
    const arguments = "{\"limit\":\"40\"}";
    try std.testing.expectEqual(arguments.ptr, (try hostToolArguments(arena.allocator(), &tools, "count", arguments)).ptr);
}

test "host tool arguments are sent as the types the tool's schema names" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const schema = try std.json.parseFromSliceLeaky(
        std.json.Value,
        arena,
        "{\"type\":\"object\",\"properties\":{\"limit\":{\"type\":\"integer\"},\"exact\":{\"type\":\"boolean\"},\"tags\":{\"type\":\"array\"},\"label\":{\"type\":\"string\"},\"any\":{}}}",
        .{},
    );
    const tools = [_]agent_stream_provider.DynamicFunctionTool{.{ .name = "count", .description = "", .input_schema = schema }};

    try std.testing.expectEqualStrings(
        "{\"limit\":40,\"exact\":true,\"tags\":[\"a\"],\"label\":\"40\"}",
        try hostToolArguments(arena, &tools, "count", "{\"limit\":\"40\",\"exact\":\"true\",\"tags\":\"[\\\"a\\\"]\",\"label\":\"40\"}"),
    );
    // Text that is not exactly a value of the field's type, a field with no
    // single type, a tool with no registered schema, and arguments that are
    // not an object are sent as the model wrote them.
    for ([_]struct { tool: []const u8, arguments: []const u8 }{
        .{ .tool = "count", .arguments = "{\"limit\":\"forty\"}" },
        .{ .tool = "count", .arguments = "{\"any\":\"40\",\"label\":\"x\"}" },
        .{ .tool = "missing", .arguments = "{\"limit\":\"40\"}" },
        .{ .tool = "count", .arguments = "[\"40\"]" },
    }) |case| {
        try std.testing.expectEqual(case.arguments.ptr, (try hostToolArguments(arena, &tools, case.tool, case.arguments)).ptr);
    }
}

fn callHostTool(
    raw_state: *anyopaque,
    alloc: Allocator,
    name: []const u8,
    call_id: []const u8,
    arguments_json: []const u8,
    max_result_bytes: usize,
    cancel_flag: ?*std.atomic.Value(bool),
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    return callHostToolFrom(raw_state, alloc, name, call_id, arguments_json, max_result_bytes, cancel_flag, false);
}

/// `from_bridge` is set for a command's `fxtool` call, whose `cancel_flag`
/// is its request's own: the turn's cancel leaves it, and its cancel marks
/// no turn.
fn callHostToolFrom(
    raw_state: *anyopaque,
    alloc: Allocator,
    name: []const u8,
    call_id: []const u8,
    arguments_json: []const u8,
    max_result_bytes: usize,
    cancel_flag: ?*std.atomic.Value(bool),
    from_bridge: bool,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const state: *server.ServerState = @ptrCast(@alignCast(raw_state));
    if (cancel_flag) |flag| if (flag.load(.seq_cst)) return error.Cancelled;
    const refused = if (from_bridge) server.outboundClosed(state) else server.outboundClosedOrCancelled(state);
    if (refused) return error.Cancelled;
    const begun = if (from_bridge) server.beginBridgeHostToolRequest(state) else server.beginOutboundRequest(state, .host_tool);
    const outbound_id = (begun catch
        return .{ .failure = try alloc.dupe(u8, "Host tool request failed") }) orelse
        return if (if (from_bridge) server.outboundClosed(state) else server.outboundClosedOrCancelled(state))
            error.Cancelled
        else
            .{ .failure = try alloc.dupe(u8, "Host tool request limit reached") };
    var awaiting = true;
    errdefer if (awaiting) {
        server.cancelOutboundRequest(state, outbound_id);
        if (server.awaitOutboundResponse(state, outbound_id, .host_tool)) |owned| {
            var abandoned = owned;
            abandoned.deinit(state.alloc);
        }
    };

    var params: std.Io.Writer.Allocating = .init(alloc);
    defer params.deinit();
    params.writer.writeAll("{\"sessionId\":") catch return error.OutOfMemory;
    text_utils.writeJsonCompact(
        if (state.active_session) |*session| session.session_id else "",
        &params.writer,
    ) catch return error.OutOfMemory;
    params.writer.writeAll(",\"name\":") catch return error.OutOfMemory;
    text_utils.writeJsonCompact(name, &params.writer) catch return error.OutOfMemory;
    params.writer.writeAll(",\"toolCallId\":") catch return error.OutOfMemory;
    text_utils.writeJsonCompact(call_id, &params.writer) catch return error.OutOfMemory;
    // fork(byok): infx reads the call's input as `arguments`.
    const infx_wire = state.host_tool_wire == .infx;
    params.writer.writeAll(if (infx_wire) ",\"arguments\":" else ",\"input\":") catch return error.OutOfMemory;
    params.writer.writeAll(arguments_json) catch return error.OutOfMemory;
    params.writer.writeByte('}') catch return error.OutOfMemory;
    state.writer.writeRequest(
        alloc,
        .{ .integer = @intCast(outbound_id) },
        if (infx_wire) "_infx/tool/call" else "libfx/tool_call",
        params.written(),
    ) catch {
        // The client never got the request, so no answer comes. Forget it
        // here: the errdefer above runs only on an error return, and a
        // leftover entry would keep one of the outbound slots for good.
        server.discardOutboundRequest(state, outbound_id);
        return .{ .failure = try alloc.dupe(u8, "Host tool request failed") };
    };

    // fork(byok): a command's call also stops waiting once its request is
    // cancelled, so its command's or agent's end, which waits for it, ends.
    const answered = if (from_bridge)
        server.awaitBridgeOutboundResponse(state, outbound_id, .host_tool, cancel_flag)
    else
        server.awaitOutboundResponse(state, outbound_id, .host_tool);
    var response = answered orelse
        return .{ .failure = try alloc.dupe(u8, "Host tool request failed") };
    awaiting = false;
    defer response.deinit(state.alloc);
    // A cancel marks only the requests nobody answered, so an answer that
    // came first is kept even when the flag is already set.
    if (response.cancelled) {
        if (!from_bridge) if (state.active_session) |*session| session.turn_cancel.store(true, .seq_cst);
        if (cancel_flag) |flag| flag.store(true, .seq_cst);
        return error.Cancelled;
    }
    // fork(byok): a command takes a host tool's whole result, up to what
    // `fxtool` takes from one call; the bridge reports a larger one as too
    // large (exit 7). The turn's limit is for what the model reads.
    const limit = if (from_bridge) tool_bridge_capability.max_result_bytes else @min(state.turn_settings.max_tool_result_bytes, max_result_bytes);
    if (infx_wire) return infxHostToolResult(alloc, response.error_json != null, response.result_json, limit, from_bridge);
    if (response.error_json != null) {
        return .{ .failure = try alloc.dupe(u8, "Host tool failed") };
    }
    const raw = response.result_json orelse
        return .{ .failure = try alloc.dupe(u8, "Host tool returned no result") };
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failure = try alloc.dupe(u8, "Host tool returned an invalid result") },
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        return .{ .failure = try alloc.dupe(u8, "Host tool returned an invalid result") };
    }
    const content = parsed.value.object.get("content") orelse
        return .{ .failure = try alloc.dupe(u8, "Host tool returned an invalid result") };
    if (content == .string) {
        if (parsed.value.object.get("contentType")) |kind| {
            if (kind == .string and std.mem.eql(u8, kind.string, "rich")) {
                const failed = if (parsed.value.object.get("isError")) |value| value == .bool and value.bool else false;
                return @import("../core/tooling/tool_content.zig").parseRichResult(alloc, content.string, limit, failed);
            }
        }
    }
    if (content != .string) return .{ .failure = try alloc.dupe(u8, "Host tool returned an invalid result") };
    if (content.string.len > limit and !from_bridge) {
        return .{ .failure = try alloc.dupe(u8, tool_dispatch.host_result_over_limit_text) };
    }
    const owned = try alloc.dupe(u8, content.string);
    const is_error = if (parsed.value.object.get("isError")) |value|
        value == .bool and value.bool
    else
        false;
    return if (is_error) .{ .failure = owned } else .{ .success = owned };
}

/// fork(byok): an infx host tool answers `{"output":"…","is_error":false}`.
/// An error reply, or a result that is missing, malformed or over the limit,
/// reads as `Host tool request failed` (infx replaces a reply too large for
/// its frame with an error). `from_bridge`: a result over `limit` is kept
/// whole, so the bridge reports it as too large for the command.
fn infxHostToolResult(
    alloc: Allocator,
    failed: bool,
    result_json: ?[]const u8,
    limit: usize,
    from_bridge: bool,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const request_failed = "Host tool request failed";
    if (failed) return .{ .failure = try alloc.dupe(u8, request_failed) };
    const raw = result_json orelse return .{ .failure = try alloc.dupe(u8, request_failed) };
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failure = try alloc.dupe(u8, request_failed) },
    };
    defer parsed.deinit();
    if (parsed.value != .object) return .{ .failure = try alloc.dupe(u8, request_failed) };
    const output = parsed.value.object.get("output") orelse return .{ .failure = try alloc.dupe(u8, request_failed) };
    if (output != .string) return .{ .failure = try alloc.dupe(u8, request_failed) };
    if (output.string.len > limit and !from_bridge) {
        return .{ .failure = try alloc.dupe(u8, tool_dispatch.host_result_over_limit_text) };
    }
    const is_error = if (parsed.value.object.get("is_error")) |value| value == .bool and value.bool else false;
    const owned = try alloc.dupe(u8, output.string);
    return if (is_error) .{ .failure = owned } else .{ .success = owned };
}

const Osc8Link = struct {
    uri: []const u8,
    end: usize,
};

/// Parses an OSC-8 hyperlink sequence (`ESC ]8;params;uri ST`) starting at
/// `index`. An empty uri marks the end of a hyperlink span.
fn parseOsc8Link(text: []const u8, index: usize) ?Osc8Link {
    if (!std.mem.startsWith(u8, text[index..], "\x1b]8;")) return null;
    const end = display_width.ansiSequenceEnd(text, index);
    var body_end = end;
    if (body_end > index and text[body_end - 1] == 0x07) {
        body_end -= 1;
    } else if (body_end >= index + 2 and text[body_end - 2] == 0x1b and text[body_end - 1] == '\\') {
        body_end -= 2;
    }
    const body_start = index + "\x1b]8;".len;
    if (body_end < body_start) return null;
    const body = text[body_start..body_end];
    const separator = std.mem.findScalar(u8, body, ';') orelse return null;
    return .{ .uri = body[separator + 1 ..], .end = end };
}

/// Removes ANSI escape sequences so ACP clients receive Markdown-compatible
/// text. OSC-8 hyperlinks become Markdown links so their targets survive the
/// conversion. Returns the original slice when no escape byte is present;
/// callers free the result only when it differs from the input.
fn stripAnsiAlloc(alloc: Allocator, text: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, text, 0x1b) == null) return text;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var open_link_uri: ?[]const u8 = null;
    var index: usize = 0;
    while (index < text.len) {
        if (text[index] == 0x1b) {
            if (parseOsc8Link(text, index)) |link| {
                if (link.uri.len > 0) {
                    if (open_link_uri == null) {
                        try out.append(alloc, '[');
                        open_link_uri = link.uri;
                    }
                } else if (open_link_uri) |uri| {
                    try appendMarkdownLinkClose(alloc, &out, uri);
                    open_link_uri = null;
                }
                index = link.end;
            } else {
                index = display_width.ansiSequenceEnd(text, index);
            }
        } else {
            try out.append(alloc, text[index]);
            index += 1;
        }
    }
    // A link left open by a chunk boundary still closes with its target so
    // the emitted Markdown stays balanced.
    if (open_link_uri) |uri| try appendMarkdownLinkClose(alloc, &out, uri);
    return try out.toOwnedSlice(alloc);
}

fn appendMarkdownLinkClose(alloc: Allocator, out: *std.ArrayList(u8), uri: []const u8) !void {
    try out.appendSlice(alloc, "](");
    try out.appendSlice(alloc, uri);
    try out.append(alloc, ')');
}

/// The sign-in one turn sends, copied when the turn starts: publishing a
/// refreshed credential frees the server's copy (`server.adoptServerCredential`),
/// so a turn, report turns included, never borrows it.
const TurnSignIn = struct {
    api_key: []u8,
    credential_source: ?types.CredentialSource,
    account_id: ?[]u8,
    gateway_team: ?[]u8,

    /// The caller owns the result and frees it with `deinit`. The three copies
    /// are one step under `subagent_authority_mutex`, which a refresh that
    /// publishes a credential holds while it replaces and frees the key, the
    /// account and the team (`server.publishRefreshedCredential`), so the
    /// result is one whole credential.
    fn capture(alloc: Allocator, state: *server.ServerState, session: *const server.ActiveSessionState) !TurnSignIn {
        state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
        defer state.subagent_authority_mutex.unlock(io_mod.getIo());
        return captureLocked(alloc, state, session);
    }

    /// The same copy with `subagent_authority_mutex` already held, for a caller
    /// that must copy and act under one lock.
    fn captureLocked(alloc: Allocator, state: *server.ServerState, session: *const server.ActiveSessionState) !TurnSignIn {
        const api_key = try alloc.dupe(u8, session.api_key);
        errdefer secret.zeroAndFree(alloc, api_key);
        const account_id = if (session.account_id) |value| try alloc.dupe(u8, value) else null;
        errdefer if (account_id) |value| alloc.free(value);
        const gateway_team = if (state.gateway_team) |value| try alloc.dupe(u8, value) else null;
        return .{
            .api_key = api_key,
            .credential_source = session.credential_source,
            .account_id = account_id,
            .gateway_team = gateway_team,
        };
    }

    /// The job borrows these copies until `deinit`.
    fn apply(self: TurnSignIn, job: *worker_runtime.QueuedPrompt) void {
        job.api_key = self.api_key;
        job.credential_source = self.credential_source;
        job.account_id = self.account_id;
        job.gateway_team = self.gateway_team;
    }

    fn deinit(self: *TurnSignIn, alloc: Allocator) void {
        secret.zeroAndFree(alloc, self.api_key);
        if (self.account_id) |value| alloc.free(value);
        if (self.gateway_team) |value| alloc.free(value);
        self.* = undefined;
    }
};

/// Runs a prompt turn under the mode and permission policy captured at
/// dispatch. Mid-turn session/set_mode changes only affect later prompts.
/// `usage_total` gets the usage of every turn the prompt runs, its own and
/// each report turn after it, as each ends: the response reports the whole
/// prompt's usage (`publishPromptOutcome` in `server.zig`).
// fork(byok): Unified Exec process control outside the model
// (`fx/unifiedExec/*`, `fx/backgroundTerminals/list`, `/ps`).

const UnifiedExecWriteInput = struct {
    session_id: []u8,
    process_id: u64,
    chars: []u8,
    max_output_tokens: ?u64 = null,

    fn deinit(self: *UnifiedExecWriteInput, alloc: Allocator) void {
        alloc.free(self.session_id);
        alloc.free(self.chars);
        self.* = undefined;
    }
};

fn parseUnifiedExecWriteInput(
    alloc: Allocator,
    state: *server.ServerState,
    raw: ?[]const u8,
) !UnifiedExecWriteInput {
    const params_raw = raw orelse return error.MissingParams;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, params_raw, .{}) catch
        return error.InvalidParams;
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidParams;

    const session_value = parsed.value.object.get("sessionId") orelse return error.MissingSessionId;
    if (session_value != .string) return error.InvalidSessionId;
    const active = state.active_session orelse return error.NoActiveSession;
    if (!std.mem.eql(u8, active.session_id, session_value.string)) return error.SessionMismatch;

    const process_value = parsed.value.object.get("processId") orelse return error.MissingProcessId;
    if (process_value != .integer or process_value.integer < 1) return error.InvalidProcessId;
    const process_id = std.math.cast(u64, process_value.integer) orelse return error.InvalidProcessId;

    if (parsed.value.object.get("chars")) |value| {
        if (value != .string) return error.InvalidChars;
    }
    const chars = if (parsed.value.object.get("chars")) |value| value.string else "";

    // Keep validating the legacy field for protocol compatibility, but never
    // honor it on the ACP read loop. Direct process control is intentionally
    // nonblocking regardless of the requested poll duration.
    if (parsed.value.object.get("yieldTimeMs")) |value| {
        if (value != .integer or value.integer < 0) return error.InvalidYieldTime;
        _ = std.math.cast(u64, value.integer) orelse return error.InvalidYieldTime;
    }

    var max_output_tokens: ?u64 = null;
    if (parsed.value.object.get("maxOutputTokens")) |value| {
        if (value != .integer or value.integer < 0) return error.InvalidMaxOutputTokens;
        max_output_tokens = std.math.cast(u64, value.integer) orelse return error.InvalidMaxOutputTokens;
    }

    const owned_session_id = try alloc.dupe(u8, session_value.string);
    errdefer alloc.free(owned_session_id);
    const owned_chars = try alloc.dupe(u8, chars);
    errdefer alloc.free(owned_chars);
    return .{
        .session_id = owned_session_id,
        .process_id = process_id,
        .chars = owned_chars,
        .max_output_tokens = max_output_tokens,
    };
}

fn unifiedExecRpcError(err: anyerror) jsonrpc.RpcError {
    const code = switch (err) {
        error.NoActiveSession,
        error.SessionMismatch,
        error.UnknownProcessId,
        error.ProcessExited,
        error.ProcessStdinClosed,
        error.WriteWouldBlock,
        => ErrorCode.invalid_request,
        else => ErrorCode.invalid_params,
    };
    const message = switch (err) {
        error.NoActiveSession => "No active session",
        error.SessionMismatch => "Session does not match the active session",
        error.UnknownProcessId => "Unknown Unified Exec process id",
        error.ProcessExited => "Unified Exec process has already exited",
        error.ProcessStdinClosed => "Unified Exec process stdin is closed",
        error.WriteWouldBlock => "Unified Exec process stdin is not ready",
        error.MissingParams => "Missing params",
        error.MissingSessionId => "Missing sessionId",
        error.InvalidSessionId => "sessionId must be a string",
        error.MissingProcessId => "Missing processId",
        error.InvalidProcessId => "processId must be a positive integer",
        error.InvalidChars => "chars must be a string",
        error.InvalidYieldTime => "yieldTimeMs must be a non-negative integer",
        error.InvalidMaxOutputTokens => "maxOutputTokens must be a non-negative integer",
        error.InvalidParams => "Invalid params",
        else => @errorName(err),
    };
    return .{ .code = code, .message = message };
}

fn writeUnifiedExecError(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    err: anyerror,
) !void {
    try state.writer.writeError(alloc, msg.id, unifiedExecRpcError(err));
}

fn writeUnifiedExecOptionalInt(writer: *std.Io.Writer, value: anytype) !void {
    if (value) |number| {
        try writer.print("{d}", .{number});
    } else {
        try writer.writeAll("null");
    }
}

fn writeUnifiedExecResult(
    writer: *std.Io.Writer,
    alloc: Allocator,
    session_id: []const u8,
    requested_process_id: u64,
    max_output_tokens: ?u64,
    result: unified_exec_runtime.Manager.Result,
) !void {
    // fork(byok): stdout and stderr together stay within Unified Exec's
    // preview size, so one response stays small whatever the process wrote.
    var combined_truncated = false;
    const output = try unified_exec_runtime.combinedPreview(alloc, result.stdout, result.stderr, max_output_tokens, &combined_truncated);
    defer alloc.free(output);

    try writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(session_id, writer);
    try writer.print(",\"processId\":{d},\"status\":\"{s}\",\"output\":", .{
        requested_process_id,
        @tagName(result.status),
    });
    try jsonrpc.writeJsonStr(output, writer);
    try writer.writeAll(",\"wallTimeSeconds\":");
    try writer.print("{d:.3}", .{result.wall_time_seconds});
    try writer.writeAll(",\"exitCode\":");
    try writeUnifiedExecOptionalInt(writer, result.exit_code);
    try writer.writeAll(",\"signal\":");
    try writeUnifiedExecOptionalInt(writer, result.signal);
    try writer.print(",\"stdoutBytes\":{d},\"stderrBytes\":{d},\"truncated\":{s}", .{
        result.stdout_bytes,
        result.stderr_bytes,
        if (result.stdout_truncated or result.stderr_truncated or combined_truncated) "true" else "false",
    });
    if (result.command) |command| {
        try writer.writeAll(",\"command\":");
        try jsonrpc.writeJsonStr(command, writer);
    }
    if (result.cwd) |cwd| {
        try writer.writeAll(",\"cwd\":");
        try jsonrpc.writeJsonStr(cwd, writer);
    }
    try writer.writeByte('}');
}

/// Writes to or polls an existing Unified Exec process without routing the
/// request through the model. This is intentionally an fx extension: the
/// native manager owns numeric process IDs and plain pipes, not Codex's
/// connection-scoped PTY handles.
pub fn handleUnifiedExecWriteStdin(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    var input = parseUnifiedExecWriteInput(alloc, state, msg.params_raw) catch |err| {
        return writeUnifiedExecError(state, alloc, msg, err);
    };
    defer input.deinit(alloc);
    var result = state.unified_exec.writeStdinNonblocking(alloc, .{
        .process_id = input.process_id,
        .chars = input.chars,
        .max_output_tokens = input.max_output_tokens,
    }) catch |err| {
        return writeUnifiedExecError(state, alloc, msg, err);
    };
    defer result.deinit(alloc);

    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try writeUnifiedExecResult(&response.writer, alloc, input.session_id, input.process_id, input.max_output_tokens, result);
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

pub fn handleUnifiedExecKill(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    var input = parseUnifiedExecWriteInput(alloc, state, msg.params_raw) catch |err| {
        return writeUnifiedExecError(state, alloc, msg, err);
    };
    defer input.deinit(alloc);
    if (!state.unified_exec.terminate(input.process_id)) {
        return writeUnifiedExecError(state, alloc, msg, error.UnknownProcessId);
    }

    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try response.writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(input.session_id, &response.writer);
    try response.writer.print(",\"processId\":{d},\"terminated\":true}}", .{input.process_id});
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

fn writeBackgroundProcessesJson(
    writer: *std.Io.Writer,
    state: *server.ServerState,
    alloc: Allocator,
) !void {
    const commands = try state.unified_exec.snapshotProcesses(alloc);
    defer unified_exec_runtime.Manager.freeProcessSnapshots(
        alloc,
        commands,
    );

    try writer.writeAll("{\"data\":[");
    var first = true;
    for (commands) |command| {
        if (!first) try writer.writeByte(',');
        first = false;
        try writer.print("{{\"kind\":\"unifiedExec\",\"id\":{d},\"command\":", .{command.process_id});
        try jsonrpc.writeJsonStr(command.command, writer);
        try writer.writeAll(",\"state\":");
        try jsonrpc.writeJsonStr(@tagName(command.status), writer);
        try writer.writeAll(",\"cwd\":");
        try jsonrpc.writeJsonStr(command.cwd, writer);
        try writer.print(",\"pid\":{d},\"mode\":", .{command.pid});
        try jsonrpc.writeJsonStr(command.mode.label(), writer);
        try writer.writeAll("}");
    }
    try writer.writeAll("],\"nextCursor\":null}");
}

/// Whether `params_raw` names the active session.
fn rawParamsMatchActiveSession(
    state: *server.ServerState,
    alloc: Allocator,
    params_raw: ?[]const u8,
) bool {
    const active = state.active_session orelse return false;
    const raw = params_raw orelse return false;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const value = parsed.value.object.get("sessionId") orelse return false;
    return value == .string and std.mem.eql(u8, value.string, active.session_id);
}

pub fn handleBackgroundTerminalsList(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    if (state.active_session == null) {
        return state.writer.writeError(alloc, msg.id, no_active_session_rpc_error);
    }
    if (!rawParamsMatchActiveSession(state, alloc, msg.params_raw)) {
        return state.writer.writeError(
            alloc,
            msg.id,
            .{ .code = ErrorCode.invalid_request, .message = "Session does not match the active session" },
        );
    }
    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try writeBackgroundProcessesJson(&response.writer, state, alloc);
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

pub fn isProcessStatusPrompt(
    alloc: Allocator,
    params_raw: ?[]const u8,
) !bool {
    const params = params_raw orelse return false;
    var input = parsePromptInput(alloc, params) catch return false;
    defer input.deinit(alloc);
    return std.mem.eql(u8, std.mem.trim(u8, input.text, " \t\r\n"), "/ps");
}

/// The `/ps` text: whether a turn runs and every live Unified Exec process.
/// fork(byok): the running turn as `/ps` and `fx/turn/status` see it.
const TurnSnapshot = struct {
    running: bool = false,
    /// 0 until the prompt worker named the turn.
    turn_id: u64 = 0,
    accepting_steers: bool = false,
    pending_steers: usize = 0,
    cancel_requested: bool = false,
};

fn turnSnapshot(state: *server.ServerState) TurnSnapshot {
    const session = if (state.active_session) |*active| active else return .{};
    if (state.active_prompt == null) return .{ .cancel_requested = session.cancel_intent.load(.seq_cst) };
    const steering = session.steering.snapshot();
    return .{
        .running = true,
        .turn_id = session.active_turn_id.load(.seq_cst),
        .accepting_steers = steering.accepting,
        .pending_steers = steering.pending,
        .cancel_requested = session.cancel_intent.load(.seq_cst),
    };
}

fn writeProcessStatusText(
    writer: *std.Io.Writer,
    turn: TurnSnapshot,
    commands: []const unified_exec_runtime.Manager.ProcessSnapshot,
) !void {
    if (!turn.running) {
        try writer.writeAll("Turn: idle\nPending steers: 0\n");
    } else {
        if (turn.turn_id == 0) {
            try writer.writeAll("Turn: starting\n");
        } else {
            try writer.print("Turn: running (turn-{d})\n", .{turn.turn_id});
        }
        try writer.print("Pending steers: {d}\n", .{turn.pending_steers});
    }
    if (commands.len == 0) {
        try writer.writeAll("Background processes: none");
        return;
    }
    try writer.print("Background processes: {d}\n", .{commands.len});
    for (commands) |command| {
        try writer.print(
            "- [#{d}] {s} ({s}, pid {d}, {s})\n",
            .{
                command.process_id,
                command.command,
                @tagName(command.status),
                command.pid,
                command.mode.label(),
            },
        );
    }
}

pub fn handleProcessStatusPrompt(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    const session = if (state.active_session) |*active| active else return state.writer.writeError(alloc, msg.id, no_active_session_rpc_error);
    const commands = try state.unified_exec.snapshotProcesses(alloc);
    defer unified_exec_runtime.Manager.freeProcessSnapshots(
        alloc,
        commands,
    );

    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    try writeProcessStatusText(&text.writer, turnSnapshot(state), commands);

    var ctx = AcpContext{
        .alloc = alloc,
        .state = state,
        .session_id = session.session_id,
    };
    defer ctx.deinitPublishedToolCalls();
    try ctx.sendAgentText(ctx.operationalMessageId(), text.writer.buffered());
    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try acp_types.writePromptResponse(&response.writer, .end_turn, .of(state.cfg.minimalKernel()));
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

fn writeTurnId(writer: *std.Io.Writer, turn_id: u64) !void {
    try writer.print("\"turn-{d}\"", .{turn_id});
}

/// fork(byok): `expectedTurnId` is `"turn-<n>"` or `<n>`, never 0.
fn parseExpectedTurnId(value: std.json.Value) ?u64 {
    return switch (value) {
        .integer => |turn_id| if (turn_id > 0) @intCast(turn_id) else null,
        .string => |text| blk: {
            const prefix = "turn-";
            if (!std.mem.startsWith(u8, text, prefix)) break :blk null;
            const turn_id = std.fmt.parseInt(u64, text[prefix.len..], 10) catch break :blk null;
            break :blk if (turn_id > 0) turn_id else null;
        },
        else => null,
    };
}

fn paramsNameActiveSession(state: *server.ServerState, params: std.json.Value) bool {
    const active = state.active_session orelse return false;
    if (params != .object) return false;
    const value = params.object.get("sessionId") orelse return false;
    return value == .string and std.mem.eql(u8, value.string, active.session_id);
}

const TurnSteerTextError = Allocator.Error || error{ TextOnly, InvalidImage };

/// fork(byok): the text an `fx/turn/steer` carries in `input` (or `prompt`),
/// its text blocks joined. Anything else, or no text at all, is refused.
/// Caller owns the result.
fn turnSteerText(alloc: Allocator, params: std.json.ObjectMap) TurnSteerTextError![]u8 {
    if (acp_types.fxMetaField(params, "continueRecovery") != null) return error.TextOnly;
    const blocks = params.get("input") orelse params.get("prompt") orelse return error.TextOnly;
    if (blocks != .array) return error.TextOnly;
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(alloc);
    for (blocks.array.items) |block| {
        if (block != .object) return error.TextOnly;
        const kind = block.object.get("type") orelse return error.TextOnly;
        if (kind != .string) return error.TextOnly;
        if (std.mem.eql(u8, kind.string, "image")) {
            const data = block.object.get("data");
            const mime = block.object.get("mimeType");
            if (data == null or data.? != .string or mime == null or mime.? != .string) return error.InvalidImage;
            return error.TextOnly;
        }
        if (!std.mem.eql(u8, kind.string, "text")) return error.TextOnly;
        const value = block.object.get("text") orelse return error.TextOnly;
        if (value != .string) return error.TextOnly;
        if (value.string.len == 0) continue;
        if (text.items.len > 0) try text.append(alloc, '\n');
        try text.appendSlice(alloc, value.string);
    }
    if (std.mem.trim(u8, text.items, " \t\r\n").len == 0) return error.TextOnly;
    return text.toOwnedSlice(alloc);
}

fn writeTurnRpcError(state: *server.ServerState, alloc: Allocator, id: ?jsonrpc.RequestId, code: i32, message: []const u8) !void {
    return state.writer.writeError(alloc, id, .{ .code = code, .message = message });
}

/// fork(byok): `fx/turn/steer` queues text for the running turn and answers
/// at once with the turn's id; the turn takes it at its next model-step
/// boundary, after the step that streams now, and shows it as a
/// `user_message_chunk`. Once the turn's final boundary found nothing queued
/// it refuses, so an accepted steer always reaches the model.
pub fn handleTurnSteer(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    if (state.active_prompt == null) return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "No active turn");
    const params_raw = msg.params_raw orelse return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Missing params");
    const params = std.json.parseFromSlice(std.json.Value, alloc, params_raw, .{}) catch
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Invalid params");
    defer params.deinit();
    if (!paramsNameActiveSession(state, params.value)) {
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Session does not own the active turn");
    }
    const expected_value = params.value.object.get("expectedTurnId") orelse
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Missing expectedTurnId");
    const expected_turn_id = parseExpectedTurnId(expected_value) orelse
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Invalid expectedTurnId");
    const text = turnSteerText(alloc, params.value.object) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidImage => return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Invalid image steer block"),
        error.TextOnly => return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Steer input must contain text only"),
    };
    defer alloc.free(text);

    const session = if (state.active_session) |*active| active else unreachable;
    const active_turn_id: u64 = session.active_turn_id.load(.seq_cst);
    if (active_turn_id == 0) {
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Active turn is not ready for steering");
    }
    if (active_turn_id != expected_turn_id) {
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "expectedTurnId does not match the active turn");
    }
    // Checked before the session log numbers the steer, so a refused one
    // leaves no record. The queue checks again as it takes it.
    if (!session.steering.acceptsDirect()) {
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Active turn no longer accepts steering");
    }
    const enqueue_err: ?libfx_steering.EnqueueError = blk: {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        const accepted_id: ?u64 = if (session.sink.keeps(.inputs))
            session.sink.inputAccepted(text, null, .steer) catch |err| err_blk: {
                debug_trace.logf("session", "event=input_accepted_write_failed surface=acp kind=turn_steer bytes={d} err={s}", .{ text.len, @errorName(err) });
                break :err_blk null;
            }
        else
            null;
        session.steering.enqueueDirect(state.alloc, text, accepted_id) catch |err| {
            if (accepted_id) |id| {
                session.sink.inputWithdrawn(.{ .numbered = id }) catch |w_err| {
                    debug_trace.logf("session", "event=input_withdrawn_write_failed surface=acp id={d} err={s}", .{ id, @errorName(w_err) });
                };
            }
            break :blk err;
        };
        break :blk null;
    };
    if (enqueue_err) |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.SteeringNotActive => writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Active turn no longer accepts steering"),
        error.EmptySteeringMessage => writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Steer input must contain text only"),
        error.SteeringMessageTooLarge => writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_params, "Steering prompt text exceeds the 64 KiB limit"),
        error.SteeringQueueFull => writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Steering queue is full"),
    };
    debug_trace.logf("acp", "queued fx/turn/steer turn={d} bytes={d}", .{ expected_turn_id, text.len });

    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try response.writer.writeAll("{\"turnId\":");
    try writeTurnId(&response.writer, expected_turn_id);
    try response.writer.writeAll("}");
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

fn writeTurnStatusJson(writer: *std.Io.Writer, session_id: []const u8, turn: TurnSnapshot) !void {
    try writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(session_id, writer);
    if (turn.running) {
        try writer.writeAll(",\"state\":\"running\",\"activeTurnId\":");
        if (turn.turn_id == 0) try writer.writeAll("null") else try writeTurnId(writer, turn.turn_id);
        try writer.print(",\"acceptingSteers\":{s},\"pendingSteers\":{d}", .{
            if (turn.accepting_steers) "true" else "false",
            turn.pending_steers,
        });
    } else {
        try writer.writeAll(",\"state\":\"idle\",\"activeTurnId\":null,\"acceptingSteers\":false,\"pendingSteers\":0");
    }
    try writer.print(",\"cancelRequested\":{s}}}", .{if (turn.running and turn.cancel_requested) "true" else "false"});
}

/// fork(byok): `fx/turn/status` reports whether a turn runs, its id, and
/// its steering, a turn running or not.
pub fn handleTurnStatus(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
) !void {
    const session = if (state.active_session) |*active| active else return state.writer.writeError(alloc, msg.id, no_active_session_rpc_error);
    const matches = blk: {
        const raw = msg.params_raw orelse break :blk false;
        const params = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch break :blk false;
        defer params.deinit();
        break :blk paramsNameActiveSession(state, params.value);
    };
    if (!matches) {
        return writeTurnRpcError(state, alloc, msg.id, ErrorCode.invalid_request, "Session does not match the active session");
    }
    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try writeTurnStatusJson(&response.writer, session.session_id, turnSnapshot(state));
    try state.writer.writeResponse(alloc, msg.id, response.writer.buffered());
}

pub fn handlePrompt(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    captured_mode: []const u8,
    captured_permission_mode: PermissionMode,
    usage_total: *types.Usage,
) !TerminalOutcome {
    return handlePromptWithInputId(state, alloc, msg, captured_mode, captured_permission_mode, state.bash_first, usage_total, null, null);
}

/// Pure, I/O-free check for a bare `/compact` ACP prompt. Rejects any prompt
/// with non-text content blocks (images, resources, resource links, etc.) or
/// recovery/rerun metadata (`continueRecovery`, `freshOutput`, `rerun`), and
/// fast-paths out without JSON parsing when neither `"compact"` nor a `\u`
/// escape, which could spell it, appears in `params_raw`, so the reader
/// thread never touches the filesystem or decodes attachments (`RULES.md`
/// R2.1, R2.4).
pub fn isManualCompactParams(
    state: *const server.ServerState,
    session: *const server.ActiveSessionState,
    alloc: Allocator,
    params_raw: ?[]const u8,
) Allocator.Error!bool {
    if (comptime host_target.is_wasm) return false;
    if (state.cfg.minimalKernel() or session.sink.keeps(.checkpoints)) return false;
    const raw = params_raw orelse return false;
    if (std.mem.find(u8, raw, "compact") == null and std.mem.find(u8, raw, "\\u") == null) return false;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const obj = parsed.value.object;
    if ((acp_types.fxMetaBool(obj, "continueRecovery") orelse false) or
        (acp_types.fxMetaBool(obj, "freshOutput") orelse false) or
        hasRerunMeta(obj)) return false;
    const prompt_arr = obj.get("prompt") orelse return false;
    if (prompt_arr != .array or prompt_arr.array.items.len == 0) return false;

    var matched = false;
    for (prompt_arr.array.items) |block| {
        if (block != .object) return false;
        const kind = block.object.get("type") orelse return false;
        if (kind != .string or !std.mem.eql(u8, kind.string, "text")) return false;
        const content = block.object.get("text") orelse return false;
        if (content != .string) return false;
        const trimmed = std.mem.trim(u8, content.string, " \t\r\n");
        if (trimmed.len == 0) continue;
        if (matched or !std.mem.eql(u8, trimmed, "/compact")) return false;
        matched = true;
    }
    return matched;
}

/// Whether the prompt carries `_meta.fx.rerun`. It is a list of call ids on
/// the wire, so any value but null or false counts.
fn hasRerunMeta(obj: std.json.ObjectMap) bool {
    const value = acp_types.fxMetaField(obj, "rerun") orelse return false;
    return switch (value) {
        .null => false,
        .bool => |set| set,
        else => true,
    };
}

fn noContextToCompactOutcome(session: *server.ActiveSessionState) TerminalOutcome {
    if (session.session_rt.agent.requested_compaction != null) {
        debug_trace.logf("agent", "dropping the requested compaction: /compact found nothing to compact", .{});
        session.session_rt.agent.requested_compaction = null;
    }
    return .{ .rpc_error = .{
        .code = ErrorCode.invalid_request,
        .message = activity_status.compactionFeedbackLabel(.{ .outcome = .no_op }),
    } };
}

/// The terminal app's text for the same failure. Almost every failure here
/// comes after the compactor chose turns to summarize, so it counts as one
/// in the summary.
fn manualCompactFailureMessage(err: anyerror) []const u8 {
    var feedback = compaction_activity.failure(err, .summary, false);
    // A session write that failed with an I/O fault may still have landed.
    if (session_adapter.writeMayHaveLanded(err)) feedback.publication = .uncertain;
    return activity_status.compactionFeedbackLabel(feedback);
}

/// What `/compact` does once the compactor has found turns to compact, before
/// any request: a `/compact` that finds none drops nothing, so it notes nothing.
const ManualCompactStart = struct {
    arena: Allocator,
    ctx: *AcpContext,
    deps: *const agent_runtime.AgentRuntimeDeps,
    model: []const u8,

    fn run(raw: *anyopaque) anyerror!void {
        const self: *const ManualCompactStart = @ptrCast(@alignCast(raw));
        sendManualCompactionNote(self.arena, self.ctx, self.deps.agent_stream_provider, self.model);
    }
};

/// Sent before the compaction sends anything, so the client's stop, which
/// sends `session/cancel`, still cancels it with nothing lost. A client that
/// set `session.notices` gets an `info` Session Notice; any other gets agent
/// text inside the `/compact` prompt. The model never reads it.
fn sendManualCompactionNote(arena: Allocator, ctx: *AcpContext, route: agent_stream_provider.Provider, model: []const u8) void {
    const note = agent_runtime.manualCompactionNote(arena, route, model, .stop_prompt) catch |err| {
        debug_trace.logf("acp", "manual compaction note not built: {s}", .{@errorName(err)});
        return;
    } orelse return;
    const sent = if (ctx.state.client_notices) ctx.sendNotice(.info, note) else ctx.sendNoticeAsText(ctx.operationalMessageId(), note);
    // A closed client or no memory drops the note; the compaction still answers its prompt.
    sent catch |err| debug_trace.logf("acp", "dropped the manual compaction note: bytes={d}: {s}", .{ note.len, @errorName(err) });
}

fn handleManualCompact(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    session: *server.ActiveSessionState,
    captured_mode: []const u8,
    captured_permission_mode: PermissionMode,
    prompt_input: *const ParsedPromptInput,
    usage_total: *types.Usage,
) !TerminalOutcome {
    if (session.cancel_flag.load(.seq_cst)) return .{ .stop_reason = .cancelled };
    if (session.session_rt.historyLen() == 0) {
        return noContextToCompactOutcome(session);
    }

    session.pending_prompt_id = msg.id;
    defer session.pending_prompt_id = null;

    var ctx = AcpContext{
        .alloc = alloc,
        .state = state,
        .session_id = session.session_id,
        .user_turn_id = nextPromptTurnId(),
        .captured_mode = captured_mode,
        .captured_permission_mode = captured_permission_mode,
    };
    defer ctx.deinitPublishedToolCalls();

    var hook_bridge: libfx_hooks.Bridge = undefined;
    if (session.observer_hooks) |hook_config| {
        hook_bridge.init(alloc, &state.writer, session.session_id, prompt_input.turn_id, hook_config);
        if (hook_bridge.enabled) {
            ctx.observer = &hook_bridge.observer;
            ctx.observer.?.beginTurn("/compact", false);
        }
    }
    var observer_outcome: observation.TurnOutcome = .failed;
    defer if (ctx.observer) |observer| observer.endTurn(
        if (session.cancel_flag.load(.seq_cst) and observer_outcome != .completed) .cancelled else observer_outcome,
        null,
    );

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var sign_in = try TurnSignIn.capture(alloc, state, session);
    defer sign_in.deinit(alloc);

    const history = try session.session_rt.snapshotHistory(alloc);
    defer types.freeHistoryTurnSlice(alloc, history);

    const deps = agentRuntimeDeps(&ctx);
    var start: ManualCompactStart = .{ .arena = arena, .ctx = &ctx, .deps = &deps, .model = session.model };
    const capabilities = agent_runtime.manualCompactionCapabilities(&deps, arena, session.model);
    // The summary request takes the session's turn settings, as its prompts
    // do, so it sends their routing too.
    const turn_config = buildAgentConfig(state, session, .{ .custom_tool_guidance = "" });
    const settings = &session.turn_settings;
    const provider_options = turn_config.requestProviderOptions(
        model_capabilities.resolveProviderOptionsForCapabilities(capabilities, settings.effort, settings.fast_mode),
        settings.gatewayRouting(session.provider),
    );

    var compact_usage: types.Usage = .{};
    defer {
        if (compact_usage.input_tokens != null or
            compact_usage.output_tokens != null or
            compact_usage.cache_read_tokens != null or
            compact_usage.cache_write_tokens != null or
            compact_usage.reasoning_tokens != null)
        {
            usage_total.add(compact_usage);
            SessionCallbacks.replyUsage(@ptrCast(&ctx), compact_usage) catch |err| {
                debug_trace.logf("session", "event=manual_compact_usage_record_failed surface=acp err={s}", .{@errorName(err)});
            };
        }
    }

    var summary_model: agent_runtime.CompactorCaller = .{
        .observer = ctx.observer,
        .stream_provider = deps.agent_stream_provider,
        .provider = session.provider,
        .model = session.model,
        .api_key = sign_in.api_key,
        .credential_source = sign_in.credential_source,
        .account_id = sign_in.account_id,
        .gateway_team = sign_in.gateway_team,
        .session_id = session.session_id,
        // /compact runs on the ACP session itself, which is always the main agent.
        .agent_trace = .{ .kind = .main },
        .retry_count = state.cfg.gateway_retry_count,
        .provider_options = provider_options,
        .max_output_tokens = model_capabilities.requestOutputTokens(capabilities),
        .capabilities_context = deps.ctx,
        .capabilities_fn = deps.available_model_capabilities,
        .usage_total = &compact_usage,
        .renewal_deps = &deps,
    };
    defer summary_model.deinit();

    const refold = try agent_runtime.keptReasoningToRefold(arena, deps.agent_stream_provider, history);
    const toolbox_menu = try session.session_rt.agent.compactionToolboxMenu(alloc, arena, history);
    // The summary works in `c_allocator` under the arena, which frees as the
    // summary goes (`compactor.compact`).
    var result = agent_runtime.compactContext(arena, std.heap.c_allocator, &deps, .{
        .activity_origin = .manual,
        .before_summary = .{ .context = &start, .run_fn = ManualCompactStart.run },
        .compactor = .{
            .history = history,
            .append_messages = session_runtime.appendHistoryChatMessages,
            .size = try agent_runtime.manualCompactionSize(arena, &session.session_rt.agent, history, capabilities, session.turn_settings.auto_compact_percent, session.provider, session.model),
            .caller = summary_model.caller(),
            .records = if (sessionChildCapability(session)) |capability| result_store.compactorStore(capability) else null,
            .cancel_flag = &session.cancel_flag,
            .trace_ctx = .{ .turn_id = ctx.user_turn_id },
            .toolbox_menu = toolbox_menu,
            .toolbox_name = toolbox.call_name,
            .fold_every_turn = refold != null,
        },
    }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (err == error.Cancelled and session.cancel_flag.load(.seq_cst)) {
            return .{ .stop_reason = .cancelled };
        }
        return .{ .rpc_error = .{
            .code = if (err == error.NothingToCompact) ErrorCode.invalid_request else ErrorCode.internal_error,
            .message = manualCompactFailureMessage(err),
        } };
    };
    if (result) |*outcome| {
        defer outcome.deinit();
        session.context_used.store(0, .release);
        observer_outcome = .completed;
        return .{ .stop_reason = .end_turn };
    }
    if (session.cancel_flag.load(.seq_cst)) return .{ .stop_reason = .cancelled };
    return noContextToCompactOutcome(session);
}

const PromptExitScope = struct {
    state: *server.ServerState,
    session: *server.ActiveSessionState,
    alloc: Allocator,
    unused_v2_input_id: ?u64 = null,
    prior_image_catalog: ?*?[]types.ImageAttachment = null,
    prompt_input: ?*ParsedPromptInput = null,
    clear_pending_prompt_id: bool = false,
    ctx: ?*AcpContext = null,
    end_observer_turn: bool = false,
    recovery_checkpoint: ?*?session_codec.RecoveryCheckpoint = null,
    native_taken: ?*?session_runtime.SessionRuntime.TakenTurn = null,
    tool_projection: ?*tool_projection_mod.EffectiveToolProjection = null,
    owned_prompt: ?[]const u8 = null,
    skill_catalog: ?*skill_runtime.CatalogLease = null,
    host_instructions: ?[]const u8 = null,
    context_history: ?[]types.HistoryTurn = null,
    context_snapshot: ?*context_contract.GatheredContextSnapshot = null,
    authorized_image_catalog: ?[]types.ImageAttachment = null,
    sign_in: ?*TurnSignIn = null,
    first_grants: ?[]types.PermissionGrant = null,
    dynamic_tool_arena: ?*std.heap.ArenaAllocator = null,
    complete_title_task: bool = false,
    /// fork(byok): the prompter this turn lent its session's commands' `fxtool`.
    tool_bridge_turn: ?*BridgeTurnAsker = null,

    noinline fn release(self: *const PromptExitScope) void {
        // fork(byok): first, since a question of the turn uses the turn's
        // context and observer.
        if (self.tool_bridge_turn) |asker| asker.end();
        if (self.complete_title_task and self.session.title_task != null) {
            completeAcpTitleTask(self.state, self.session);
        }
        if (self.dynamic_tool_arena) |arena| arena.deinit();
        if (self.first_grants) |grants| types.freePermissionGrantSlice(self.alloc, grants);
        if (self.sign_in) |s| s.deinit(self.alloc);
        if (self.authorized_image_catalog) |cat| types.freeImageAttachmentSlice(self.alloc, cat);
        if (self.context_snapshot) |snap| snap.deinit(self.alloc);
        if (self.context_history) |hist| types.freeHistoryTurnSlice(self.alloc, hist);
        if (self.host_instructions) |s| self.alloc.free(s);
        if (self.skill_catalog) |cat| cat.deinit();
        if (self.owned_prompt) |s| self.alloc.free(s);
        if (self.tool_projection) |proj| proj.deinit(self.alloc);
        if (self.native_taken) |taken_ptr| {
            if (taken_ptr.*) |taken| returnStoppedTurn(self.state.alloc, self.session, taken);
        }
        if (self.recovery_checkpoint) |cp_ptr| {
            if (cp_ptr.*) |*cp| cp.deinit(self.alloc);
        }
        if (self.end_observer_turn) {
            if (self.ctx.?.observer) |observer| {
                observer.endTurn(if (self.session.cancel_flag.load(.seq_cst)) .cancelled else .failed, null);
            }
        }
        if (self.ctx) |ctx| ctx.deinitPublishedToolCalls();
        if (self.clear_pending_prompt_id) self.session.pending_prompt_id = null;
        if (self.prompt_input) |pi| pi.deinit(self.alloc);
        if (self.prior_image_catalog) |cat_ptr| {
            if (cat_ptr.*) |cat| types.freeImageAttachmentSlice(self.alloc, cat);
        }
        if (self.unused_v2_input_id) |id| server.withdrawUnusedV2Input(self.session, id);
    }
};

pub fn handlePromptWithInputId(
    state: *server.ServerState,
    alloc: Allocator,
    msg: *jsonrpc.Message,
    captured_mode: []const u8,
    captured_permission_mode: PermissionMode,
    captured_bash_first: types.BashFirstPreference,
    usage_total: *types.Usage,
    v2_input_id: ?u64,
    preclassified_manual_compact: ?bool,
) !TerminalOutcome {
    const session = if (state.active_session) |*active| active else return .{
        .rpc_error = no_active_session_rpc_error,
    };
    var scope: PromptExitScope = .{
        .state = state,
        .session = session,
        .alloc = alloc,
        .unused_v2_input_id = v2_input_id,
    };
    defer scope.release();
    const selected = server.selectCredentialForProvider(state, session.provider) catch |err| {
        const message = switch (err) {
            error.GoogleSignInRequired => credentials.google_sign_in_required_message,
            error.GoogleSessionDamaged => credentials.google_session_damaged_message,
            else => return err,
        };
        return .{ .rpc_error = .{ .code = ErrorCode.invalid_request, .message = message } };
    };
    if (!selected) {
        return .{ .rpc_error = .{
            .code = ErrorCode.invalid_request,
            .message = server.missingCredentialMessage(session.provider),
        } };
    }
    if (!ultrafastPromptAllowed(state, session)) {
        return .{ .rpc_error = .{
            .code = ErrorCode.invalid_request,
            .message = "Ultrafast mode requires a verified compatible Gateway model",
        } };
    }

    const params = msg.params_raw orelse {
        return .{
            .rpc_error = .{
                .code = ErrorCode.invalid_params,
                .message = "Missing params",
            },
        };
    };

    var prior_image_catalog_opt: ?[]types.ImageAttachment = try session.session_rt.snapshotImageCatalog(alloc, &.{});
    scope.prior_image_catalog = &prior_image_catalog_opt;
    // The turn a stop left open carries the images it was given.
    if (session.sink.leftTurn()) |left| {
        const merged = try session_runtime.merge_image_catalog_history_turn(alloc, prior_image_catalog_opt.?, left);
        types.freeImageAttachmentSlice(alloc, prior_image_catalog_opt.?);
        prior_image_catalog_opt = merged;
    }
    const prior_image_catalog = prior_image_catalog_opt.?;
    const next_image_id = (try image_attachments.calculate_next_image_id(prior_image_catalog)).next_id;
    var prompt_input = parsePromptInputWithFirstImageId(
        alloc,
        params,
        next_image_id,
        state.cfg.host_attachments,
    ) catch |err| {
        return promptInputFailure(err);
    };
    scope.prompt_input = &prompt_input;
    if (prompt_input.pending_images.len > 0) {
        if (!session.sink.keeps(.whole_session) and !session.sink.keeps(.prompt_images)) {
            // libfx kernel session: images stay in memory and ride the kernel
            // checkpoint, so no filesystem snapshot backend is needed.
            if (!fitsLibfxPrompt(prompt_input.pending_images)) {
                return promptInputFailure(error.PromptImagesTooLarge);
            }
            prompt_input.captureImagesInline(alloc) catch |err| {
                return promptInputFailure(err);
            };
            try prompt_input.noteStoredImages(session.sink);
        } else {
            if (comptime host_target.is_wasm) {
                return promptInputFailure(error.UnsupportedPromptImage);
            }
            var temporary_snapshot_dir: ?[]u8 = null;
            defer if (temporary_snapshot_dir) |path| alloc.free(path);
            // Captured into a temporary folder; the turn keeps the bytes
            // (D44).
            const snapshot_dir = try session_store.imageSnapshotTempDir(alloc, &temporary_snapshot_dir);
            defer alloc.free(snapshot_dir);
            prompt_input.captureImages(alloc, snapshot_dir) catch |err| {
                return promptInputFailure(err);
            };
            image_attachments.inlineCapturedSnapshots(alloc, prompt_input.images) catch |err| {
                return promptInputFailure(err);
            };
        }
    }
    const prompt_text = prompt_input.text;

    if (prompt_input.continue_recovery and prompt_text.len != 0) {
        return .{
            .rpc_error = .{
                .code = ErrorCode.invalid_params,
                .message = "Recovery continuation cannot include a new prompt",
            },
        };
    }
    if (!prompt_input.continue_recovery and prompt_text.len == 0) {
        return .{
            .rpc_error = .{
                .code = ErrorCode.invalid_params,
                .message = "Empty prompt",
            },
        };
    }

    const is_manual_compact = preclassified_manual_compact orelse
        try isManualCompactParams(state, session, alloc, msg.params_raw);
    if (is_manual_compact) {
        server.withdrawUnusedV2Input(session, scope.unused_v2_input_id);
        scope.unused_v2_input_id = null;
        return handleManualCompact(state, alloc, msg, session, captured_mode, captured_permission_mode, &prompt_input, usage_total);
    }

    // The prompt's attached files stay out of the instructions: the runtime
    // delivers their folders' rules as a note on the turn's own message.
    try refreshProjectContext(state, alloc);

    session.pending_prompt_id = msg.id;
    scope.clear_pending_prompt_id = true;

    var ctx = AcpContext{
        .alloc = alloc,
        .state = state,
        .session_id = session.session_id,
        .user_turn_id = nextPromptTurnId(),
        .captured_mode = captured_mode,
        .captured_permission_mode = captured_permission_mode,
        .bash_first = captured_bash_first,
        .current_prompt_input = &prompt_input,
    };
    scope.ctx = &ctx;
    // A web host opens its steering before it sends the prompt, so a cancel
    // that closes it before the turn's first pulse still reads as the user's,
    // as one in a retry wait does (`cancelOnHostSteeringClosed`).
    if (comptime host_target.is_wasm) {
        if (js_host_steering.state() == .open) ctx.saw_host_steering_open = true;
    }

    var hook_bridge: libfx_hooks.Bridge = undefined;
    if (session.observer_hooks) |hook_config| {
        const turn_id = prompt_input.turn_id orelse session.sink.openTurnId();
        hook_bridge.init(alloc, &state.writer, session.session_id, turn_id, hook_config);
        if (hook_bridge.enabled) ctx.observer = &hook_bridge.observer;
    }
    scope.end_observer_turn = true;
    // fork(byok): while this request runs, a person can answer the session's
    // commands' `fxtool` prompts in this turn.
    var tool_bridge_turn: BridgeTurnAsker = undefined;
    if (toolBridgeRuns(state)) {
        tool_bridge_turn = .{ .ctx = &ctx, .lease = &state.tool_bridge_lease, .turn = ctx.user_turn_id, .agent = state.tool_bridge_lease.agentId() };
        tool_bridge_turn.start();
        scope.tool_bridge_turn = &tool_bridge_turn;
    }

    var recovery_checkpoint: ?session_codec.RecoveryCheckpoint = null;
    scope.recovery_checkpoint = &recovery_checkpoint;
    var continued_turn: ?continuation.Stop = null;
    var recovery_resume: ?types.RecoveryResume = null;
    // A native resume takes its turn out of the history until the continued
    // turn reaches it. An error, or a turn whose save fails, ends the
    // continuation and puts the turn back, so the next prompt, a retry, and a
    // reload all still read the stopped turn.
    var native_taken: ?session_runtime.SessionRuntime.TakenTurn = null;
    scope.native_taken = &native_taken;
    if (session.sink.keeps(.input_placement)) {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        try session.sink.unplacedInputsEnd(alloc);
    }
    if (prompt_input.continue_recovery and session.sink.keeps(.checkpoints)) {
        // A session whose host keeps checkpoints resumes the turn a stop left.
        if (session.sink.leftTurn() == null) return noInterruptedTurn();
        // A turn its host cancelled ends as cancelled, with no rerun and no
        // model request, whether the store holds the cancel or the host
        // does (D108, `tests/tla/sdk/CancelMark.tla` `CancelledTurnNeverSent`).
        if (session.sink.leftTurnCancelled() or prompt_input.resume_cancelled) {
            try endCancelledResume(alloc, state.alloc, session);
            return .{ .stop_reason = .cancelled };
        }
        var answered_step: ?usize = null;
        var yielded_turn = false;
        var crashes: u8 = 0;
        const resumed_mark = resumed: {
            session.session_write_mutex.lockUncancelable(io_mod.getIo());
            defer session.session_write_mutex.unlock(io_mod.getIo());
            // Inputs the stopped turn accepted and never placed go to the
            // model with the resume, and its first progress places them.
            const left = (try session.sink.takeLeftTurn(alloc)) orelse return noInterruptedTurn();
            recovery_checkpoint = left.checkpoint;
            answered_step = left.answered_step;
            yielded_turn = left.yielded;
            // A host that stopped the turn itself closed it, so that stop is not a death.
            const stop: recovery_rules.Stop = if (yielded_turn) .yield else if (prompt_input.host_stopped) .close else .crash;
            crashes = recovery_rules.crashesAfter(left.crashes, stop);
            break :resumed try session.sink.continueTurn(null, crashes);
        };
        // Stored before a rerun or a send, so a death after it still counts.
        // A cancel refuses the store. The turn then reruns nothing and ends
        // at its first cancel check, saved as interrupted; one that steering
        // takes on stores the count with the progress before its request.
        const resumed_stored = if (session.sink.store(resumed_mark)) true else |err| stored: {
            if (err != error.Cancelled) return err;
            debug_trace.logf("session", "event=libfx_journal_resume_store_cancelled session={s} next=progress_barrier", .{session.session_id});
            session.session_write_mutex.lockUncancelable(io_mod.getIo());
            defer session.session_write_mutex.unlock(io_mod.getIo());
            session.sink.resumeStoreRefused();
            break :stored false;
        };
        session.sink.dropLeftTurn();
        recovery_resume = .{ .crashes = crashes };
        continued_turn = if (yielded_turn) .yielded else .interrupted;
        // At the crash-loop guard the turn ends with no rerun and no send.
        const rerun_step = if (recovery_rules.stopsTurn(crashes) or !resumed_stored) null else answered_step;
        // Calls the crash left running that the host asked to run again do
        // so before the turn continues, and their results replace the answer
        // that they may have partly run.
        if (rerun_step) |step| if (prompt_input.rerun_call_ids.len > 0) {
            if (ctx.observer) |observer| observer.beginTurn(recovery_checkpoint.?.user.text, true);
            _ = try session_sink.rerunCalls(alloc, &recovery_checkpoint.?, step, ResumeRerun{
                .ctx = &ctx,
                .cancel_flag = &session.cancel_flag,
                .max_result_bytes = session.turn_settings.max_tool_result_bytes,
                .call_ids = prompt_input.rerun_call_ids,
            }, ctx.observer);
        };
    } else if (prompt_input.continue_recovery and session.sink.keeps(.request_records)) {
        // A native session continues the turn its log left open, as the same turn.
        const found = (try session.sink.interruptedRequest()) orelse return noInterruptedTurn();
        if (prompt_input.rerun_call_ids.len > 0) {
            // A native log has no journal to answer a rerun from, so the ids are dropped.
            debug_trace.logf("session", "event=acp_resume_rerun_ignored count={d} reason=native_log_has_no_journal", .{prompt_input.rerun_call_ids.len});
        }
        native_taken = session.session_rt.takeNewestTurn() orelse return noInterruptedTurn();
        const entry = switch (native_taken.?.turn) {
            .interrupted => |value| value,
            else => return noInterruptedTurn(),
        };
        recovery_checkpoint = try session_codec.stoppedTurnCheckpoint(
            alloc,
            entry,
            session.provider,
            session.model,
            if (found.yielded) .yielded else .interrupted,
        );
        // The log holds the turn's own pieces; the continuation writes only the notice.
        try session.sink.store(try session.sink.continueTurn(&entry.execution, found.crashes));
        continued_turn = if (found.yielded) .yielded else .interrupted;
        recovery_resume = .{ .record = resumeRecord(found.record, found.yielded), .crashes = found.crashes };
    } else if (prompt_input.continue_recovery) {
        return .{
            .rpc_error = .{
                .code = ErrorCode.invalid_params,
                .message = "This session does not support durable recovery",
            },
        };
    } else if (session.sink.leftTurnEnded()) |turn| {
        // A new prompt instead of a resume ends the turn a stop left as
        // interrupted, and one its host cancelled as cancelled.
        try persistAcpHistoryTurn(alloc, session, turn, null, null);
        session.sink.dropLeftTurn();
    }

    if (session.sink.keeps(.checkpoints)) {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        // A new turn's first progress records the host's id for it; a
        // resumed turn keeps the id it started with.
        session.sink.turnStarting(prompt_input.turn_id, prompt_input.yield_at_ms);
        // A follow-up's turn places it in its first progress, a barrier. The
        // web core records its acceptance only now.
        if (prompt_input.input_id) |input_id| {
            if (!prompt_input.input_accepted) _ = try session.sink.inputAccepted(prompt_input.text, input_id, .follow_up);
            try session.sink.followUpPlaced(input_id);
        }
    }

    // A saved prompt opens its turn before the model is asked, so a full or
    // read-only disk fails the prompt without a model call, and a journal
    // stores the prompt before the model sees it.
    if (session.sink.keeps(.turns)) {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        try session.sink.openTurn();
    }

    // The arena lives to the end of the prompt, past the report turns that
    // reuse `agent_config`.
    var dynamic_tool_arena = std.heap.ArenaAllocator.init(alloc);
    scope.dynamic_tool_arena = &dynamic_tool_arena;
    const initial_dynamic_tools = try initialDynamicTools(&ctx, dynamic_tool_arena.allocator());
    const code_mode = toolBridgeServes(state);
    const code_mode_tools = try codeModeTools(dynamic_tool_arena.allocator(), state, code_mode, initial_dynamic_tools);
    const web_search_options = webSearchProjectionOptions(state, session.provider, session.model);
    var tool_projection = try shell_projection.buildModelToolProjection(alloc, state.cfg.mode_registry, activeToolSet(state), captured_mode, .{
        .permission_mode = captured_permission_mode,
        .permission_rules = session.permission_rules,
        .subagent_available = state.subagent_host != null,
        .behind_toolbox = state.toolbox_behind.slice(),
        .bash_first = captured_bash_first,
        .web_search_available = web_search_options.available,
        .web_search_function = web_search_options.function,
        .code_mode = code_mode,
        .code_mode_tools = code_mode_tools,
    }, .{ .runner = if (comptime host_target.is_wasm) false else state.sandbox_policy != null });
    scope.tool_projection = &tool_projection;

    const owned_prompt = try alloc.dupe(
        u8,
        if (recovery_checkpoint) |checkpoint| checkpoint.user.text else prompt_text,
    );
    scope.owned_prompt = owned_prompt;

    var skill_catalog: skill_runtime.CatalogLease = if (!state.cfg.minimalKernel()) state.skills.acquireCatalog() else .{};
    if (!state.cfg.minimalKernel()) scope.skill_catalog = &skill_catalog;
    const host_instructions = try client_instructions.compose(
        alloc,
        state.host_instructions,
        session.client_system_prompt,
    );
    scope.host_instructions = host_instructions;
    for (state.context_snapshot.notices) |notice| try pushContextNotice(@ptrCast(&ctx), notice);

    session.session_rt.setConversationLanguageFromUserMessage(owned_prompt);
    const context_history = try session.session_rt.snapshotHistory(alloc);
    scope.context_history = context_history;
    var context_snapshot = try state.context_snapshot.dupe(alloc);
    scope.context_snapshot = &context_snapshot;
    // The ACP client sends what its person typed. A continued turn keeps the
    // author of the message that opened it, so one a subagent's report opened
    // trusts the user's last request when it starts, never the report, as the
    // report's own turn did (`runReportTurns`).
    const prompt_author: types.MessageAuthor = if (recovery_checkpoint) |checkpoint| checkpoint.user.author else .user;

    const current_images = if (recovery_checkpoint) |checkpoint| checkpoint.user.images else prompt_input.images;
    const authorized_image_catalog = if (recovery_checkpoint != null)
        prior_image_catalog
    else
        try session.session_rt.snapshotImageCatalog(alloc, current_images);
    if (recovery_checkpoint == null) scope.authorized_image_catalog = authorized_image_catalog;

    var sign_in = try TurnSignIn.capture(alloc, state, session);
    scope.sign_in = &sign_in;
    const first_grants = try copySessionGrants(alloc, state, session);
    scope.first_grants = first_grants;
    var job: worker_runtime.QueuedPrompt = .{
        // fork(byok): named here, before the turn runs, for `fx/turn/*`.
        .turn_id = if (recovery_checkpoint) |checkpoint| checkpoint.turn_id else debug_trace.nextTurnId(),
        .input_id = scope.unused_v2_input_id,
        .prompt = @constCast(owned_prompt),
        .author = prompt_author,
        .images = @constCast(current_images),
        .authorized_image_catalog = authorized_image_catalog,
        .model = session.model,
        .api_key = &.{},
        .provider = session.provider,
        .agent_settings = session.turn_settings,
        .permission_mode = captured_permission_mode,
        .history = context_history,
        .unversioned_history_count = session.session_rt.unversionedHistoryEnd(),
        .grants = first_grants,
        .context_snapshot = context_snapshot,
        .attached_files = .{
            .targets = prompt_input.targets,
            .omissions = prompt_input.omissions,
            .omission_summary = prompt_input.omission_summary,
        },
        .resumed = .{
            .checkpoint = recovery_checkpoint,
            .request = recovery_resume,
            .stop = continued_turn,
            // An ACP client keeps what the turn sent before it stopped; an
            // engine in a new process says it holds none of it.
            .source_presented = recovery_checkpoint != null and !prompt_input.fresh_output,
        },
    };
    sign_in.apply(&job);

    // A turn whose completions report no tokens sends no `usage_update`.
    session.context_used.store(0, .release);
    const deps = agentRuntimeDeps(&ctx);
    var agent_config = buildAgentConfig(state, session, .{
        .skill_catalog = .{ .skills = skill_catalog.items, .diagnostics = skill_catalog.diagnostics },
        .host_instructions = host_instructions,
        .initial_dynamic_tools = initial_dynamic_tools,
        .advertised_tool_names = tool_projection.advertised_names,
        .advertised_functions = tool_projection.advertised_functions,
        .custom_tool_guidance = tool_projection.custom_guidance,
    });
    agent_config.session_child_capability = sessionChildCapability(session);
    agent_config.toolbox_behind = tool_projection.toolbox_builtins;
    agent_config.code_mode_hint_tools = try codeModeHintTools(dynamic_tool_arena.allocator(), &tool_projection, code_mode_tools);
    maybeStartAcpTitleTask(state, session, owned_prompt, recovery_checkpoint != null, ctx.observer);
    scope.complete_title_task = true;
    scope.unused_v2_input_id = null;
    server.noteActiveTurn(state, job.turn_id);
    const first_turn = agent_runtime.processAgentPrompt(&session.session_rt.agent, &deps, null, .{
        .view = state.lifecycle_view,
        .scope = .{
            .kind = .acp,
            .workspace_root = session.workspace_root,
            .session_id = session.session_id,
        },
        .outcome_allocator = alloc,
    }, agent_config, job);
    // The next turn starts the agent's usage over, so this turn's is added to
    // the prompt's now, however it ended. The agent's own count stays as it
    // is: a checkpoint saves it.
    usage_total.add(session.session_rt.agent.turn_usage);
    return endPrompt(state, session, alloc, &ctx, &deps, agent_config, job, usage_total, &prompt_input, &native_taken, first_turn);
}

/// Ends a prompt once its first turn returned `first_turn`. A native resume's
/// stopped turn goes back first, unless the continued turn holds it: a
/// dropped turn's close, a report turn, and the session info all read the
/// history after it. A yielded turn stays open in the log, where its resume
/// reads it, so its copy is freed.
fn endPrompt(
    state: *server.ServerState,
    session: *server.ActiveSessionState,
    alloc: Allocator,
    ctx: *AcpContext,
    deps: *const agent_runtime.AgentRuntimeDeps,
    agent_config: agent_runtime.Config,
    job: worker_runtime.QueuedPrompt,
    usage_total: *types.Usage,
    prompt_input: *ParsedPromptInput,
    native_taken: *?session_runtime.SessionRuntime.TakenTurn,
    first_turn: anyerror!void,
) !TerminalOutcome {
    if (native_taken.*) |taken| {
        const yielded = if (first_turn) |_| false else |err| err == error.TurnYielded;
        if (ctx.history_committed or yielded) {
            types.freeHistoryTurn(state.alloc, taken.turn);
        } else returnStoppedTurn(state.alloc, session, taken);
        native_taken.* = null;
    }
    first_turn catch |err| {
        if (yieldedTurnStop(err)) |stop| {
            prompt_input.retainImageSnapshots();
            return stop;
        }
        if (err == error.NonInteractivePermissionRequired) {
            ctx.applyRefusalStopReason();
        } else if (err == error.Cancelled and session.cancel_flag.load(.seq_cst)) {
            // A cancel that arrived while a journal barrier was pending ends
            // the turn as interrupted, as a cancel anywhere else does.
            ctx.stop_reason = .cancelled;
            // If the commit fails, the turn still ends below.
            commitCancelledJournalTurn(alloc, state.alloc, session, prompt_input) catch |commit_err| {
                debug_trace.logf("session", "event=libfx_journal_interrupted_commit_failed err={s}", .{@errorName(commit_err)});
            };
        } else if (refusesAfterContentFilter(err, ctx.content_filter_blocked, state.cfg.minimalKernel())) {
            // The turn ends as a failed one does, but the client gets a
            // refusal it can show instead of an error. A turn fx kept ends
            // with end_turn, so ACP keeps it in the next prompt.
            ctx.refuseAfterContentFilter();
            dropRefusedV2Turn(state, session, ctx.stop_reason);
            endJournalTurn(alloc, state.alloc, session) catch |end_err| {
                debug_trace.logf("session", "event=libfx_journal_turn_end_failed err={s} turn_err={s}", .{ @errorName(end_err), @errorName(err) });
            };
            return .{ .stop_reason = ctx.stop_reason };
        } else {
            // The turn's own failure is the one to report.
            endJournalTurn(alloc, state.alloc, session) catch |end_err| {
                debug_trace.logf("session", "event=libfx_journal_turn_end_failed err={s} turn_err={s}", .{ @errorName(end_err), @errorName(err) });
            };
            dropFailedV2Turn(state, session, err);
            return promptExecutionFailure(err);
        }
    };
    dropRefusedV2Turn(state, session, ctx.stop_reason);
    try endJournalTurn(alloc, state.alloc, session);
    var report_base = job;
    report_base.grants = &.{};
    if (try runReportTurns(state, session, alloc, ctx, deps, agent_config, report_base, usage_total)) |outcome| {
        prompt_input.retainImageSnapshots();
        return outcome;
    }
    prompt_input.retainImageSnapshots();
    completeAcpTitleTask(state, session);
    try sessions.sendActiveSessionInfoUpdate(state, alloc);
    try sessions.sendActiveSessionUsageUpdate(state, alloc);

    // A steer's interrupt the turn finished before reaching is not a cancel.
    if (state.cfg.minimalKernel()) server.releaseSteeringInterrupt(state);
    if (session.cancel_flag.load(.seq_cst)) {
        ctx.stop_reason = .cancelled;
    }

    return .{ .stop_reason = ctx.stop_reason };
}

/// Starts background title generation for a fresh persisted ACP session. The
/// task runs concurrently with the first prompt turn and is applied by
/// `completeAcpTitleTask` before the session info update goes out. The locally
/// derived title remains when generation is skipped or unavailable.
fn maybeStartAcpTitleTask(
    state: *server.ServerState,
    session: *server.ActiveSessionState,
    prompt_text: []const u8,
    recovery: bool,
    observer: ?*observation.Observer,
) void {
    // Unit tests share the real provider bundles; never spawn network side
    // calls from a test process. Wiring is covered by e2e mock servers.
    if (comptime @import("builtin").is_test) return;
    if (comptime host_target.is_wasm) return;
    if (!state.session_titles or recovery) return;
    if (session.title_task != null) return;
    if (session.session_rt.agent.history.items.len != 0) return;
    const session_id = session.sink.id() orelse return;
    const bundle = state.cfg.provider_set.select(session.provider);
    const provider_title_model = bundle.title_model orelse return;
    // A Token Pass session of a team with Token Pass titles itself with a
    // Token Pass model.
    const title_model = if (session.provider == .gateway)
        token_pass_team.modelForSideCall(.title, session.model, provider_title_model)
    else
        provider_title_model;
    const agent_stream = bundle.agent_stream orelse return;
    const excerpt = session_title_generation.promptExcerpt(prompt_text) orelse return;
    // A custom connection may need no key; its adapter checks the one it gets.
    if (session.credential_source != .host_managed and session.credential_source != .configured and session.api_key.len == 0) return;
    const task = session_title_generation.Task.create(.{
        .observer = observer,
        .session_id = session_id,
        .model = title_model,
        .prompt_excerpt = excerpt,
        .api_key = if (session.api_key.len > 0) session.api_key else null,
        .gateway_team = state.gateway_team,
        .account_id = session.account_id,
        .credential_source = session.credential_source,
        .reads_shared_sign_in = true,
        .stream_provider = agent_stream,
        .gateway_routing = .on(session.provider, session.turn_settings.provider_order, session.turn_settings.provider_strict),
    }) catch return;
    task.spawn() catch |err| {
        debug_trace.logf("session", "event=title_generation result=unavailable reason=spawn err={s}", .{@errorName(err)});
        task.destroy();
        return;
    };
    session.title_task = task;
}

/// Gives the title task a short grace after the turn, then installs the
/// generated title unless the session already carries a user-set title. A
/// title still pending after the grace is dropped, and the session keeps the
/// title derived from its first prompt. No-op without a pending task.
fn completeAcpTitleTask(state: *server.ServerState, session: *server.ActiveSessionState) void {
    _ = state;
    const task = session.title_task orelse return;
    session.title_task = null;
    defer task.destroy();
    task.joinOrCancel(&session.cancel_flag, session_title_generation.after_turn_grace_ms);
    const title = task.takeTitle() orelse return;
    defer std.heap.c_allocator.free(title);
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    if (session.sink.id()) |stored_id| {
        if (!std.mem.eql(u8, stored_id, task.session_id)) {
            debug_trace.logf("session", "event=title_generation_apply result=dropped reason=session_changed session={s}", .{task.session_id});
            return;
        }
        const installed = session.sink.generatedTitle(session.session_rt.agent.history.items, title) catch |err| {
            debug_trace.logf("session", "event=title_generation_apply result=failed session={s} err={s}", .{ task.session_id, @errorName(err) });
            return;
        };
        if (installed) debug_trace.logf("session", "event=title_generation_apply result=installed session={s}", .{task.session_id});
    }
}

pub fn runSubagentChild(
    raw: ?*anyopaque,
    turn: *subagent_execution.TurnContext,
    message: subagent_domain.QueuedMessage,
    admission: subagent_domain.AdmissionSnapshot,
    cancel: *std.atomic.Value(bool),
) subagent_execution.ServiceError!subagent_execution.RunOutcome {
    const state: *server.ServerState = @ptrCast(@alignCast(raw.?));
    const subagent_host = state.subagent_host orelse return error.ProviderFailed;
    const alloc = state.alloc;
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    const active = if (state.active_session) |*session| session else {
        state.subagent_authority_mutex.unlock(io_mod.getIo());
        return error.ProviderFailed;
    };
    const session_id = active.session_id;
    const captured_mode = active.mode;
    // fork(byok): the child follows the connection's bash-first preference.
    const bash_first = state.bash_first;
    // A reload that keeps this child running sets it under this lock, so
    // the turn reads it here once.
    const captured_hooks = active.observer_hooks;
    // A switch of the provider or the model, which a client may send while this subagent works,
    // sets the route under this lock and frees what it held, so the turn reads a copy.
    var route = ModelRoute.take(alloc, state, active) catch |err| {
        state.subagent_authority_mutex.unlock(io_mod.getIo());
        return err;
    };
    // The next prompt gathers the project context again and frees the snapshot this turn would
    // otherwise borrow its bytes from, so the turn holds a copy of its own.
    var project_context = state.context_snapshot.dupe(alloc) catch |err| {
        route.deinit(alloc);
        state.subagent_authority_mutex.unlock(io_mod.getIo());
        return err;
    };
    state.subagent_authority_mutex.unlock(io_mod.getIo());
    defer route.deinit(alloc);
    defer project_context.deinit(alloc);
    var ctx = AcpContext{
        .alloc = alloc,
        .state = state,
        .session_id = session_id,
        .captured_mode = captured_mode,
        .captured_permission_mode = admission.permission_mode,
        .bash_first = bash_first,
        .route = &route,
    };
    defer ctx.deinitPublishedToolCalls();
    var child_bridge: libfx_hooks.Bridge = undefined;
    if (captured_hooks) |hook_config| {
        child_bridge.init(alloc, &state.writer, turn.child_id orelse session_id, message.id, hook_config);
        child_bridge.root_session_id = session_id;
        child_bridge.parent_session_id = admission.parent_id;
        child_bridge.source_session_id = message.source_id;
        child_bridge.work_id = child_bridge.turn_id;
        if (child_bridge.enabled) ctx.observer = &child_bridge.observer;
    }
    const child_web_search = webSearchProjectionOptions(state, admission.provider, admission.model);
    var child_projection = shell_projection.buildModelToolProjection(
        alloc,
        state.cfg.mode_registry,
        builtin_tools.advertisement_set,
        captured_mode,
        .{
            .permission_mode = admission.permission_mode,
            .permission_rules = admission.rules,
            .subagent_available = true,
            .behind_toolbox = state.toolbox_behind.slice(),
            .bash_first = bash_first,
            .web_search_available = child_web_search.available,
            .web_search_function = child_web_search.function,
        },
        .{ .runner = if (comptime host_target.is_wasm) false else state.sandbox_policy != null },
    ) catch return error.OutOfMemory;
    defer child_projection.deinit(alloc);
    var skill_catalog: skill_runtime.CatalogLease = if (!state.cfg.minimalKernel()) state.skills.acquireCatalog() else .{};
    defer if (!state.cfg.minimalKernel()) skill_catalog.deinit();
    // The run's own route copy is the sign-in its tool context sends, so the
    // context borrows it and nothing is copied or left behind (`route.deinit`
    // zeroes it when the run ends).
    const subagent_sign_in: ToolSignIn = .{
        .api_key = route.api_key,
        .credential_source = route.credential_source,
        .account_id = route.account_id,
        .gateway_team = route.gateway_team,
    };
    return subagent_agent_adapter.run(.{
        .toolbox_behind = child_projection.toolbox_builtins,
        .host = subagent_host,
        .tool_context = ctx.toolContextWithSignIn(subagent_sign_in, &.{}),
        .provider_set = state.cfg.provider_set,
        .system_prompt = state.cfg.prompt_policy.systemPromptFor(state.terminal_ui),
        .model_prompt_overlay = state.cfg.prompt_policy.modelPromptOverlay(admission.model),
        .skill_catalog = .{ .skills = skill_catalog.items, .diagnostics = skill_catalog.diagnostics },
        .advertised_tool_names = child_projection.advertised_names,
        .advertised_functions = child_projection.advertised_functions,
        .custom_tool_guidance = child_projection.custom_guidance,
        .context_registry = state.cfg.context_registry,
        .context_enabled = state.context_enabled,
        .project_context = project_context.modelVisibleBytes(),
        .lifecycle_view = state.lifecycle_view,
        .workspace_capture = childCaptureTarget(state),
        // The rule keeps only what this run sends: its own copy of the route.
        .route_credential = .{ .context = state, .prepare_fn = childRouteCredential },
        .credential_refresh_after_ms = route.credential_refresh_after_ms,
    }, turn, message, admission, cancel);
}

/// A subagent's route gets its credential by the main agent's rule.
fn childRouteCredential(
    raw: *anyopaque,
    alloc: Allocator,
    transport: @import("../core/auth/oauth_transport.zig").Provider,
    provider: model_provider.ProviderId,
    copy: subagent_agent_adapter.CredentialInUse,
) subagent_agent_adapter.RouteCredentialError!?credentials.Credential {
    const state: *server.ServerState = @ptrCast(@alignCast(raw));
    return server.prepareChildCredentialForRoute(state, alloc, transport, provider, copy);
}

fn refreshProjectContext(
    state: *server.ServerState,
    alloc: Allocator,
) context_contract.ProviderError!void {
    {
        // A subagent's turn copies the snapshot under this lock when it starts, so what this frees
        // is nobody's but the server's.
        state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
        defer state.subagent_authority_mutex.unlock(io_mod.getIo());
        state.context_snapshot.deinit(alloc);
    }
    if (!state.context_enabled) return;

    const gathered = state.cfg.context_registry.gatherDefaultSnapshot(alloc, .{
        .workspace_root = state.workspace_root,
        .access_scope = state.workspace_access.scope(state.workspace_root),
        .context_limits = state.context_limits,
    }) catch |err| {
        debug_trace.logf("context", "acp gather failed err={s}", .{@errorName(err)});
        return err;
    };
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer state.subagent_authority_mutex.unlock(io_mod.getIo());
    state.context_snapshot = gathered;
}

/// The host's tools, so client-provided tools stay callable on each turn
/// without a search.
fn initialDynamicTools(
    ctx: *AcpContext,
    _: Allocator,
) ![]const agent_stream_provider.DynamicFunctionTool {
    return ctx.state.host_tools.dynamic_tools;
}

/// fork(byok): the host's tools that a command may run again without asking
/// anyone, which CodeMode's guidance names and whose direct results may carry
/// a hint; none when code mode is off. The slice is `arena`'s; the names are
/// `host_tools`' own.
fn codeModeTools(
    arena: Allocator,
    state: *const server.ServerState,
    code_mode: bool,
    host_tools: []const agent_stream_provider.DynamicFunctionTool,
) Allocator.Error![]const tool_projection_mod.CodeModeTool {
    if (!code_mode) return &.{};
    return tool_bridge_agent.rerunnableHostTools(arena, activeToolSet(state).registry, host_tools);
}

/// fork(byok): the tools whose direct results may carry a CodeMode hint this
/// turn (`Config.code_mode_hint_tools`): the names of `tools` when the model
/// was told about `fxtool` and shown the Bash and Zsh idioms the hints write,
/// and none otherwise. The slice is `arena`'s; the names are `tools`' own.
fn codeModeHintTools(
    arena: Allocator,
    projection: *const tool_projection_mod.EffectiveToolProjection,
    tools: []const tool_projection_mod.CodeModeTool,
) Allocator.Error![]const []const u8 {
    if (!projection.code_mode_idioms) return &.{};
    const names = try arena.alloc([]const u8, tools.len);
    for (tools, names) |tool, *name| name.* = tool.name;
    return names;
}

const AgentConfigSections = struct {
    host_instructions: []const u8 = "",
    initial_dynamic_tools: ?[]const agent_stream_provider.DynamicFunctionTool = null,
    skill_catalog: skill_invocation.Catalog = .{ .skills = &.{} },
    advertised_tool_names: []const []const u8 = &.{},
    advertised_functions: []const model_tool_schema.FunctionSchema = &.{},
    custom_tool_guidance: []const u8,
};

fn buildAgentConfig(
    state: *server.ServerState,
    session: *server.ActiveSessionState,
    sections: AgentConfigSections,
) agent_runtime.Config {
    return .{
        .system_prompt = state.cfg.prompt_policy.systemPromptFor(state.terminal_ui),
        .host_instructions = sections.host_instructions,
        .model_prompt_overlay = state.cfg.prompt_policy.modelPromptOverlay(session.model),
        .skill_catalog = sections.skill_catalog,
        .gateway_retry_count = state.cfg.gateway_retry_count,
        .gateway_chat_url = state.cfg.gateway_chat_url,
        .advertised_tool_names = sections.advertised_tool_names,
        .advertised_functions = sections.advertised_functions,
        .initial_dynamic_tools = sections.initial_dynamic_tools orelse state.host_tools.dynamic_tools,
        .provider_capabilities = state.cfg.provider_set.select(session.provider).capabilities,
        .custom_tool_guidance = sections.custom_tool_guidance,
        .agent_step_limit = session.agent_step_limit,
        .cancel_flag = &session.cancel_flag,
        .recovery_retry_budget_ms = state.cfg.recovery_retry_budget_ms,
        .workspace_root = state.workspace_root,
        .access_scope = state.workspace_access.scope(state.workspace_root),
        .enforce_response_language = !state.cfg.minimalKernel(),
        .context_limits = state.context_limits,
    };
}

test "libfx inline prompt source references survive capture without a filesystem" {
    const alloc = std.testing.allocator;
    var parsed = try parsePromptInput(alloc, "{\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:original\"}]}");
    defer parsed.deinit(alloc);
    try parsed.captureImagesInline(alloc);
    try std.testing.expectEqual(@as(usize, 1), parsed.images.len);
    try std.testing.expectEqualStrings("host:original", parsed.images[0].source_ref.?);
    try std.testing.expect(parsed.images[0].inline_data == null);
    try std.testing.expect(parsed.images[0].snapshot_path == null);
    try std.testing.expectEqualStrings("[Image #1]", parsed.text);

    try std.testing.expectError(error.InvalidPromptImage, parsePromptInput(alloc, "{\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"bad\\nref\"}]}"));
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInput(alloc, "{\"prompt\":[{\"type\":\"image\",\"mimeType\":\"text/plain\",\"sourceRef\":\"host:original\"}]}"));
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInput(alloc, "{\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:original\",\"data\":\"Zh==\"}]}"));

    var attachments = TestAttachmentStore{ .id = 3, .bytes = "unused" };
    var with_store = try parsePromptInputWithFirstImageId(alloc, "{\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:original\"}]}", 1, attachments.store());
    defer with_store.deinit(alloc);
    try with_store.captureImagesInline(alloc);
    try std.testing.expectEqualStrings("host:original", with_store.images[0].source_ref.?);
    try std.testing.expectEqual(@as(usize, 0), attachments.taken);
}

const PendingPromptImage = struct {
    id: usize,
    bytes: []u8,
    media_type: []u8,
    source_ref: ?[]u8 = null,
    /// The name the host stored the bytes under before it sent them.
    stored_name: ?session_codec.ImageName = null,

    fn deinit(self: *PendingPromptImage, alloc: Allocator) void {
        alloc.free(self.bytes);
        alloc.free(self.media_type);
        if (self.source_ref) |value| alloc.free(value);
        self.* = undefined;
    }
};

/// The latest time a host may give, in milliseconds since the epoch: the
/// largest integer a JavaScript number holds exactly.
const max_host_time_ms: i64 = (1 << 53) - 1;

const ParsedPromptInput = struct {
    text: []u8,
    continue_recovery: bool = false,
    /// A resume whose host stopped the turn itself, as a close or a deadline
    /// cut-off (`_meta.fx.hostStopped`).
    host_stopped: bool = false,
    /// A resume of a turn its host cancelled (`_meta.fx.cancelled`), such as
    /// a durable session whose stored cancel the engine never heard: it ends
    /// the turn as cancelled and sends nothing.
    resume_cancelled: bool = false,
    /// A resume whose host holds none of the turn's earlier output, such as
    /// an engine in a new process: the turn sends its saved reply again.
    fresh_output: bool = false,
    /// The follow-up this prompt runs, which its first progress places.
    input_id: ?[]u8 = null,
    /// The host's id for the turn this prompt starts.
    turn_id: ?[]u8 = null,
    /// Calls a resumed turn's crash left running that the host asked to run
    /// again instead of leaving them to the model.
    rerun_call_ids: [][]u8 = &.{},
    /// Whether the host already recorded the follow-up as accepted.
    input_accepted: bool = false,
    /// When a journaled turn stops, in milliseconds since the epoch: its
    /// first model request at or after it yields instead of going out.
    yield_at_ms: ?i64 = null,
    targets: []context_contract.ApplicableTarget = &.{},
    omissions: []context_contract.ContextOmissionInput = &.{},
    omission_summary: ?context_contract.ContextOmissionSummary = null,
    pending_images: []PendingPromptImage = &.{},
    images: []types.ImageAttachment = &.{},
    retain_image_snapshots: bool = false,

    fn captureImages(self: *ParsedPromptInput, alloc: Allocator, snapshot_dir: []const u8) !void {
        if (self.pending_images.len == 0) return;
        const images = try alloc.alloc(types.ImageAttachment, self.pending_images.len);
        var captured: usize = 0;
        errdefer {
            for (images[0..captured]) |attachment| {
                image_attachments.discardImageAttachment(alloc, attachment);
            }
            alloc.free(images);
        }
        for (self.pending_images, 0..) |pending, index| {
            images[index] = try image_attachments.captureInlineImageBytes(
                alloc,
                pending.id,
                pending.media_type,
                pending.bytes,
                snapshot_dir,
            );
            captured += 1;
            if (pending.source_ref) |value| images[index].source_ref = try alloc.dupe(u8, value);
        }
        self.images = images;
    }

    /// libfx kernel sessions have no filesystem snapshot backend on either
    /// host (native or wasm), so their prompt images keep validated bytes on
    /// the attachment itself and serialize through the kernel checkpoint.
    fn captureImagesInline(self: *ParsedPromptInput, alloc: Allocator) !void {
        if (self.pending_images.len == 0) return;
        const images = try alloc.alloc(types.ImageAttachment, self.pending_images.len);
        var captured: usize = 0;
        errdefer {
            for (images[0..captured]) |attachment| {
                types.freeImageAttachment(alloc, attachment);
            }
            alloc.free(images);
        }
        for (self.pending_images, 0..) |pending, index| {
            var attachment = if (pending.bytes.len == 0) ref: {
                if (pending.source_ref == null or !image_data.supportedMediaType(pending.media_type)) return error.InvalidPromptImage;
                const path = try alloc.print(image_attachments.inline_image_path_prefix ++ "{d}", .{pending.id});
                errdefer alloc.free(path);
                break :ref types.ImageAttachment{
                    .id = pending.id,
                    .path = path,
                    .media_type = try alloc.dupe(u8, pending.media_type),
                };
            } else try image_attachments.captureInlineImageBytesInMemory(
                alloc,
                pending.id,
                pending.media_type,
                pending.bytes,
            );
            errdefer types.freeImageAttachment(alloc, attachment);
            if (pending.source_ref) |value| attachment.source_ref = try alloc.dupe(u8, value);
            images[index] = attachment;
            captured += 1;
        }
        self.images = images;
    }

    /// Tells the session's store which captured images the host stored
    /// before it sent them, so its events name them. `captureImagesInline`
    /// keeps the order.
    fn noteStoredImages(self: *const ParsedPromptInput, sink: session_sink.SessionSink) Allocator.Error!void {
        std.debug.assert(self.images.len == self.pending_images.len);
        for (self.images, self.pending_images) |image, pending| {
            const name = pending.stored_name orelse continue;
            try sink.promptImageStored(image, name);
        }
    }

    fn retainImageSnapshots(self: *ParsedPromptInput) void {
        self.retain_image_snapshots = true;
    }

    fn deinit(self: *ParsedPromptInput, alloc: Allocator) void {
        alloc.free(self.text);
        if (self.input_id) |id| alloc.free(id);
        if (self.turn_id) |id| alloc.free(id);
        for (self.rerun_call_ids) |id| alloc.free(id);
        if (self.rerun_call_ids.len > 0) alloc.free(self.rerun_call_ids);
        for (self.targets) |target| alloc.free(@constCast(target.path));
        if (self.targets.len > 0) alloc.free(self.targets);
        for (self.omissions) |omission| alloc.free(@constCast(omission.source));
        if (self.omissions.len > 0) alloc.free(self.omissions);
        for (self.pending_images) |*pending| pending.deinit(alloc);
        if (self.pending_images.len > 0) alloc.free(self.pending_images);
        if (self.images.len > 0) {
            if (self.retain_image_snapshots) {
                types.freeImageAttachmentSlice(alloc, self.images);
            } else {
                image_attachments.discardImageAttachmentSlice(alloc, self.images);
            }
        }
        self.* = undefined;
    }
};

fn parsePromptInput(alloc: Allocator, params_json: []const u8) !ParsedPromptInput {
    return parsePromptInputWithFirstImageId(alloc, params_json, 1, null);
}

/// Decodes a standard ACP image block's canonical base64 `data`. Caller owns
/// the returned bytes.
fn decodePromptImageData(alloc: Allocator, data_value: std.json.Value) ![]u8 {
    if (data_value != .string) return error.InvalidPromptImage;
    const decoder = @import("../core/shared/base64_decode.zig").standard;
    const decoded_len = decoder.calcSizeForSlice(data_value.string) catch
        return error.InvalidPromptImage;
    if (decoded_len == 0) return error.InvalidPromptImage;
    if (decoded_len > image_attachments.max_image_bytes) {
        return error.ImageTooLarge;
    }
    if (std.base64.Base64Encoder.init(std.base64.standard_alphabet_chars, '=').calcSize(decoded_len) != data_value.string.len) {
        return error.InvalidPromptImage;
    }
    const decoded = try alloc.alloc(u8, decoded_len);
    errdefer alloc.free(decoded);
    // The standard decoder rejects non-zero padding bits, so canonical
    // validation needs no second encoded buffer.
    decoder.decode(decoded, data_value.string) catch
        return error.InvalidPromptImage;
    return decoded;
}

/// Takes the raw image bytes a libfx host attached beside the prompt frame.
/// Hosts without an attachment store cannot reference one. Caller owns the
/// returned bytes.
fn takePromptImageAttachment(
    alloc: Allocator,
    attachments: ?host_attachments.Store,
    value: std.json.Value,
) ![]u8 {
    const store = attachments orelse return error.UnsupportedPromptImage;
    const id = host_attachments.idFromJson(value) orelse return error.InvalidPromptImage;
    const bytes = store.take(alloc, id, image_attachments.max_image_bytes) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.AttachmentTooLarge => error.ImageTooLarge,
        error.AttachmentUnavailable => error.InvalidPromptImage,
    };
    if (bytes.len == 0) {
        alloc.free(bytes);
        return error.InvalidPromptImage;
    }
    return bytes;
}

/// At most this many calls of a resumed turn run again; a turn's response
/// makes no more calls than its batch limit.
const max_rerun_calls = 128;
const max_call_id_bytes = 256;

/// The call ids in `value`, a JSON array of strings, owned by the caller.
/// Anything else, and ids that are empty or too long, are left out.
fn ownedCallIds(alloc: Allocator, value: std.json.Value) Allocator.Error![][]u8 {
    if (value != .array) return &.{};
    var ids: std.ArrayList([]u8) = .empty;
    errdefer {
        for (ids.items) |id| alloc.free(id);
        ids.deinit(alloc);
    }
    for (value.array.items) |item| {
        if (ids.items.len == max_rerun_calls) break;
        if (item != .string or item.string.len == 0 or item.string.len > max_call_id_bytes) continue;
        try ids.append(alloc, try alloc.dupe(u8, item.string));
    }
    if (ids.items.len == 0) return &.{};
    return ids.toOwnedSlice(alloc);
}

fn parsePromptInputWithFirstImageId(
    alloc: Allocator,
    params_json: []const u8,
    first_image_id: usize,
    attachments: ?host_attachments.Store,
) !ParsedPromptInput {
    if (first_image_id == 0) return error.InvalidImageId;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, params_json, .{}) catch
        return .{ .text = try alloc.dupe(u8, "") };
    defer parsed.deinit();

    if (parsed.value != .object) return .{ .text = try alloc.dupe(u8, "") };

    const continue_recovery = acp_types.fxMetaBool(parsed.value.object, "continueRecovery") orelse false;
    const host_stopped = acp_types.fxMetaBool(parsed.value.object, "hostStopped") orelse false;
    const resume_cancelled = continue_recovery and (acp_types.fxMetaBool(parsed.value.object, "cancelled") orelse false);
    const fresh_output = acp_types.fxMetaBool(parsed.value.object, "freshOutput") orelse false;
    const input_id: ?[]const u8 = if (acp_types.fxMetaField(parsed.value.object, "inputId")) |value|
        if (value == .string and libfx_steering.validInputId(value.string)) value.string else null
    else
        null;
    const input_accepted = acp_types.fxMetaBool(parsed.value.object, "inputAccepted") orelse false;
    const turn_id: ?[]const u8 = if (acp_types.fxMetaField(parsed.value.object, "turnId")) |value|
        if (value == .string and libfx_steering.validInputId(value.string)) value.string else null
    else
        null;
    const rerun_value = acp_types.fxMetaField(parsed.value.object, "rerun");
    // A JavaScript host gives a time it can hold as a number.
    const yield_at_ms: ?i64 = if (acp_types.fxMetaInteger(parsed.value.object, "yieldAt")) |ms|
        if (ms > 0 and ms <= max_host_time_ms) ms else null
    else
        null;

    const prompt_arr = parsed.value.object.get("prompt") orelse
        return .{ .text = try alloc.dupe(u8, ""), .continue_recovery = continue_recovery, .host_stopped = host_stopped, .resume_cancelled = resume_cancelled, .fresh_output = fresh_output };
    if (prompt_arr != .array) return .{ .text = try alloc.dupe(u8, ""), .continue_recovery = continue_recovery, .host_stopped = host_stopped, .resume_cancelled = resume_cancelled, .fresh_output = fresh_output };

    var text_buf: std.ArrayList(u8) = .empty;
    defer text_buf.deinit(alloc);
    var targets: std.ArrayList(context_contract.ApplicableTarget) = .empty;
    defer {
        for (targets.items) |target| alloc.free(@constCast(target.path));
        targets.deinit(alloc);
    }
    var omissions: std.ArrayList(context_contract.ContextOmissionInput) = .empty;
    var pending_images: std.ArrayList(PendingPromptImage) = .empty;
    defer {
        for (pending_images.items) |*pending| pending.deinit(alloc);
        pending_images.deinit(alloc);
    }
    var omission_summary: context_contract.ContextOmissionSummaryBuilder = .{};
    defer {
        for (omissions.items) |omission| alloc.free(@constCast(omission.source));
        omissions.deinit(alloc);
    }

    for (prompt_arr.array.items) |block| {
        if (block != .object) continue;
        const block_type = block.object.get("type") orelse continue;
        if (block_type != .string) continue;

        if (std.mem.eql(u8, block_type.string, "text")) {
            if (block.object.get("text")) |text_val| {
                if (text_val == .string) {
                    if (text_buf.items.len > 0) try text_buf.append(alloc, '\n');
                    try text_buf.appendSlice(alloc, text_val.string);
                }
            }
        } else if (std.mem.eql(u8, block_type.string, "image")) {
            const media_type_value = block.object.get("mimeType") orelse return error.InvalidPromptImage;
            if (media_type_value != .string or media_type_value.string.len == 0) {
                return error.InvalidPromptImage;
            }
            const source_ref_value: ?[]const u8 = if (block.object.get("sourceRef")) |value| ref: {
                if (value != .string or !image_data.validSourceRef(value.string)) return error.InvalidPromptImage;
                break :ref value.string;
            } else null;
            const decoded = if (acp_types.fxMetaField(block.object, "attachment")) |attachment| bytes: {
                if (block.object.get("data") != null) return error.InvalidPromptImage;
                break :bytes try takePromptImageAttachment(alloc, attachments, attachment);
            } else if (block.object.get("data")) |data_value|
                try decodePromptImageData(alloc, data_value)
            else bytes: {
                if (source_ref_value == null or !image_data.supportedMediaType(media_type_value.string)) return error.InvalidPromptImage;
                break :bytes try alloc.alloc(u8, 0);
            };
            errdefer alloc.free(decoded);
            // A host with an image store names the bytes it stored first.
            const stored_name: ?session_codec.ImageName = if (acp_types.fxMetaField(block.object, "stored")) |value| name: {
                if (value != .string or decoded.len == 0) return error.InvalidPromptImage;
                break :name session_codec.imageName(value.string) orelse return error.InvalidPromptImage;
            } else null;

            const image_id = std.math.add(usize, first_image_id, pending_images.items.len) catch
                return error.ImageIdOverflow;
            if (text_buf.items.len > 0) try text_buf.append(alloc, '\n');
            var placeholder: std.Io.Writer.Allocating = .init(alloc);
            defer placeholder.deinit();
            try image_attachments.writeImagePlaceholder(&placeholder.writer, image_id);
            try text_buf.appendSlice(alloc, placeholder.writer.buffered());

            const media_type = try alloc.dupe(u8, media_type_value.string);
            errdefer alloc.free(media_type);
            const source_ref = if (source_ref_value) |value| try alloc.dupe(u8, value) else null;
            errdefer if (source_ref) |value| alloc.free(value);
            try pending_images.append(alloc, .{
                .id = image_id,
                .bytes = decoded,
                .media_type = media_type,
                .source_ref = source_ref,
                .stored_name = stored_name,
            });
        } else if (std.mem.eql(u8, block_type.string, "resource")) {
            if (block.object.get("resource")) |resource| {
                if (resource == .object) {
                    const uri = if (resource.object.get("uri")) |uri_value|
                        if (uri_value == .string) uri_value.string else ""
                    else
                        "";
                    if (uri.len > 0) {
                        if (try localFileTargetPath(alloc, uri)) |path| {
                            errdefer alloc.free(path);
                            try targets.append(alloc, .{ .path = path, .kind = .file });
                        } else {
                            var duplicate = false;
                            for (omissions.items) |omission| {
                                if (omission.reason == .unsafe_target and std.mem.eql(u8, omission.source, uri)) {
                                    duplicate = true;
                                    break;
                                }
                            }
                            if (!duplicate) {
                                if (omissions.items.len < context_contract.Limits.project_omission_records) {
                                    const source = try alloc.dupe(u8, uri);
                                    errdefer alloc.free(source);
                                    try omissions.append(alloc, .{
                                        .source = source,
                                        .reason = .unsafe_target,
                                    });
                                } else {
                                    omission_summary.add(uri, .unsafe_target);
                                }
                            }
                        }
                    }
                    if (resource.object.get("text")) |text_val| {
                        if (text_val == .string) {
                            if (text_buf.items.len > 0) try text_buf.append(alloc, '\n');
                            if (uri.len > 0) {
                                try text_buf.appendSlice(alloc, "File: ");
                                try text_buf.appendSlice(alloc, uri);
                                try text_buf.append(alloc, '\n');
                            }
                            try text_buf.appendSlice(alloc, text_val.string);
                        }
                    }
                }
            }
        }
    }

    var result = ParsedPromptInput{
        .text = try alloc.dupe(u8, text_buf.items),
        .continue_recovery = continue_recovery,
        .host_stopped = host_stopped,
        .resume_cancelled = resume_cancelled,
        .fresh_output = fresh_output,
        .input_accepted = input_accepted,
        .yield_at_ms = yield_at_ms,
    };
    errdefer result.deinit(alloc);
    if (input_id) |id| result.input_id = try alloc.dupe(u8, id);
    if (turn_id) |id| result.turn_id = try alloc.dupe(u8, id);
    if (rerun_value) |value| result.rerun_call_ids = try ownedCallIds(alloc, value);
    result.targets = try targets.toOwnedSlice(alloc);
    result.omissions = try omissions.toOwnedSlice(alloc);
    result.pending_images = try pending_images.toOwnedSlice(alloc);
    result.omission_summary = omission_summary.finish();
    return result;
}

fn localFileTargetPath(alloc: Allocator, uri_text: []const u8) Allocator.Error!?[]u8 {
    const uri = std.Uri.parse(uri_text) catch return null;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "file") or
        uri.user != null or
        uri.password != null or
        uri.host != null or
        uri.port != null or
        uri.query != null or
        uri.fragment != null)
    {
        return null;
    }

    const encoded_path = switch (uri.path) {
        .raw, .percent_encoded => |path| path,
    };
    const decoded_storage = try alloc.dupe(u8, encoded_path);
    defer alloc.free(decoded_storage);

    var read_index: usize = 0;
    var write_index: usize = 0;
    while (read_index < decoded_storage.len) {
        const byte = if (decoded_storage[read_index] == '%') blk: {
            if (decoded_storage.len - read_index < 3) return null;
            const value = std.fmt.parseInt(
                u8,
                decoded_storage[read_index + 1 .. read_index + 3],
                16,
            ) catch return null;
            read_index += 3;
            break :blk value;
        } else blk: {
            const value = decoded_storage[read_index];
            read_index += 1;
            break :blk value;
        };
        if (byte == 0) return null;
        decoded_storage[write_index] = byte;
        write_index += 1;
    }
    const decoded_path = decoded_storage[0..write_index];
    if (!std.Io.Dir.path.isAbsolute(decoded_path)) return null;

    var components = std.mem.splitScalar(u8, decoded_path, '/');
    while (components.next()) |component| {
        if (std.mem.eql(u8, component, "..")) return null;
    }

    return io_mod.realpathAlloc(alloc, decoded_path) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// The session's cache warmer, when the profile keeps it on. Unit tests
/// share the real provider bundles and never ping, and a libfx host owns
/// its sessions' lifetimes, so its kernel sends no requests of its own.
fn acpCacheWarmer(state: *server.ServerState, session: *server.ActiveSessionState) ?*@import("../core/agent/runtime/cache_warmer.zig").Warmer {
    if (comptime @import("builtin").is_test or host_target.is_wasm) return null;
    if (state.cfg.minimalKernel() or !state.cache_warming) return null;
    return session.session_rt.cacheWarmer();
}

fn agentRuntimeDeps(ctx: *AcpContext) agent_runtime.AgentRuntimeDeps {
    const session = if (ctx.state.active_session) |*active| active else unreachable;
    session.capture_home = if (!ctx.state.workspace_capture)
        null
    else if (server.sessionsStore(ctx.state)) |store|
        store.home
    else
        null;
    var deps: agent_runtime.AgentRuntimeDeps = .{
        .ctx = @ptrCast(ctx),
        .observer = ctx.observer,
        .agent_stream_provider = server.streamProviderFor(ctx.state, ctx.state.active_session.?.provider),
        .report_usage = reportUsage,
        .flush_assistant_stream_per_content_chunk = host_target.is_wasm,
        .render_assistant_text = false,
        .tool_registry = ctx.toolRegistry(),
        .context_registry = ctx.state.cfg.context_registry,
        .context_enabled = ctx.state.context_enabled,
        .finalize_turn = finalizeTurn,
        .take_steering_boundary = takeSteeringBoundary,
        // The web core's host keeps its steering queue, so the core asks it
        // while a reply streams whether a steer should cut it short.
        .cooperative_transport_pulse = if (comptime host_target.is_wasm) .{ .ctx = @ptrCast(ctx), .run = pulseHostSteering } else null,
        .append_runtime_context = appendRuntimeContext,
        .append_static_context = appendStaticContext,
        .validate_tool_call_texts = validateToolCallTexts,
        .check_tool_availability = checkToolAvailability,
        .request_tool_permission = requestToolPermissionOutcomeWithRequest,
        .instruction_read_allowed = if (ctx.state.cfg.allowsNativeTools()) instructionReadAllowed else null,
        .request_prepared_file_mutation_permission = requestPreparedFileMutationPermissionOutcomeForRuntime,
        .resolve_tool_action_display_target = if (ctx.state.cfg.allowsNativeTools()) resolveToolActionDisplayTarget else null,
        .describe_tool_action = describeToolAction,
        .describe_tool_action_completed = describeToolActionCompleted,
        .describe_tool_action_denied = describeToolActionDenied,
        .permission_target_for_call = permissionTargetForCall,
        .execute_tool_call = executeToolCall,
        .publish_committed_file_handoff = publishCommittedFileHandoff,
        .publish_deferred_tool_completion = publishDeferredToolCompletion,
        .propagate_history_turn = propagateHistoryTurn,
        .append_turn_piece = if (session.sink.keeps(.turn_pieces)) SessionCallbacks.turnProgress else null,
        // ACP leaves a refused or failed turn out of the history, and the host
        // that holds the turn ends it: a libfx journal in `endJournalTurn`, and
        // native `fx acp`'s v2 log in `dropRefusedV2Turn` and `dropFailedV2Turn`
        // (`tests/tla/acp/AcpStopReasons.tla` dropped_failure).
        .session_log_turns = false,
        .record_usage = if (session.sink.keeps(.usage)) SessionCallbacks.replyUsage else null,
        .cache_warmer = acpCacheWarmer(ctx.state, session),
        .save_prompt_images = if (session.sink.keeps(.prompt_images)) SessionCallbacks.promptImages else null,
        .start_workspace_capture = if (comptime !turn_capture.supported) null else if (session.sink.keeps(.workspace_captures) and session.capture_home != null) startWorkspaceCapture else null,
        .reach_workspace = if (comptime !turn_capture.supported) null else if (session.sink.keeps(.workspace_captures) and session.capture_home != null) reachWorkspace else null,
        .commit_context_compaction = .{ .commit = commitContextCompaction },
        .cancel_intent = &session.cancel_intent,
        .recovery_checkpoint = if (session.sink.keeps(.checkpoints))
            .{
                .set = SessionCallbacks.requestCheckpoint,
                .clear = SessionCallbacks.checkpointCleared,
            }
        else
            null,
        .propagate_grant = retainAcpGrant,
        .push_event = pushEvent,
        .push_text = pushText,
        .push_reasoning_delta = pushReasoningDelta,
        .push_route_recovery_status = pushRouteRecoveryStatus,
        .save_route_recovery_status = SessionCallbacks.routeRecoveryStatus,
        .save_recovery_record = if (session.sink.keeps(.request_records)) SessionCallbacks.requestRecord else null,
        .push_tool_lifecycle = pushToolLifecycle,
        .push_diff_block = pushDiffBlock,
        .push_system_notice = pushSystemNotice,
        .push_turn_failure_notice = pushTurnFailureNotice,
        .push_context_notice = pushContextNotice,
        // The same path: once per session, as a notice where the client shows them.
        .push_session_notice = pushSessionNotice,
        .push_command_output_complete = pushCommandOutputComplete,
        .push_http_error = pushHttpError,
        .refresh_gateway_credential = refreshGatewayCredential,
        .available_model_capabilities = availableModelCapabilities,
        .resolve_model_capabilities = resolveModelCapabilities,
        .model_catalog_failure = modelCatalogFailure,
        .format_tool_execution_error = formatToolExecutionError,
        .record_tool_call_rejected = recordToolCallRejected,
        .record_tool_call_failed = recordToolCallFailed,
    };
    if (ctx.state.cfg.allowsNativeTools()) deps.release_agent_terminal_lease = releaseAgentTerminalLease;
    return deps;
}

/// Drains steering at a turn boundary. ACP clients steer by sending
/// `session/prompt` with `_meta.fx.steer` during a turn; each delivered message
/// is replayed as a user message where it joined the turn. A cancelled ACP
/// turn stops instead of continuing with queued steering, and the steering
/// prompt responses report what was dropped. A libfx turn continues past a
/// cancel only when a steer interrupted its reply; after a user cancel it
/// takes nothing, and its end hands back what was still queued.
fn takeSteeringBoundary(
    raw_ctx: *anyopaque,
    arena: Allocator,
    _: u64,
    kind: worker_runtime.SteeringBoundaryKind,
) !worker_runtime.SteeringBoundaryResult {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const close_if_empty = kind == .finalizing;
    if (comptime host_target.is_wasm) {
        server.noteSteeringBoundary(ctx.state);
        // The host closes its steering when the user cancels the turn, which
        // wins over a steer's interrupt. A handoff ends the turn here.
        const host_steering = js_host_steering.state();
        if (host_steering == .open and host_steering.open.handoff) {
            // As on native: a handoff's interrupt is spent and the turn ends.
            server.noteHostSteeringHandoff(ctx.state);
            if (kind != .cancelled) return .handoff;
            _ = server.takeSteeringInterrupt(ctx.state);
            return .interrupt;
        }
        // The host closed its steering for a user cancel, which the turn
        // learns here or at a pulse: the cancel's journal mark goes before
        // the turn's end, as the native reader writes it.
        if (kind == .cancelled and host_steering == .closed and !ctx.closed_host_steering) {
            if (ctx.state.active_session) |*session| server.markCancelling(session);
        }
        const steered = kind == .cancelled and host_steering != .closed and
            server.takeSteeringInterrupt(ctx.state) != null;
        const taken = try js_host_steering.takeAll(arena);
        if (taken.len > 0) {
            // As on native, an interrupt this boundary beat is spent here.
            if (kind != .cancelled) server.releaseSteeringInterrupt(ctx.state);
            try acceptHostSteering(ctx, taken);
            const messages = try arena.alloc(worker_runtime.SteeringMessage, taken.len);
            for (taken, messages) |entry, *message| {
                message.* = .{ .text = entry.text };
                try publishSteeringReplay(ctx, entry.text, null, entry.id);
            }
            return .{ .continue_turn = messages };
        }
        if (steered) return .{ .continue_turn = &.{} };
        if (close_if_empty) {
            ctx.closed_host_steering = true;
            js_host_steering.close();
        }
        return if (kind == .cancelled) .interrupt else .none;
    }
    const kernel = ctx.state.cfg.minimalKernel();
    if (kind == .cancelled and !kernel) return .interrupt;
    if (kind == .cancelled) {
        // A user cancel ends the turn, and so does a handoff's interrupt.
        const interrupt = server.takeSteeringInterrupt(ctx.state) orelse return .interrupt;
        if (interrupt == .handoff) return .interrupt;
    } else if (kernel and server.steeringHandoffPending(ctx.state)) {
        // A steer that cannot join the turn runs next: the turn ends here, and
        // its end hands back the steering it did not take.
        return .handoff;
    }
    // ACP keeps accepting steering until the turn has fully returned: a
    // pending subagent can continue a turn past its final boundary, and a
    // steering prompt that arrives after input closes joins the worker from
    // the connection reader, which must never wait on work that needs it.
    // fork(byok): the final boundary that finds nothing queued closes
    // `fx/turn/steer`, whose answer is already sent, so none is lost.
    const drained = try server.takeSteering(ctx.state, arena, close_if_empty and kernel, close_if_empty);
    // A steer's interrupt continues the turn even when the steer was
    // withdrawn meanwhile: the cut-off request goes out again.
    if (drained.texts.len == 0) return if (kind == .cancelled) .{ .continue_turn = &.{} } else .none;
    try noteJournalPlacement(ctx, drained.input_ids);
    // A steer's interrupt that a later boundary beat is spent with its steer.
    if (kernel and kind != .cancelled) server.releaseSteeringInterrupt(ctx.state);
    // Steering shows where it joined the turn, a libfx steer by its input id.
    for (drained.texts, drained.request_ids, 0..) |text, request_id, index| {
        const input_id: ?[]const u8 = if (index < drained.input_ids.len) drained.input_ids[index] else null;
        try publishSteeringReplay(ctx, text, request_id, input_id);
    }
    // An ACP client's steering is the user's own.
    const messages = try arena.alloc(worker_runtime.SteeringMessage, drained.texts.len);
    for (drained.texts, messages, 0..) |text, *message, index| {
        const v2_input_id: ?u64 = if (index < drained.v2_input_ids.len) drained.v2_input_ids[index] else null;
        message.* = .{ .text = text, .input_id = v2_input_id };
    }
    return .{ .continue_turn = messages };
}

/// The host closes steering when the user cancels the turn, and the
/// `session/cancel` it also sends waits on stdin until the prompt returns.
/// Between sends nothing else carries the cancel, so a retry wait would sit
/// it out. A host that never opened steering never closes it this way.
fn cancelOnHostSteeringClosed(ctx: *AcpContext) void {
    if (!ctx.saw_host_steering_open or ctx.closed_host_steering) return;
    const session = if (ctx.state.active_session) |*active| active else return;
    // The cancel's journal mark goes first, so the turn's end comes after it,
    // as the native reader writes it (`server.markCancelling`).
    server.markCancelling(session);
    session.turn_cancel.store(true, .seq_cst);
    if (session.cancel_flag.swap(true, .seq_cst)) return;
    debug_trace.eventf("interrupt", "cancel_requested", .{}, "source=host_steering_closed", .{});
}

/// The web core's cooperative pulse while a model reply streams: steering its
/// host holds interrupts the reply under the same rule as the native kernel's.
fn pulseHostSteering(raw_ctx: *anyopaque) anyerror!void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    switch (js_host_steering.state()) {
        .closed => cancelOnHostSteeringClosed(ctx),
        .open => |open| {
            ctx.saw_host_steering_open = true;
            if (open.handoff) {
                server.noteHostSteeringHandoff(ctx.state);
            } else if (server.claimHostSteeringInterrupt(ctx.state, open.queued)) {
                debug_trace.logf("acp", "host steering interrupts the streaming reply queued={d}", .{open.queued});
            }
        },
    }
}

/// The next progress of a session whose store keeps where inputs go places
/// the inputs a boundary took.
fn noteJournalPlacement(ctx: *AcpContext, input_ids: []const ?[]u8) !void {
    const session = if (ctx.state.active_session) |*value| value else return;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    if (!session.sink.keeps(.input_placement)) return;
    for (input_ids) |maybe_id| {
        const id = maybe_id orelse continue;
        try session.sink.inputsPlaced(&.{id});
    }
}

/// The web core takes steering from the host at a boundary, so a session
/// whose store keeps where inputs go records each input as accepted when it
/// arrives, and the next progress places it in the same barrier.
fn acceptHostSteering(ctx: *AcpContext, taken: []const js_host_steering.Taken) !void {
    const session = if (ctx.state.active_session) |*value| value else return;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    if (!session.sink.keeps(.input_placement)) return;
    for (taken) |entry| {
        const id = entry.id orelse continue;
        _ = try session.sink.inputAccepted(entry.text, id, .steer);
        try session.sink.inputsPlaced(&.{id});
    }
}

fn publishSteeringReplay(ctx: *AcpContext, text: []const u8, request_id: ?jsonrpc.RequestId, input_id: ?[]const u8) !void {
    var message_id_storage: acp_types.MessageIdBuffer = undefined;
    const message_id = acp_types.generateMessageId(&message_id_storage);
    var update: std.Io.Writer.Allocating = .init(ctx.alloc);
    defer update.deinit();
    try update.writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(ctx.session_id, &update.writer);
    try update.writer.writeAll(",\"update\":");
    try acp_types.writeSteeringUserMessageChunk(&update.writer, message_id, text, request_id, input_id);
    try update.writer.writeByte('}');
    try ctx.state.writer.writeNotification(ctx.alloc, "session/update", update.written());
}

fn releaseAgentTerminalLease(raw_ctx: *anyopaque, session_id: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    var sign_in = std.heap.ArenaAllocator.init(ctx.alloc);
    defer sign_in.deinit();
    return tool_runtime.release_agent_terminal_lease(try ctx.toolContext(sign_in.allocator()), session_id);
}

fn refreshGatewayCredential(
    raw: *anyopaque,
    alloc: Allocator,
    source: types.CredentialSource,
    mode: auth_runtime.CredentialRefreshMode,
    expected_account_id: ?[]const u8,
    rejected_token: ?[]const u8,
) !?agent_runtime.RefreshedGatewayCredential {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw));
    // The server refuses a team change during a request, so the request
    // keeps its team.
    const token = (try server.refreshModelCredential(
        @ptrCast(ctx.state),
        alloc,
        source,
        mode,
        expected_account_id,
        rejected_token,
    )) orelse return null;
    return .{ .token = token };
}

/// The prompt's session while it is still the active one.
fn promptSession(ctx: *AcpContext) ?*server.ActiveSessionState {
    const active = if (ctx.state.active_session) |*session| session else return null;
    return if (std.mem.eql(u8, active.session_id, ctx.session_id)) active else null;
}

fn reportUsage(raw_ctx: *anyopaque, usage: types.Usage) void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const active = promptSession(ctx) orelse return;
    const input = usage.input_tokens orelse return;
    const output = usage.output_tokens orelse return;
    const used = std.math.add(u64, input, output) catch return;
    active.context_used.store(std.math.cast(usize, used) orelse std.math.maxInt(usize), .release);
}

fn modelCatalogFailure(raw_ctx: *anyopaque) ?gateway_model_catalog.FailureCategory {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    return ctx.capabilityResolver().downFailure();
}

/// fork(byok): the capabilities a session's model has now: the loaded
/// catalog's answer, else the provider's fallback.
fn sessionModelCapabilities(
    state: *server.ServerState,
    provider: model_provider.ProviderId,
    model: []const u8,
) model_capabilities.Capabilities {
    const bundle = state.cfg.provider_set.select(provider);
    return state.capability_resolver.available(model, bundle.fallbackModelCapabilities(model));
}

/// fork(byok): the `web_search` options of a projection for this route.
fn webSearchProjectionOptions(
    state: *server.ServerState,
    provider: model_provider.ProviderId,
    model: []const u8,
) struct { available: bool, function: bool } {
    const route = state.cfg.provider_set.select(provider).web_search;
    return .{
        .available = route.available(sessionModelCapabilities(state, provider, model)),
        .function = route.sendsFunction(),
    };
}

fn resolveModelCapabilities(
    raw_ctx: *anyopaque,
    _: Allocator,
    model: []const u8,
) model_capabilities.ResolveError!model_capabilities.Capabilities {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*active| active else return .{};
    const route = ctx.routeView(session);
    const bundle = ctx.state.cfg.provider_set.select(route.provider);
    var sign_in_arena = std.heap.ArenaAllocator.init(ctx.state.alloc);
    defer sign_in_arena.deinit();
    const sign_in = ctx.toolSignIn(sign_in_arena.allocator()) catch |err| {
        debug_trace.logf("acp", "event=model_capabilities_fallback reason=sign_in_copy_failed err={s}", .{@errorName(err)});
        return bundle.fallbackModelCapabilities(model);
    };
    return ctx.capabilityResolver().resolveWithin(
        ctx.state.alloc,
        bundle.model_catalog orelse return bundle.fallbackModelCapabilities(model),
        .{
            .access = credentials.catalogAccessForCredentialAndAccount(
                sign_in.credential_source,
                sign_in.api_key,
                sign_in.gateway_team,
                sign_in.account_id,
            ),
            .endpoint = ctx.state.cfg.gateway_models_path,
            .cancel_flag = &session.cancel_flag,
        },
        model,
        bundle.fallbackModelCapabilities(model),
        gateway_provider.catalog_connect_wait_ms,
    );
}

/// Subagent model overrides resolve against the same catalog the capability
/// path uses. The resolve loads the catalog on first use; only cancellation
/// or an unavailable catalog falls back to raw passthrough.
fn resolveModelOverride(
    raw_ctx: ?*anyopaque,
    alloc: Allocator,
    raw_model: []const u8,
) Allocator.Error!subagent_model_contract.ModelCatalogMatch {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx.?));
    const session = if (ctx.state.active_session) |*active| active else return .no_catalog;
    const route = ctx.routeView(session);
    const bundle = ctx.state.cfg.provider_set.select(route.provider);
    if (!bundle.capabilities.authoritative_model_catalog) return .no_catalog;
    var sign_in_arena = std.heap.ArenaAllocator.init(ctx.state.alloc);
    defer sign_in_arena.deinit();
    const sign_in = try ctx.toolSignIn(sign_in_arena.allocator());
    const catalog_provider = bundle.model_catalog orelse return .no_catalog;
    _ = ctx.capabilityResolver().resolveWithin(
        ctx.state.alloc,
        catalog_provider,
        .{
            .access = credentials.catalogAccessForCredentialAndAccount(
                sign_in.credential_source,
                sign_in.api_key,
                sign_in.gateway_team,
                sign_in.account_id,
            ),
            .endpoint = ctx.state.cfg.gateway_models_path,
            .cancel_flag = &session.cancel_flag,
        },
        raw_model,
        bundle.fallbackModelCapabilities(raw_model),
        gateway_provider.catalog_connect_wait_ms,
    ) catch return .no_catalog;
    const entries = ctx.capabilityResolver().catalogEntries() orelse return .no_catalog;
    var ids = try gateway_model_catalog.projectModelIds(alloc, entries);
    defer {
        for (ids.items) |id| alloc.free(id);
        ids.deinit(alloc);
    }
    return subagent_model_contract.matchCatalogModel(alloc, ids.items, raw_model);
}

fn availableModelCapabilities(
    raw_ctx: *anyopaque,
    model: []const u8,
) model_capabilities.Capabilities {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*active| active else return .{};
    return ctx.capabilityResolver().available(
        model,
        ctx.state.cfg.provider_set.select(ctx.routeView(session).provider).fallbackModelCapabilities(model),
    );
}

fn finalizeTurn(raw_ctx: *anyopaque, turn_id: u64, outcome: types.TurnPresentationOutcome, disposition: ?types.ProviderCompletionDisposition) !void {
    std.debug.assert(turn_id != 0);
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    // Set from each turn's own ending, so a later turn in the same prompt
    // never keeps an earlier one's value.
    ctx.turn_kept = disposition == .kept_failure;
    if (disposition == .length_limited) {
        ctx.stop_reason = .max_output_tokens;
    } else if (disposition == .step_limited) {
        // The turn keeps its prompt and tool calls for a follow-up, so it is
        // not a refusal, which ACP drops from the next prompt
        // (`tests/tla/acp/AcpStopReasons.tla` RefusalLeavesTurnOut).
        ctx.stop_reason = .max_model_turns;
    } else if (disposition == .kept_failure) {
        // fx saved this failed turn, so the next prompt holds it. ACP drops a
        // refused turn from the next prompt, so the turn ends with end_turn
        // (`tests/tla/acp/AcpStopReasons.tla` RefusalLeavesTurnOut).
        ctx.stop_reason = .end_turn;
    } else if (outcome == .failed or outcome == .paused) {
        ctx.stop_reason = .refused;
    } else if (outcome == .completed) {
        // A refused turn earlier in the same prompt must not carry over: the
        // answer is the last turn's (`tests/tla/acp/AcpStopReasons.tla`).
        ctx.stop_reason = .end_turn;
    }
    // The core reports no more tool events once a turn finishes, so close
    // what it left open, as the terminal transcript does at the same point.
    const cancel_requested = if (ctx.state.active_session) |*session| session.cancel_flag.load(.seq_cst) else false;
    ctx.finishOpenToolCalls(unfinishedToolCallText(outcome, cancel_requested));
}

/// The text of the final update for a tool call a finished turn left open.
/// It matches the terminal transcript's wording for the same outcome. A
/// requested cancel reads as one even when the turn ends as failed.
fn unfinishedToolCallText(outcome: types.TurnPresentationOutcome, cancel_requested: bool) []const u8 {
    if (cancel_requested) return "Cancelled";
    return switch (outcome) {
        .completed => "Tool completion was not reported",
        .interrupted => "Cancelled",
        .failed => "Tool failed",
        .paused => "Tool state preserved for recovery",
    };
}

test "a tool call a finished turn left open reads as the turn's outcome" {
    try std.testing.expectEqualStrings("Tool completion was not reported", unfinishedToolCallText(.completed, false));
    try std.testing.expectEqualStrings("Cancelled", unfinishedToolCallText(.interrupted, false));
    try std.testing.expectEqualStrings("Tool failed", unfinishedToolCallText(.failed, false));
    try std.testing.expectEqualStrings("Tool state preserved for recovery", unfinishedToolCallText(.paused, false));
    try std.testing.expectEqualStrings("Cancelled", unfinishedToolCallText(.failed, true));
}

fn appendRuntimeContext(raw_ctx: *anyopaque, arena: Allocator, model: []const u8, messages: *std.ArrayList(ChatMessage)) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*active| active else unreachable;
    try ctx.state.cfg.context_registry.appendDefaultTransient(.{
        .workspace_root = ctx.state.workspace_root,
        .access_scope = ctx.state.workspace_access.scope(ctx.state.workspace_root),
        .interactive = false,
        .permission_mode = ctx.captured_permission_mode orelse session.permission_mode,
        .model = model,
        // ACP's turns have no id here, so its list is read afresh at each
        // step; its reports never join a turn, so a change shows at once.
        .subagents = if (ctx.state.cfg.allowsNativeTools())
            if (ctx.state.subagent_host) |team_host| try team_host.teamNote(arena, 0) else null
        else
            null,
    }, arena, messages);
}

fn appendStaticContext(raw_ctx: *anyopaque, arena: Allocator, messages: *std.ArrayList(ChatMessage)) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    try ctx.state.cfg.context_registry.appendDefaultStatic(.{
        .project_context = ctx.modelVisibleProjectContext(),
    }, arena, messages);
}

fn validateToolCallTexts(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall) !agent_runtime.ToolCallValidationTexts {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    if (ctx.state.active_session) |session| {
        const mode = ctx.captured_mode orelse session.mode;
        if (try ctx.state.cfg.mode_registry.toolPolicyDeniedJson(arena, activeToolSet(ctx.state), mode, call.name)) |reason| {
            return .{ .result = .{ .failure = reason } };
        }
    }
    return tool_runtime.validateToolCallTexts(try ctx.toolContext(arena), arena, call);
}

fn checkToolAvailability(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall) !?[]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    return tool_runtime.checkToolAvailability(try ctx.toolContext(arena), arena, call);
}

fn grantsForAdmission(
    arena: Allocator,
    local_grants: []const PermissionGrant,
    session_grants: []const PermissionGrant,
    live_authority: ?agent_runtime.LiveToolAuthority,
) ![]const PermissionGrant {
    return if (live_authority == null)
        try tool_admission.appendGrants(arena, local_grants, session_grants)
    else
        local_grants;
}

fn requestPreparedFileMutationPermissionOutcomeForRuntime(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, prepared: *tool_admission.PreparedFileMutationCall, review_turn: permission_auto_classifier.ReviewTurnContext, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority, advertised_dynamic_tool_names: []const []const u8) !command_admission.PermissionOutcome {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    var tool_ctx = tool_runtime.withAdvertisedDynamicToolNames(try ctx.toolContext(arena), advertised_dynamic_tool_names);
    tool_ctx.permission_review_turn = review_turn;
    const merged_grants = try grantsForAdmission(arena, local_grants, tool_ctx.permission_grants, live_authority);
    const admission = tool_ctx.admissionInputWithLiveAuthority(live_authority);
    return tool_admission.requestPreparedFileMutationPermissionOutcome(
        admission,
        arena,
        call,
        prepared,
        permission_mode,
        merged_grants,
    );
}

fn requestToolPermissionOutcome(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, permission_mode: PermissionMode, local_grants: []const PermissionGrant, advertised_dynamic_tool_names: []const []const u8) !command_admission.PermissionOutcome {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const tool_ctx = tool_runtime.withAdvertisedDynamicToolNames(try ctx.toolContext(arena), advertised_dynamic_tool_names);
    const merged_grants = try tool_admission.appendGrants(arena, local_grants, tool_ctx.permission_grants);
    return tool_admission.requestPermissionOutcome(
        tool_ctx.admissionInput(),
        arena,
        call,
        permission_mode,
        merged_grants,
    );
}

fn requestToolPermissionOutcomeWithRequest(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, review_turn: permission_auto_classifier.ReviewTurnContext, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority, revalidation: ?agent_runtime.LivePermissionRevalidation, advertised_dynamic_tool_names: []const []const u8) !command_admission.PermissionOutcome {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    var tool_ctx = tool_runtime.withAdvertisedDynamicToolNames(try ctx.toolContext(arena), advertised_dynamic_tool_names);
    tool_ctx.permission_review_turn = review_turn;
    const merged_grants = try grantsForAdmission(arena, local_grants, tool_ctx.permission_grants, live_authority);
    const admission = tool_ctx.admissionInputWithLiveAuthority(live_authority);
    return if (revalidation) |request| switch (request) {
        .action => |action| tool_admission.revalidateLiveActionPermissionOutcome(
            admission,
            arena,
            call,
            permission_mode,
            merged_grants,
            action.authority,
            action.human_approval,
        ),
    } else tool_admission.requestPermissionOutcome(
        admission,
        arena,
        call,
        permission_mode,
        merged_grants,
    );
}

fn instructionReadAllowed(raw_ctx: *anyopaque, arena: Allocator, path: []const u8, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority) !bool {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const tool_ctx = try ctx.toolContext(arena);
    const merged_grants = try grantsForAdmission(arena, local_grants, tool_ctx.permission_grants, live_authority);
    return tool_admission.instructionReadAllowed(tool_ctx.admissionInputWithLiveAuthority(live_authority), arena, path, permission_mode, merged_grants);
}

const TestReviewTurn = struct {
    tool_calls: [1]ToolCall,
    root_messages: [1][]const u8,

    fn init(root_text: []const u8, call: ToolCall) TestReviewTurn {
        return .{
            .tool_calls = .{call},
            .root_messages = .{root_text},
        };
    }

    fn context(self: *const TestReviewTurn) permission_auto_classifier.ReviewTurnContext {
        return .{
            .model = "openai/gpt-5",
            .pending_assistant = .{ .role = .assistant, .tool_calls = &self.tool_calls },
            .target_call_id = self.tool_calls[0].id,
            .origin = .root,
            .trusted_root_context = self.root_messages[0],
        };
    }
};

/// The subagent whose call `call_id` is, for a check the parent answers
/// (`SubagentApprovalCheck` builds `subagent:<name>:<call>`), or null for
/// main's own call.
fn subagentCardAgent(call_id: []const u8) ?[]const u8 {
    const prefix = "subagent:";
    if (!std.mem.startsWith(u8, call_id, prefix)) return null;
    const rest = call_id[prefix.len..];
    const end = std.mem.findScalar(u8, rest, ':') orelse return null;
    if (end == 0) return null;
    return rest[0..end];
}

fn requestAcpPermission(
    raw_ctx: *anyopaque,
    alloc: Allocator,
    request: permission_request.PermissionRequest,
    call: ToolCall,
    _: ?*const diff_mod.FileReview,
    _: ?[]const PermissionGrant,
) anyerror!permission_request.OwnedPermissionResponse {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    return askAcpPermission(ctx, alloc, request, call, null);
}

/// fork(byok): the prompter a prompt turn lends its session's commands'
/// `fxtool` for the turn (`tool_bridge_lease.zig`): it asks in this turn, as
/// the turn's own prompts do, and the turn's end takes its question back.
const BridgeTurnAsker = struct {
    ctx: *AcpContext,
    lease: *server.tool_bridge_lease.TurnLease,
    turn: u64,
    /// The session's agent in the bridge, as the turn started.
    agent: u32,

    /// The turn starts: it lends its prompter first, so the requests that
    /// waited for a turn find it when the bridge checks them again.
    fn start(self: *BridgeTurnAsker) void {
        self.lease.lend(self.prompter(), self.turn);
        tool_bridge.turnStarted(self.agent);
    }

    /// The turn ends: the bridge first learns that no turn runs, so a
    /// question taken back waits for the next turn, and then the turn takes
    /// its prompter and its open questions back.
    fn end(self: *BridgeTurnAsker) void {
        tool_bridge.turnEnded(self.agent);
        self.lease.revoke(withdrawToolBridgeQuestions, @ptrCast(self.ctx.state));
    }

    fn prompter(self: *BridgeTurnAsker) permission_prompter.Prompter {
        return .{
            .observer = self.ctx.observer,
            .context = @ptrCast(self),
            .request_fn = requestAcpBridgePermission,
            .retain_grant_fn = retainAcpBridgeGrant,
            .person_answers = true,
        };
    }
};

fn withdrawToolBridgeQuestions(raw: *anyopaque) void {
    server.cancelBridgePermissionRequests(@ptrCast(@alignCast(raw)));
}

/// fork(byok): whether the session's commands could call its tools with
/// `fxtool`: where the bridge exists, for a client that can be asked, with
/// fx's own shell tool. A prompt turn then answers the commands' prompts
/// (`BridgeTurnAsker`), so a switch of CodeMode during the turn needs none.
fn toolBridgeRuns(state: *const server.ServerState) bool {
    if (comptime !tool_bridge.supported) return false;
    return state.initialized and server.codeModeAvailable(state);
}

/// fork(byok): whether the session lends its commands its tools now: the
/// bridge runs and CodeMode is on (`server.codeModeServes`).
fn toolBridgeServes(state: *const server.ServerState) bool {
    return toolBridgeRuns(state) and server.codeModeServes(state);
}

/// fork(byok): what the open session's agent lends its commands' `fxtool`.
fn toolBridgeAgent(state: *server.ServerState) tool_bridge_capability.AgentCapability {
    return .{ .context = @ptrCast(state), .id = state.tool_bridge_lease.agentId(), .open_fn = openToolBridge };
}

/// fork(byok): runs on a bridge task: builds one request's check and call
/// from the open session as it is now, with copies of what a switch of the
/// model or the mode frees. Its prompts go to the running prompt turn, if one
/// runs (`tool_bridge_lease.zig`); between turns a check that needs a person
/// waits for the next one. The session that started the command must still
/// be the open one: a closed session's agent has ended. The host's tools are
/// callable too, so an infx or libfx host's own tools reach a command.
fn openToolBridge(raw: *anyopaque, arena: Allocator, opening: tool_bridge_capability.Opening) anyerror!tool_bridge_capability.Capability {
    const state: *server.ServerState = @ptrCast(@alignCast(raw));
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer state.subagent_authority_mutex.unlock(io_mod.getIo());
    if (!state.tool_bridge_lease.isAgent(opening.agent_id)) return error.AgentEnded;
    const session = if (state.active_session) |*active| active else return error.AgentEnded;
    // CodeMode turned off since the command started: its calls are refused,
    // as a new command would get no `fxtool`.
    if (!toolBridgeServes(state)) return error.CodeModeOff;
    const route = try arena.create(ModelRoute);
    route.* = try ModelRoute.take(arena, state, session);
    const ctx = try arena.create(AcpContext);
    ctx.* = .{
        .alloc = state.alloc,
        .state = state,
        .session_id = try arena.dupe(u8, session.session_id),
        .captured_mode = try arena.dupe(u8, session.mode),
        .captured_permission_mode = session.permission_mode,
        .route = route,
    };
    const sign_in = try ctx.toolSignInLocked(arena);
    const grants = try types.dupePermissionGrantSlice(arena, session.session_grants);
    var tc = ctx.toolContextWithSignIn(sign_in, grants);
    tc.session_grants = grants;
    tc.permission_prompter = try state.tool_bridge_lease.prompter(arena, opening.cancel);
    tc.host_tool_provider = bridgeHostToolProvider(state);
    // No turn's cancel, observer, or output applies to the call.
    tc.cancel_flag = null;
    tc.observer = null;
    return tool_bridge_agent.openBridgeRequest(arena, .{
        .ctx = tc,
        .prompt_later = true,
        .host_tools = state.host_tools.dynamic_tools,
        .mode_policy = if (try state.cfg.mode_registry.readOnlyPolicy(arena, activeToolSet(state), session.mode)) |policy|
            .{ .allowed = policy.allowed, .governed = policy.governed, .denial = policy.denial }
        else
            null,
    }, opening);
}

fn requestAcpBridgePermission(
    raw: *anyopaque,
    alloc: Allocator,
    request: permission_request.PermissionRequest,
    call: ToolCall,
    _: ?*const diff_mod.FileReview,
    _: ?[]const PermissionGrant,
) anyerror!permission_request.OwnedPermissionResponse {
    const asker: *BridgeTurnAsker = @ptrCast(@alignCast(raw));
    return askAcpPermission(asker.ctx, alloc, request, call, asker);
}

fn retainAcpBridgeGrant(raw: *anyopaque, tool_name: []const u8, target_path: []const u8, shell_epoch: u64) anyerror!void {
    const asker: *BridgeTurnAsker = @ptrCast(@alignCast(raw));
    return retainAcpGrant(@ptrCast(asker.ctx), tool_name, target_path, shell_epoch);
}

/// Asks the client, in `ctx`'s turn, whether `call` may run. fork(byok):
/// `bridge` is set for a command's `fxtool` call: its question shows only
/// while the turn that lent `bridge` runs, under a card of its own that this
/// finishes with the answer, since no row of the call shows in ACP.
fn askAcpPermission(
    ctx: *AcpContext,
    alloc: Allocator,
    request: permission_request.PermissionRequest,
    asked_call: ToolCall,
    bridge: ?*BridgeTurnAsker,
) anyerror!permission_request.OwnedPermissionResponse {
    var validated_arguments: std.Io.Writer.Allocating = .init(alloc);
    defer validated_arguments.deinit();
    try writeValidatedToolArguments(alloc, &validated_arguments.writer, asked_call.arguments_json);

    var pending_arena = std.heap.ArenaAllocator.init(alloc);
    defer pending_arena.deinit();
    // A request asks again in each turn until one answers, so each turn's
    // card has its own id.
    var call = asked_call;
    if (bridge) |asker| call.id = try pending_arena.allocator().print("{s}-turn-{d}", .{ asked_call.id, asker.turn });

    prompt_test_controls.pauseBeforePermissionInsert();
    // fork(byok): a command's call that finds the turn cancelled, or another
    // question open, asks again in a later turn rather than reading either
    // as the person's refusal.
    if (server.outboundClosedOrCancelled(ctx.state)) return if (bridge != null) error.PermissionPromptUnavailable else error.Cancelled;
    // fork(byok): a request already gone (its command or agent ended) shows
    // no question; its call runs nothing either way.
    if (bridge != null) if (request.cancel) |cancel| if (cancel.load(.acquire))
        return permission_request.OwnedPermissionResponse.init(alloc, .deny, null);
    if (bridge) |asker| if (!asker.lease.startQuestion(asker.turn)) return error.PermissionPromptUnavailable;
    // Until the client has the question, a turn end waits to take it back.
    var question_started = bridge != null;
    defer if (question_started) bridge.?.lease.questionShown();
    const begun = if (bridge != null) server.beginBridgePermissionRequest(ctx.state) else server.beginPermissionRequest(ctx.state);
    const request_id = begun orelse
        return if (bridge != null)
            error.PermissionPromptUnavailable
        else if (server.outboundClosedOrCancelled(ctx.state))
            error.Cancelled
        else
            error.PermissionRequestAlreadyPending;
    errdefer {
        server.cancelPermissionRequest(ctx.state, request_id);
        _ = server.awaitPermissionDecision(ctx.state, request_id);
    }

    // A card the call already has (a shell call's) is finished by that
    // call's own transport; a card this check creates is finished here, with
    // the answer.
    const had_card = ctx.hasPublishedToolCall(call.id);
    const for_subagent = subagentCardAgent(call.id) != null;
    const tool_call_id = try ctx.sendToolCallPending(pending_arena.allocator(), call);

    var params: std.Io.Writer.Allocating = .init(alloc);
    defer params.deinit();
    try params.writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(ctx.session_id, &params.writer);
    try params.writer.writeAll(",\"toolCall\":{\"toolCallId\":");
    try jsonrpc.writeJsonStr(tool_call_id, &params.writer);
    try params.writer.writeAll(",\"name\":");
    try jsonrpc.writeJsonStr(acpToolName(call.name), &params.writer);
    try params.writer.writeAll(",\"title\":");
    try jsonrpc.writeJsonStr(request.label, &params.writer);
    try params.writer.writeAll(",\"kind\":");
    try jsonrpc.writeJsonStr(mapToolKind(call.name).jsonString(), &params.writer);
    try params.writer.writeAll(",\"status\":\"pending\",\"rawInput\":");
    try params.writer.writeAll(validated_arguments.written());
    // Why fx asks, such as a safety review that gave no decision.
    if (request.explanation) |explanation| {
        try params.writer.writeAll(",\"content\":[{\"type\":\"content\",\"content\":{\"type\":\"text\",\"text\":");
        try jsonrpc.writeJsonStr(explanation, &params.writer);
        try params.writer.writeAll("}}]");
    }
    try params.writer.writeAll("},\"options\":[");
    try writePermissionOption(&params.writer, "allow_once", "Allow once", "allow_once");
    try params.writer.writeByte(',');
    try writePermissionOption(&params.writer, "allow_always", "Allow for this session", "allow_always");
    try params.writer.writeByte(',');
    try writePermissionOption(&params.writer, "reject_once", "Reject", "reject_once");
    try params.writer.writeAll("]}");

    try ctx.state.writer.writeRequest(
        alloc,
        .{ .integer = @intCast(request_id) },
        "session/request_permission",
        params.writer.buffered(),
    );
    if (question_started) {
        question_started = false;
        bridge.?.lease.questionShown();
    }
    // fork(byok): a command's question that no person answered (taken back,
    // or answered `cancelled` once the turn was cancelled) asks again in a
    // later turn rather than reading as a refusal. A `cancelled` answer in a
    // turn that still runs is the client's refusal, so it does not ask again.
    const answered: ?types.ToolPermissionDecision = if (bridge) |asker| switch (server.awaitBridgePermissionDecision(ctx.state, request_id, request.cancel)) {
        .decided => |decision| decision,
        .taken_back => null,
        .cancelled => if (asker.lease.turnRuns(asker.turn) and !server.outboundClosedOrCancelled(ctx.state)) .deny else null,
    } else server.awaitPermissionDecision(ctx.state, request_id);
    // fork(byok): the request went (its command or agent ended) while its
    // question showed: whatever came back, its call runs nothing.
    const withdrawn = bridge != null and if (request.cancel) |cancel| cancel.load(.acquire) else false;
    if (bridge) |asker| if (!had_card) {
        // A failed update costs only the card's status, as below.
        const finished = if (withdrawn)
            ctx.sendToolCallError(tool_call_id, bridge_withdrawn_text)
        else if (answered) |decision| switch (decision) {
            .once, .always => ctx.sendToolCallCompletedWithCommandResult(tool_call_id, "Allowed. The command's fxtool call runs.", null),
            else => ctx.sendToolCallError(tool_call_id, if (asker.lease.turnRuns(asker.turn))
                "Refused. The command's fxtool call runs nothing."
            else
                bridge_unanswered_text),
        } else ctx.sendToolCallError(tool_call_id, bridge_unanswered_text);
        finished catch |err| debug_trace.logf("acp", "fxtool approval card not finished call_id={s} err={s}", .{ tool_call_id, @errorName(err) });
    };
    const decision = if (withdrawn) .deny else answered orelse return error.PermissionPromptUnavailable;
    if (for_subagent and !had_card) {
        switch (decision) {
            // A failed update costs only the card's status: the answer is
            // already decided, and the child reads it either way.
            .once, .always => ctx.sendToolCallCompletedWithCommandResult(tool_call_id, "The parent's check allowed this call.", null) catch |err|
                debug_trace.logf("acp", "approval check card not finished call_id={s} err={s}", .{ tool_call_id, @errorName(err) }),
            else => ctx.sendToolCallError(tool_call_id, "The parent's check refused this call.") catch |err|
                debug_trace.logf("acp", "approval check card not failed call_id={s} err={s}", .{ tool_call_id, @errorName(err) }),
        }
    }
    return permission_request.OwnedPermissionResponse.init(alloc, decision, null);
}

const bridge_unanswered_text = "The turn ended before an answer. The command's fxtool call asks again in the next turn.";
const bridge_withdrawn_text = "The command's fxtool call ended before an answer, so nothing runs.";

fn writeValidatedToolArguments(alloc: Allocator, writer: *std.Io.Writer, arguments_json: []const u8) !void {
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, arguments_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidToolArgumentsJson,
    };
    defer parsed.deinit();
    if (jsonrpc.exceedsValueDepth(parsed.value)) return error.InvalidToolArgumentsJson;
    try text_utils.writeJsonCompact(parsed.value, writer);
}

fn writePermissionOption(
    writer: *std.Io.Writer,
    option_id: []const u8,
    name: []const u8,
    kind: []const u8,
) !void {
    try writer.writeAll("{\"optionId\":");
    try jsonrpc.writeJsonStr(option_id, writer);
    try writer.writeAll(",\"name\":");
    try jsonrpc.writeJsonStr(name, writer);
    try writer.writeAll(",\"kind\":");
    try jsonrpc.writeJsonStr(kind, writer);
    try writer.writeByte('}');
}

fn describeToolAction(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, display_target: ?[]const u8, _: []const []const u8) ![]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    return tool_presentation.formatPlainAction(arena, .{
        .tool_registry = ctx.toolRegistry(),
        .call = call,
        .display_target = display_target,
    });
}

fn resolveToolActionDisplayTarget(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall) !?[]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    return tool_presentation.resolveTerminalDisplayTarget(
        arena,
        ctx.toolRegistry(),
        ctx.state.workspace_root,
        &ctx.state.terminal_client,
        &ctx.state.managed_executions,
        call,
    );
}

fn describeToolActionCompleted(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, display_target: ?[]const u8, _: []const []const u8) ![]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    if (try tool_presentation.formatSubagentPlainAction(arena, call, .completed)) |line| return line;
    return tool_presentation.formatPlainAction(arena, .{
        .tool_registry = ctx.toolRegistry(),
        .call = call,
        .display_target = display_target,
    });
}

fn describeToolActionDenied(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, display_target: ?[]const u8, label: []const u8, _: []const []const u8) ![]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    if (try tool_presentation.formatSubagentPlainAction(arena, call, .{ .stopped = label })) |line| return line;
    const action = try tool_presentation.formatPlainAction(arena, .{
        .tool_registry = ctx.toolRegistry(),
        .call = call,
        .display_target = display_target,
    });
    return arena.print("{s}: {s}", .{ label, action });
}

fn permissionTargetForCall(raw_ctx: *anyopaque, arena: Allocator, call: ToolCall, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const tool_ctx = tool_runtime.withAdvertisedDynamicToolNames(
        try ctx.toolContext(arena),
        advertised_dynamic_tool_names,
    );
    return tool_admission.permissionTargetForCall(tool_ctx.admissionInput(), arena, call);
}

/// The id a client knows the call by. Out of memory reaches the caller. Any
/// other failure drops the card, so the call's updates go under "call_unknown".
fn pendingToolCallId(ctx: *AcpContext, arena: Allocator, call: ToolCall) Allocator.Error![]const u8 {
    return ctx.sendToolCallPending(arena, call) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            debug_trace.logf("acp", "tool call card dropped, updates use call_unknown call={s} err={s}", .{ call.id, @errorName(err) });
            return "call_unknown";
        },
    };
}

fn executeToolCall(
    raw_ctx: *anyopaque,
    request: agent_runtime.ToolExecutionRequest,
) !ToolExecutionResult {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));

    const acp_id = try pendingToolCallId(ctx, request.call_allocator, request.call);
    ctx.sendToolCallProgressText(acp_id, null) catch {};

    // The call's own copy of the sign-in lives in this arena, which frees it on
    // every path: success, error, and cancel.
    var tool_sign_in = std.heap.ArenaAllocator.init(ctx.alloc);
    defer tool_sign_in.deinit();
    var tool_ctx = try ctx.toolContext(tool_sign_in.allocator());
    tool_ctx.root_user_intent_context = request.root_user_intent_context;
    tool_ctx.root_user_messages = request.root_user_messages;
    tool_ctx.root_user_evidence_complete = request.root_user_evidence_complete;
    var progress_ctx = AcpWebSearchProgressContext{ .ctx = ctx, .tool_call_id = acp_id };
    var fetch_progress_ctx = AcpWebFetchProgressContext{ .ctx = ctx, .tool_call_id = acp_id };
    tool_ctx.web_search_progress_ctx = @ptrCast(&progress_ctx);
    tool_ctx.on_web_search_progress = onWebSearchProgress;
    tool_ctx.web_fetch_progress_ctx = @ptrCast(&fetch_progress_ctx);
    tool_ctx.on_web_fetch_progress = onWebFetchProgress;
    var execution_request = request;
    execution_request.session_grants = try grantsForAdmission(
        tool_sign_in.allocator(),
        request.session_grants,
        tool_ctx.permission_grants,
        request.live_authority,
    );
    tool_ctx.session_grants = execution_request.session_grants;
    tool_ctx.advertised_dynamic_tool_names = request.advertised_dynamic_tool_names;
    tool_ctx.agent_settings = request.agent_settings;
    const result = (if (comptime host_target.is_wasm)
        tool_runtime.executeHostToolCallAuthorized(tool_ctx, execution_request)
    else
        tool_runtime.executeToolCallAuthorized(tool_ctx, execution_request)) catch |err| {
        const err_text = try formatToolExecutionError(
            raw_ctx,
            request.result_allocator,
            request.call.name,
            err,
        );
        sendAuthorizedToolCallError(ctx, request, acp_id, err, err_text);
        return err;
    };

    return completeAuthorizedToolCallTransport(ctx, request, acp_id, result);
}

fn sendAuthorizedToolCallError(
    ctx: *AcpContext,
    _: agent_runtime.ToolExecutionRequest,
    acp_id: []const u8,
    _: anyerror,
    err_text: []const u8,
) void {
    ctx.sendToolCallError(acp_id, err_text) catch {};
}

fn completeAuthorizedToolCallTransport(
    ctx: *AcpContext,
    request: agent_runtime.ToolExecutionRequest,
    acp_id: []const u8,
    result: ToolExecutionResult,
) ToolExecutionResult {
    return completeToolCallTransport(ctx, request.call, acp_id, result);
}

/// Gives the session's store a finished call's result (`SessionSink.toolResult`):
/// a journal keeps it, so a crash before the next checkpoint answers the call
/// with what the model sees, its images too, instead of with "may have partly
/// run". Nothing waits for it. A cancelled call did not finish and stays
/// unanswered.
fn keepToolResult(ctx: *AcpContext, call: ToolCall, result: ToolExecutionResult) void {
    if (result.cancelled) return;
    const session = if (ctx.state.active_session) |*value| value else return;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    session.sink.toolResult(.{
        .id = call.id,
        .name = call.name,
        .failed = result.status == .failure,
        .output = result.model_output,
        .images = if (result.tool_result_memory) |memory| memory.tool_images else &.{},
    }) catch |err| {
        debug_trace.logf("session", "event=libfx_journal_tool_result_dropped call={s} err={s} answered_by=next_progress", .{ call.id, @errorName(err) });
    };
}

fn completeToolCallTransport(
    ctx: *AcpContext,
    call: ToolCall,
    acp_id: []const u8,
    result: ToolExecutionResult,
) ToolExecutionResult {
    keepToolResult(ctx, call, result);
    const shell_text = tool_call_presentation.shellUpdateContentText(
        ctx.alloc,
        call.name,
        result.display_output orelse result.model_output,
    ) catch null;
    defer if (shell_text) |text| ctx.alloc.free(text);
    const output_text = shell_text orelse toolUpdateContentText(result);
    if (result.status == .failure) {
        ctx.sendToolCallErrorWithCommandResult(
            acp_id,
            output_text,
            result.command_result_json,
        ) catch {};
        return result;
    }
    if (file_mutation_contract.isToolName(call.name) and
        result.committed_file_handoff != null)
    {
        var deferred = result;
        deferred.deferred_tool_completion = .{
            .transport_id = acp_id,
            .content_text = output_text,
            .command_result_json = result.command_result_json,
        };
        return deferred;
    }
    ctx.sendToolCallCompletedWithCommandResult(
        acp_id,
        output_text,
        result.command_result_json,
    ) catch {};
    return result;
}

fn publishCommittedFileHandoff(
    _: *anyopaque,
    _: file_mutation.CommittedFileHandoff,
) agent_runtime.SecondaryPublicationReport {
    return .{ .diff = .skipped, .tracker = .skipped };
}

fn publishDeferredToolCompletion(
    raw_ctx: *anyopaque,
    completion: agent_runtime.DeferredToolCompletion,
) agent_runtime.TransportPublicationOutcome {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    ctx.sendToolCallCompletedWithCommandResult(
        completion.transport_id,
        completion.content_text,
        completion.command_result_json,
    ) catch |err| {
        debug_trace.logf(
            "acp",
            "deferred ACP completion publication failed call_id={s} err={s}",
            .{ completion.transport_id, @errorName(err) },
        );
        return .failed;
    };
    return .published;
}

const AcpWebSearchProgressContext = struct {
    ctx: *AcpContext,
    tool_call_id: []const u8,
};

const AcpWebFetchProgressContext = struct {
    ctx: *AcpContext,
    tool_call_id: []const u8,
};

fn onWebSearchProgress(raw_ctx: *anyopaque, _: []const u8, progress: types.WebSearchProgress) void {
    const progress_ctx: *AcpWebSearchProgressContext = @ptrCast(@alignCast(raw_ctx));
    progress_ctx.ctx.sendWebSearchProgress(progress_ctx.tool_call_id, progress) catch {};
}

fn onWebFetchProgress(raw_ctx: *anyopaque, _: []const u8, progress: types.WebFetchProgress) void {
    const progress_ctx: *AcpWebFetchProgressContext = @ptrCast(@alignCast(raw_ctx));
    progress_ctx.ctx.sendWebFetchProgress(progress_ctx.tool_call_id, progress) catch {};
}

fn writeWebSearchProgressUpdate(alloc: Allocator, writer: *std.Io.Writer, tool_call_id: []const u8, progress: types.WebSearchProgress) !void {
    const text = try tool_presentation.formatWebSearchProgressPlain(alloc, progress);
    defer alloc.free(text);
    try acp_types.writeToolCallUpdate(writer, tool_call_id, .in_progress, text);
}

fn writeWebFetchProgressUpdate(alloc: Allocator, writer: *std.Io.Writer, tool_call_id: []const u8, progress: types.WebFetchProgress) !void {
    const text = try tool_presentation.formatWebFetchProgressPlain(alloc, progress);
    defer alloc.free(text);
    try acp_types.writeToolCallUpdate(writer, tool_call_id, .in_progress, text);
}

fn recordToolCallRejected(
    raw_ctx: *anyopaque,
    arena: Allocator,
    call: ToolCall,
    model_output: []const u8,
    display_output: ?[]const u8,
    command_result_json: ?[]const u8,
) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    // A card gets one final update. A call named like a provider search is
    // finished from the terminal lifecycle event, under the id it streamed
    // with, before this hook runs.
    if (ctx.finalUpdateSent(call.id)) return;
    if (call.provisional_id) |provisional_id| {
        if (ctx.finalUpdateSent(provisional_id)) return;
    }
    const acp_id = try pendingToolCallId(ctx, arena, call);
    ctx.sendToolCallErrorWithCommandResult(
        acp_id,
        toolUpdateContentText(.{
            .status = .failure,
            .model_output = model_output,
            .display_output = display_output,
        }),
        command_result_json,
    ) catch {};
}

fn recordToolCallFailed(
    raw_ctx: *anyopaque,
    arena: Allocator,
    call: ToolCall,
    model_output: []const u8,
    display_output: ?[]const u8,
    command_result_json: ?[]const u8,
) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const acp_id = try pendingToolCallId(ctx, arena, call);
    ctx.sendToolCallErrorWithCommandResult(
        acp_id,
        toolUpdateContentText(.{
            .status = .failure,
            .model_output = model_output,
            .display_output = display_output,
        }),
        command_result_json,
    ) catch {};
}

fn toolUpdateContentText(result: ToolExecutionResult) []const u8 {
    return tool_call_presentation.toolUpdateContentText(
        result.status == .failure,
        if (result.status == .failure) (result.display_output orelse result.model_output) else result.model_output,
    );
}

fn propagateHistoryTurn(raw_ctx: *anyopaque, turn: HistoryTurn) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    if (ctx.state.active_session) |*session| {
        try persistAcpHistoryTurn(
            ctx.alloc,
            session,
            turn,
            ctx.current_prompt_input,
            ctx.state.alloc,
        );
        if (std.meta.activeTag(turn) != .compacted_summary) ctx.history_committed = true;
    }
}

/// The callbacks that save the turn's facts to the active session's sink
/// as the runtime reaches them, as on every host.
const SessionCallbacks = session_callbacks.SessionCallbacks(AcpContext, struct {
    pub fn writeMutex(ctx: *AcpContext) ?*std.Io.Mutex {
        const session = if (ctx.state.active_session) |*value| value else return null;
        return &session.session_write_mutex;
    }

    pub fn sink(ctx: *AcpContext) session_sink.SessionSink {
        const session = if (ctx.state.active_session) |*value| value else return .none;
        return session.sink;
    }

    /// A call to an idempotent tool that does not write runs ahead of its
    /// intent: a crash before the intent lands only makes the model ask
    /// again, and running a lookup twice under a new execution id is
    /// harmless. Every other call waits, so a call with effects is never
    /// unrecorded, and an idempotent writer keeps the execution id its effect
    /// is keyed on: only a stored intent reruns a call under the same id. A
    /// call fx's registry does not hold runs nothing here, so it does not
    /// wait. That is every call the provider ran: it is named for the
    /// provider's search backend, such as `exa_search`, and a libfx session
    /// registers its provider tool as `web_search` (`server.zig`
    /// `libfx_provider_tools`).
    pub fn intentWaits(ctx: *AcpContext, calls: []const ToolCall) bool {
        const registry = ctx.toolRegistry();
        for (calls) |call| {
            const tool = registry.lookup(call.name) orelse continue;
            if (tool.host_idempotent and tool.host_concurrent) continue;
            return true;
        }
        return false;
    }

    pub fn model(ctx: *AcpContext) []const u8 {
        const session = if (ctx.state.active_session) |*value| value else return "";
        return session.model;
    }

    pub fn yieldRequested(ctx: *AcpContext) bool {
        const session = if (ctx.state.active_session) |*value| value else return false;
        return hostAskedToYield(session);
    }

    /// The turn ends here, cancelled or stopped: the libfx steers it never
    /// placed are withdrawn while they still belong to it, before the clear
    /// ends it.
    pub fn turnEnding(ctx: *AcpContext) !void {
        const session = if (ctx.state.active_session) |*value| value else return;
        try handBackUnplacedSteersLocked(ctx.alloc, ctx.state.alloc, session);
    }
});

/// Where a subagent's captures go: the store's home and the active
/// session's folder, while captures are on.
fn childCaptureTarget(state: *server.ServerState) ?turn_capture.Target {
    if (comptime !turn_capture.supported) return null;
    if (!state.workspace_capture) return null;
    const store = server.sessionsStore(state) orelse return null;
    const path = if (state.active_session) |*active| active.workspace_root else state.workspace_root;
    return .{ .home = store.home, .path = path };
}

/// What a workspace capture of `session` needs, or null when captures are
/// off or the session is not saved. A cancel that stops the turn ends a
/// capture early; a steer that cuts the reply short does not
/// (`ActiveSessionState.turn_cancel`).
fn workspaceCaptureContext(session: *server.ActiveSessionState) ?turn_capture.Context {
    return turn_capture.contextFor(session.sink, session.capture_home, session.workspace_root, std.heap.c_allocator, &session.turn_cancel);
}

test "an ACP session's workspace captures watch its turn cancel, not the flag a steer sets" {
    var session = server.ActiveSessionState{
        .session_id = @constCast("session"),
        .model = @constCast("model"),
        .mode = "default",
        .workspace_root = "/tmp/workspace",
        .api_key = "",
        .agent_step_limit = 0,
        .turn_settings = .{ .max_tool_result_bytes = 0 },
        .permission_mode = .ask,
        .permission_rules = .{},
        .session_rt = .{ .max_history_turns = 0 },
        .cancel_flag = std.atomic.Value(bool).init(false),
        .pending_prompt_id = null,
        // Only its address is taken.
        .sink = .{ .v2 = @ptrFromInt(@alignOf(session_adapter.Session)) },
        .capture_home = "/tmp/home",
    };
    const context = workspaceCaptureContext(&session).?;
    try std.testing.expectEqual(@as(?*const std.atomic.Value(bool), &session.turn_cancel), context.cancel);
}

fn startWorkspaceCapture(raw_ctx: *anyopaque, fresh: bool, step: agent_runtime.AgentRuntimeDeps.WorkspaceCaptureStep) void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*value| value else return;
    if (step == .settle) return session.turn_capture.settle();
    const context = workspaceCaptureContext(session) orelse return;
    switch (step) {
        .begin => session.turn_capture.begin(context, fresh),
        .capture => session.turn_capture.start(context, &session.session_write_mutex),
        .settle => unreachable,
    }
}

fn reachWorkspace(raw_ctx: *anyopaque, dir: []const u8, tool_name: []const u8) void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*value| value else return;
    const context = workspaceCaptureContext(session) orelse return;
    session.turn_capture.reach(context, dir, tool_name, &session.session_write_mutex);
}

/// The wire a libfx journal on this connection reaches its host by: each
/// event as a `libfx/journal_append` notification, and a wait for the host's
/// store as a `libfx/journal_flush` request, which the web core asks its
/// host's import for instead.
pub fn journalWire(state: *server.ServerState) session_sink.JournalWire {
    return .{ .context = state, .append_fn = appendJournalEvents, .flush_fn = flushJournalWire };
}

fn appendJournalEvents(context: *anyopaque, alloc: Allocator, params_json: []const u8) !void {
    const state: *server.ServerState = @ptrCast(@alignCast(context));
    try state.writer.writeNotification(alloc, "libfx/journal_append", params_json);
}

fn flushJournalWire(context: *anyopaque, alloc: Allocator, session_id: []const u8) !void {
    try flushJournal(@ptrCast(@alignCast(context)), alloc, session_id);
}

/// Waits until the host holds every journal event sent so far: through the
/// host's own flush where it gives one (`acp_runner.Config.journal_flush`),
/// else with a `libfx/journal_flush` request.
fn flushJournal(state: *server.ServerState, alloc: Allocator, session_id: []const u8) !void {
    if (state.cfg.journal_flush) |flush| return flush();
    if (server.outboundClosedOrCancelled(state)) return error.Cancelled;
    const outbound_id = (server.beginOutboundRequest(state, .journal) catch
        return error.JournalFlushFailed) orelse
        return if (server.outboundClosedOrCancelled(state))
            error.Cancelled
        else
            error.JournalFlushFailed;
    var awaiting = true;
    errdefer if (awaiting) {
        server.cancelOutboundRequest(state, outbound_id);
        if (server.awaitOutboundResponse(state, outbound_id, .journal)) |owned| {
            var abandoned = owned;
            abandoned.deinit(state.alloc);
        }
    };
    var params: std.Io.Writer.Allocating = .init(alloc);
    defer params.deinit();
    try params.writer.writeAll("{\"sessionId\":");
    try jsonrpc.writeJsonStr(session_id, &params.writer);
    try params.writer.writeByte('}');
    state.writer.writeRequest(alloc, .{ .integer = @intCast(outbound_id) }, "libfx/journal_flush", params.written()) catch
        return error.JournalFlushFailed;
    var response = server.awaitOutboundResponse(state, outbound_id, .journal) orelse return error.JournalFlushFailed;
    awaiting = false;
    defer response.deinit(state.alloc);
    if (response.cancelled) return error.Cancelled;
    if (response.error_json != null or response.result_json == null) return error.JournalFlushFailed;
}

/// Records the libfx steers the ending turn accepted and never placed, as a
/// user cancel leaves them, as withdrawn. The model never saw them, so the
/// host may run them next. They are withdrawn before the turn's end, while
/// they still belong to it. The caller holds `session_write_mutex`.
/// `backing` owns the queued steering.
fn handBackUnplacedSteersLocked(alloc: Allocator, backing: Allocator, session: *server.ActiveSessionState) !void {
    const ids = try session.steering.takeUnplacedInputs(backing, alloc);
    defer {
        for (ids) |id| alloc.free(id);
        if (ids.len > 0) alloc.free(ids);
    }
    for (ids) |id| try session.sink.inputWithdrawn(.{ .named = id });
    if (ids.len > 0) debug_trace.logf("acp", "handed back unplaced libfx steers count={d}", .{ids.len});
}

fn copySessionGrants(
    alloc: Allocator,
    state: *server.ServerState,
    session: *const server.ActiveSessionState,
) Allocator.Error![]types.PermissionGrant {
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer state.subagent_authority_mutex.unlock(io_mod.getIo());
    return types.dupePermissionGrantSlice(alloc, session.session_grants);
}

const AcpUnansweredApprovalCheck = struct {
    ctx: *AcpContext,
    root_user_intent_context: []const u8,
    advertised_dynamic_tool_names: []const []const u8,

    fn check(raw: *anyopaque, arena: Allocator, agent: []const u8, call: ToolCall) anyerror!?[]const u8 {
        const self: *AcpUnansweredApprovalCheck = @ptrCast(@alignCast(raw));
        var tool_ctx = try self.ctx.toolContext(arena);
        tool_ctx.session_grants = tool_ctx.permission_grants;
        tool_ctx.advertised_dynamic_tool_names = self.advertised_dynamic_tool_names;
        tool_ctx.root_user_intent_context = self.root_user_intent_context;
        return tool_runtime.checkSubagentApprovalCall(tool_ctx, arena, agent, call);
    }
};

/// The prompt ends once its whole tree is quiet: each report
/// or message a subagent sends runs as the session's next turn, and a report
/// shows on the subagent call that sent the work. A turn
/// started this way is the child's, never the user's, so the root context it
/// builds when it starts holds the user's requests, never the report. Returns the prompt's outcome when a turn
/// ends it early. Each turn's usage is added to `usage_total` when it ends.
fn runReportTurns(
    state: *server.ServerState,
    session: *server.ActiveSessionState,
    alloc: Allocator,
    ctx: *AcpContext,
    deps: *const agent_runtime.AgentRuntimeDeps,
    agent_config: agent_runtime.Config,
    base: worker_runtime.QueuedPrompt,
    usage_total: *types.Usage,
) !?TerminalOutcome {
    if (!state.cfg.allowsNativeTools()) return null;
    const tree = state.subagent_host orelse return null;
    const advertised_dynamic_tool_names = try alloc.alloc([]const u8, agent_config.initial_dynamic_tools.len);
    defer alloc.free(advertised_dynamic_tool_names);
    for (agent_config.initial_dynamic_tools, advertised_dynamic_tool_names) |tool, *name| {
        name.* = tool.name;
    }
    while (true) {
        switch (tree.awaitMailOrQuiet(&state.worker, &session.cancel_flag)) {
            .quiet, .stopped => return null,
            .mail => {},
            // Main's turn left subagent approvals unanswered: ask the ACP
            // client directly (`tests/tla/subagent/ParentApproval.tla` `AskClient`).
            .approvals_unanswered => {
                // Between turns, so the user's requests in the history are
                // all the check trusts.
                const history = try session.session_rt.snapshotHistory(alloc);
                defer types.freeHistoryTurnSlice(alloc, history);
                const root_user_intent_context = try auto_classifier_context.forTurn(alloc, null, history);
                defer alloc.free(root_user_intent_context);
                var check = AcpUnansweredApprovalCheck{
                    .ctx = ctx,
                    .root_user_intent_context = root_user_intent_context,
                    .advertised_dynamic_tool_names = advertised_dynamic_tool_names,
                };
                const resolved = tree.askUnansweredApprovals(&session.cancel_flag, .{
                    .context = &check,
                    .check_fn = AcpUnansweredApprovalCheck.check,
                });
                if (resolved == 0) {
                    debug_trace.eventf("mailbox", "approvals_prompt_empty", .{}, "reason=nothing_answered", .{});
                    if (session.cancel_flag.load(.seq_cst)) return null;
                    _ = state.worker.waitForPostOrNudgeTimeout(@TypeOf(tree.*).cancel_poll);
                }
                continue;
            },
        }
        const next = state.worker.takeQueuedPrompt(std.heap.c_allocator) orelse continue;
        defer worker_runtime.freeQueuedPrompt(std.heap.c_allocator, next);
        var answered = server.takeReportCall(state);
        defer if (answered) |*call| call.deinit(std.heap.c_allocator);
        const call_id = if (answered) |call| call.call_id else "";
        if (answered) |call| if (call.call_id.len > 0) {
            ctx.sendReportUpdate(call.call_id, next.prompt) catch |err| {
                debug_trace.logf("acp", "report update not sent call_id={s} err={s}", .{ call.call_id, @errorName(err) });
            };
            // A hook client learns how the work ended, as it learned it began.
            if (ctx.observer) |observer| if (call.outcome) |outcome| observer.emit(.{ .delegation = .{
                .call_id = call.call_id,
                .child_id = call.child_id,
                .work_id = call.work_id,
                .phase = switch (outcome) {
                    .completed => .completed,
                    .cancelled => .cancelled,
                    .failed, .interrupted, .lost => .failed,
                },
            } });
        };
        if (session.sink.keeps(.turns)) {
            session.session_write_mutex.lockUncancelable(io_mod.getIo());
            defer session.session_write_mutex.unlock(io_mod.getIo());
            try session.sink.openTurn();
        }
        const history = try session.session_rt.snapshotHistory(alloc);
        defer types.freeHistoryTurnSlice(alloc, history);
        // The images the session holds, as the app's turns get them, so a
        // message to a subagent names their saved files on this turn too.
        const image_catalog = try session.session_rt.snapshotImageCatalog(alloc, &.{});
        defer types.freeImageAttachmentSlice(alloc, image_catalog);
        // The first turn's sign-in may have been refreshed since; send the
        // current one, as a turn the user starts does.
        var sign_in = try TurnSignIn.capture(alloc, state, session);
        defer sign_in.deinit(alloc);
        const report_grants = try copySessionGrants(alloc, state, session);
        defer types.freePermissionGrantSlice(alloc, report_grants);
        var job = base;
        sign_in.apply(&job);
        job.grants = report_grants;
        // fork(byok): a report's turn is a new turn, named for `fx/turn/*`.
        job.turn_id = debug_trace.nextTurnId();
        server.noteActiveTurn(state, job.turn_id);
        job.prompt = next.prompt;
        job.author = next.author;
        job.delivery = .continuation;
        job.images = &.{};
        job.authorized_image_catalog = image_catalog;
        // The first turn's attachments have delivered their folders' rules.
        job.attached_files = .{};
        job.history = history;
        job.unversioned_history_count = session.session_rt.unversionedHistoryEnd();
        // A report's turn is a new turn: it resumes nothing of the first one.
        job.resumed = .{};
        debug_trace.eventf("mailbox", "acp_next_turn", .{}, "author={s} call_id={s}", .{ @tagName(next.author), call_id });
        const report_turn = agent_runtime.processAgentPrompt(&session.session_rt.agent, deps, null, .{
            .view = state.lifecycle_view,
            .scope = .{
                .kind = .acp,
                .workspace_root = session.workspace_root,
                .session_id = session.session_id,
            },
            .outcome_allocator = alloc,
        }, agent_config, job);
        usage_total.add(session.session_rt.agent.turn_usage);
        report_turn catch |err| {
            if (yieldedTurnStop(err)) |stop| return stop;
            endJournalTurn(alloc, state.alloc, session) catch |end_err| {
                debug_trace.logf("session", "event=libfx_journal_turn_end_failed err={s} turn_err={s}", .{ @errorName(end_err), @errorName(err) });
            };
            if (err == error.NonInteractivePermissionRequired) {
                ctx.applyRefusalStopReason();
                dropRefusedV2Turn(state, session, ctx.stop_reason);
                return null;
            }
            if (refusesAfterContentFilter(err, ctx.content_filter_blocked, state.cfg.minimalKernel())) {
                ctx.refuseAfterContentFilter();
                dropRefusedV2Turn(state, session, ctx.stop_reason);
                return null;
            }
            if (err == error.Cancelled and session.cancel_flag.load(.seq_cst)) return null;
            dropFailedV2Turn(state, session, err);
            return try promptExecutionFailure(err);
        };
        dropRefusedV2Turn(state, session, ctx.stop_reason);
        try endJournalTurn(alloc, state.alloc, session);
    }
}

/// Drops the v2 turn that a refused prompt left open, so the session never reads
/// it as interrupted (`tests/tla/acp/AcpStopReasons.tla` dropped_failure). Only
/// native `fx acp` does this. A libfx host ends its own turns, as it did before.
fn dropRefusedV2Turn(state: *server.ServerState, session: *server.ActiveSessionState, stop_reason: acp_types.StopReason) void {
    if (stop_reason != .refused or state.cfg.minimalKernel()) return;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    session.sink.dropOpenTurn("dropped_failure") catch |err| debug_trace.logf("session", "event=acp_refused_turn_drop_failed err={s}", .{@errorName(err)});
}

fn dropsFailedV2Turn(minimal_kernel: bool, err: anyerror) bool {
    return !minimal_kernel and !agent_runtime.sessionWriteFailure(err);
}

/// Drops the v2 turn that a prompt ended with a JSON-RPC error left open, so the
/// session never reads it as interrupted on reload. A failed session write is
/// left alone: the write that failed already said so, as the orchestrator does.
/// Native `fx acp` only, as `dropRefusedV2Turn`.
fn dropFailedV2Turn(state: *server.ServerState, session: *server.ActiveSessionState, err: anyerror) void {
    if (!dropsFailedV2Turn(state.cfg.minimalKernel(), err)) return;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    session.sink.dropOpenTurn("dropped_failure") catch |drop_err| debug_trace.logf("session", "event=acp_failed_turn_drop_failed err={s}", .{@errorName(drop_err)});
}

test "a failed ACP prompt drops its open turn only on native fx acp, never over a session write failure" {
    const Row = struct { minimal_kernel: bool, err: anyerror, drops: bool };
    const rows = [_]Row{
        .{ .minimal_kernel = true, .err = error.ModelError, .drops = false },
        .{ .minimal_kernel = true, .err = error.CheckpointWriteFailed, .drops = false },
        .{ .minimal_kernel = false, .err = error.CheckpointWriteFailed, .drops = false },
        .{ .minimal_kernel = false, .err = error.OutOfMemory, .drops = false },
        .{ .minimal_kernel = false, .err = error.ModelError, .drops = true },
        .{ .minimal_kernel = false, .err = error.AccessDenied, .drops = true },
    };
    for (rows) |row| try std.testing.expectEqual(row.drops, dropsFailedV2Turn(row.minimal_kernel, row.err));
}

/// Ends a journaled turn in the libfx journal as it ended in the session. One
/// that failed left no history entry, so its progress is cleared: resuming is
/// for turns a stopped process left open. Inputs it took and never placed are
/// settled. `session_alloc` owns the journal's state. With no journal, this
/// ends nothing: native `fx acp` drops a refused turn in `dropRefusedV2Turn`
/// and a failed one in `dropFailedV2Turn`.
///
/// The steers the turn never placed go back to the host here for a turn that
/// ended with no commit and no clear, as a failed or refused one does. A
/// committed turn handed them back with its commit (`persistAcpHistoryTurn`),
/// and a cancelled one whose checkpoint the runtime cleared handed them back
/// before the clear (`SessionCallbacks.checkpointCleared`), so a crash between
/// the two never leaves an accepted steer on an ended turn; here none are
/// left.
fn endJournalTurn(alloc: Allocator, session_alloc: Allocator, session: *server.ActiveSessionState) !void {
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    if (!session.sink.keeps(.input_placement)) return;
    try handBackUnplacedSteersLocked(alloc, session_alloc, session);
    try session.sink.turnEndedUncommitted(alloc);
}

/// Ends the turn a stop left that its host cancelled, as a cancel ends a
/// running turn: the steers it accepted and never placed, before the stop and
/// during this resume, go back to the host as withdrawn, and it commits as
/// interrupted. Nothing reruns and no model request goes out. `session_alloc`
/// owns the queued steering.
fn endCancelledResume(alloc: Allocator, session_alloc: Allocator, session: *server.ActiveSessionState) !void {
    {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        const withdrawn = try session.sink.withdrawLeftInputs();
        if (withdrawn > 0) debug_trace.logf("acp", "handed back unplaced libfx steers count={d} reason=cancelled_resume", .{withdrawn});
    }
    var turn = session.sink.leftTurn().?;
    turn.interrupted.terminal_reason = .cancelled;
    try persistAcpHistoryTurn(alloc, session, turn, null, session_alloc);
    session.sink.dropLeftTurn();
    debug_trace.logf("session", "event=libfx_journal_cancelled_turn_ended session={s} sent=none", .{session.session_id});
}

/// Commits the turn whose barrier a cancel interrupted as interrupted, from
/// the progress that barrier held, to the session and its journal. A turn
/// with finished steps was already committed on its way out.
fn commitCancelledJournalTurn(alloc: Allocator, session_alloc: Allocator, session: *server.ActiveSessionState, prompt_input: *ParsedPromptInput) !void {
    var cancelled = cancelled: {
        session.session_write_mutex.lockUncancelable(io_mod.getIo());
        defer session.session_write_mutex.unlock(io_mod.getIo());
        break :cancelled session.sink.takeCancelledCheckpoint() orelse return;
    };
    defer cancelled.deinit(session_alloc);
    try persistAcpHistoryTurn(alloc, session, cancelled.interruptedTurn(), prompt_input, session_alloc);
}

/// The saved record a native resume continues from. A record whose resume
/// asks the user first, as one saved while a terminal waited for its user
/// does, would wait for an answer ACP has no way to send. The client's request to continue is that answer, so the
/// request starts without the record, as a new one does.
fn resumeRecord(saved: ?recovery_rules.Record, yielded: bool) ?recovery_rules.Record {
    const record = saved orelse return null;
    var probe: recovery_rules.State = .{};
    const plan = recovery_rules.step(&probe, .{ .start = .{ .resume_from = record, .continues = yielded } }, 0);
    if (plan.send != null) return record;
    debug_trace.logf("session", "event=acp_resume_record_dropped reason=asks_user need={s}", .{if (probe.need) |need| @tagName(need) else "none"});
    return null;
}

/// Gives the history back the stopped turn a native resume took, when the
/// continued turn did not reach the history: the continuation ends, and the
/// turn goes back whole, as a reload reads it
/// (`session_adapter.Session.endFailedContinuation`). A turn that cannot go
/// back is freed, with a trace line.
fn returnStoppedTurn(session_alloc: Allocator, session: *server.ActiveSessionState, taken: session_runtime.SessionRuntime.TakenTurn) void {
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    session.sink.endFailedContinuation();
    session.session_rt.restoreTakenTurn(session_alloc, taken) catch |err| {
        debug_trace.logf("session", "event=acp_resume_turn_dropped reason=history_append_failed err={s}", .{@errorName(err)});
        types.freeHistoryTurn(session_alloc, taken.turn);
        return;
    };
    debug_trace.logf("session", "event=acp_resume_turn_returned reason=continued_turn_not_in_history", .{});
}

fn sessionChildCapability(session: *server.ActiveSessionState) ?*session_child_store.SessionChildCapability {
    return session.sink.childCapability() catch null;
}

/// With `FX_TEST_ACP_COMMIT_FAIL=<n>`, the first n turn commits of a saved
/// session in the process fail as a full disk fails them
/// (`tests/e2e/acp.test.ts`, "ACP continueRecovery whose save fails keeps the
/// stopped turn for the next prompt"). Only tests set it, so the libfx
/// artifacts leave it out.
var test_commit_failures = std.atomic.Value(u32).init(0);

fn testCommitFails() bool {
    if (comptime host_target.is_wasm or @import("build_options").libfx) return false;
    const raw = io_mod.getenv("FX_TEST_ACP_COMMIT_FAIL") orelse return false;
    const limit = std.fmt.parseInt(u32, raw, 10) catch return false;
    return test_commit_failures.fetchAdd(1, .seq_cst) < limit;
}

/// `hand_back_alloc`, set when the running turn ends, owns its queued
/// steering, which is handed back first.
fn persistAcpHistoryTurn(
    alloc: Allocator,
    session: *server.ActiveSessionState,
    turn: HistoryTurn,
    current_prompt_input: ?*ParsedPromptInput,
    hand_back_alloc: ?Allocator,
) !void {
    // The repository as the turn left it, captured before the write lock.
    // An earlier turn committed as the next prompt starts still holds its
    // own token: the next turn's starts later (D98).
    if (comptime turn_capture.supported) {
        if (workspaceCaptureContext(session)) |context| _ = session.turn_capture.end(context, &session.session_write_mutex);
    }
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    var prepared = try session.session_rt.prepareHistoryEntry(alloc, turn);
    var prepared_owned = true;
    defer if (prepared_owned) types.freeHistoryTurn(alloc, prepared);
    // The running turn's own end hands back its unplaced libfx steers;
    // ending an earlier turn for a new prompt does not.
    if (session.sink.keeps(.input_placement)) {
        if (hand_back_alloc) |backing| try handBackUnplacedSteersLocked(alloc, backing, session);
    }
    var capture_token: ?session_adapter.Session.CaptureTurn = null;
    if (session.sink.keeps(.turns)) {
        if (testCommitFails()) return error.NoSpaceLeft;
        try session.sink.prepareTurn(&prepared);
        capture_token = session.turn_capture.token();
        const committed = if (capture_token) |token|
            session.sink.commitTurnWithCaptures(prepared, session.session_rt.languageSnapshot(), token)
        else
            session.sink.commitTurn(prepared, session.session_rt.languageSnapshot());
        committed catch |err| {
            // A failed write may still have reached the store: keep its images.
            if (session.sink.writeMayHaveLanded(err)) if (current_prompt_input) |input| input.retainImageSnapshots();
            return err;
        };
    }
    session.turn_capture.committed(capture_token);
    session.session_rt.commitPreparedHistoryEntry(alloc, prepared);
    prepared_owned = false;
    if (current_prompt_input) |prompt_input| prompt_input.retainImageSnapshots();
    // A turn that only memory, a journal, or a snapshot store keeps stays
    // within its image window.
    try keepImageWindow(alloc, session);
    // A wasm host's snapshot store saves the whole session again, with the turn.
    if (session.sink.keeps(.whole_session)) try sessions.commitWasmSessionLocked(session);
}

/// Keeps a libfx session within its image window once a turn enters its
/// history (owned by `alloc`): its images are the newest, and older ones past
/// the window give up their bytes. A turn that fails before it is recorded
/// drops nothing, so a reopen keeps the same images.
fn keepImageWindow(alloc: Allocator, session: *server.ActiveSessionState) Allocator.Error!void {
    try session.sink.historyWindowMoved(alloc, session.session_rt.agent.history.items);
}

fn commitContextCompaction(
    raw_ctx: *anyopaque,
    summary: types.CompactedSummaryHistoryTurn,
    active_prefix: ?types.AssistantHistoryTurn,
    retained_from: ?types.ContextHistoryCut,
) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*value| value else return error.SessionPersistenceUnavailable;
    session.session_write_mutex.lockUncancelable(io_mod.getIo());
    defer session.session_write_mutex.unlock(io_mod.getIo());
    const prepared = try session_runtime.prepareCompactedHistory(ctx.alloc, session.session_rt.agent.history.items, summary, retained_from orelse .{ .turns = history_range.rawHistoryTurnCount(session.session_rt.agent.history.items) });
    var prepared_owned = true;
    defer if (prepared_owned) types.freeHistoryTurnSlice(ctx.alloc, prepared);
    // The session log keeps the summary and the cut, and a journal the
    // history the compaction leaves.
    if (session.sink.keeps(.turns)) {
        session.sink.commitCompaction(summary, active_prefix != null, retained_from, prepared) catch |err| {
            if (session.sink.writeMayHaveLanded(err) and active_prefix != null) {
                if (ctx.current_prompt_input) |input| input.retainImageSnapshots();
            }
            return err;
        };
        if (active_prefix != null) {
            if (ctx.current_prompt_input) |input| input.retainImageSnapshots();
        }
    }
    // A wasm host's snapshot store saves the whole session again, with the
    // history the compaction leaves.
    if (session.sink.keeps(.whole_session)) {
        try session.sink.wholeSessionCompacted(&session.session_rt, prepared, sessions.liveSession(session));
        if (active_prefix != null) {
            if (ctx.current_prompt_input) |input| input.retainImageSnapshots();
        }
    }
    session.session_rt.commitCompactedHistory(ctx.alloc, prepared);
    prepared_owned = false;
}

/// Whether the host asked the running turn to stop at its next safe point: a
/// web host through its import, since the web core reads no ACP message while a
/// prompt runs, and a native host through `libfx/yield`.
fn hostAskedToYield(session: *const server.ActiveSessionState) bool {
    if (comptime host_target.is_wasm) return js_host_steering.yieldRequested();
    return session.yield_requested.load(.seq_cst);
}

/// Stores grants on the active ACP session without persisting them.
fn retainAcpGrant(raw_ctx: *anyopaque, tool_name: []const u8, target_path: []const u8, shell_epoch: u64) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    ctx.state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    defer ctx.state.subagent_authority_mutex.unlock(io_mod.getIo());
    const session = if (ctx.state.active_session) |*active| active else return;
    try session.retainGrant(ctx.alloc, tool_name, target_path, shell_epoch);
}

fn pushEvent(raw_ctx: *anyopaque, event: worker_runtime.WorkerEvent) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    switch (event) {
        .clear_route_recovery_status => try ctx.clearModelRecoveryStatus(),
        // A libfx steer cuts a streaming reply short, as in the fx CLI, but
        // waits once the model streams a tool call's arguments.
        .turn_phase_update => |update| if (ctx.state.cfg.minimalKernel()) {
            server.noteSteeringPhase(ctx.state, update.step_id, switch (update.phase) {
                .working, .thinking, .generating => .reply,
                .running, .waiting_for_subagent => .tools,
            });
        },
        else => {},
    }
    worker_runtime.freeWorkerEvent(std.heap.c_allocator, event);
}

fn pushRouteRecoveryStatus(
    raw_ctx: *anyopaque,
    status: types.RouteRecoveryStatus,
) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    if (status.kind == .content_filter) ctx.content_filter_blocked = true;
    try ctx.sendModelRecoveryStatus(status);
}

fn pushText(raw_ctx: *anyopaque, emission: agent_runtime.TextEmission) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const text, const message_id = switch (emission) {
        .assistant_started => {
            ctx.message_kind = null;
            return;
        },
        .assistant_source => |text| .{ text, ctx.assistantMessageId() },
        // Every reply ends with an answer break. A client reads each reply
        // as its own message, which `.assistant_started` begins, so the break
        // adds nothing here. After a tool with no row in the middle of a
        // reply, the text after it brings its own paragraph break.
        .assistant_rendered, .answer_break => return,
        // A notice still takes the operational message, so the reply after
        // it starts a new one (`tests/tla/acp/AcpNotices.tla` AssistantSplit).
        .assistant_restarted, .operational, .turn_failure, .saved_reply => |text| .{ text, ctx.operationalMessageId() },
    };
    if (text.len == 0) return;
    // fx's own text about the turn is a notice for a client that shows them,
    // and a paragraph of its own for one that does not. Why a turn failed and
    // the reply fx saves stay in the conversation: ACP v1 says an agent must
    // not rely on a notice to report a fatal error, and session/load replays
    // what fx saved (`tests/tla/acp/AcpNotices.tla` OperationalAsNotice,
    // FailureReportIsMessage, ConversationStaysMessages).
    // Display only: a failed send (a closed client or no memory) drops this text, but must not end the turn, which still answers session/prompt with its stop reason.
    const notice = switch (emission) {
        .assistant_restarted, .operational => true,
        else => false,
    };
    if (notice and ctx.state.client_notices) return ctx.sendNotice(.info, text) catch |err| {
        debug_trace.logf("acp", "dropped {s} notice for ACP: bytes={d}: {s}", .{ @tagName(emission), text.len, @errorName(err) });
    };
    const sent = if (notice)
        ctx.sendNoticeAsText(message_id, text)
    else switch (emission) {
        .saved_reply, .turn_failure => ctx.sendOwnText(message_id, text),
        else => ctx.sendAgentText(message_id, text),
    };
    sent catch |err| {
        debug_trace.logf("acp", "dropped {s} text for ACP: bytes={d}: {s}", .{ @tagName(emission), text.len, @errorName(err) });
    };
}

fn pushReasoningDelta(raw_ctx: *anyopaque, delta: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const text = acp_types.ChunkText.of(delta) orelse return;
    var update: std.Io.Writer.Allocating = .init(ctx.alloc);
    defer update.deinit();
    try acp_types.writeAgentThoughtChunk(&update.writer, text);
    try ctx.sendUpdate(update.written());
}

fn pushToolLifecycle(raw_ctx: *anyopaque, event: types.ToolLifecycleEvent) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    switch (event) {
        .provisional => |provisional| {
            // A tool call the model announced is no reply a steer cuts short.
            if (ctx.state.cfg.minimalKernel()) server.noteSteeringToolsPhase(ctx.state);
            const tool_name = provisional.tool_name orelse return;
            if (!tool_presentation.isProviderSearchAlias(tool_name)) return;
            var arena_state = std.heap.ArenaAllocator.init(ctx.alloc);
            defer arena_state.deinit();
            _ = try ctx.sendToolCallPending(arena_state.allocator(), .{
                .id = provisional.id.call_id,
                .name = tool_name,
                .arguments_json = "{}",
                .provenance = .provider_executed,
            });
        },
        .authoritative_started => |started| {
            if (ctx.state.cfg.minimalKernel()) server.noteSteeringTool(ctx.state, started.id.call_id, true);
            var arena_state = std.heap.ArenaAllocator.init(ctx.alloc);
            defer arena_state.deinit();
            _ = try ctx.sendToolCallPending(arena_state.allocator(), .{
                .id = started.id.call_id,
                .name = started.tool_name,
                .arguments_json = started.arguments_json orelse "{}",
                .resolved_display_target = started.resolved_display_target,
            });
        },
        .terminal => |terminal| {
            if (ctx.state.cfg.minimalKernel()) server.noteSteeringTool(ctx.state, terminal.id.call_id, false);
            // fork(byok): the lifecycle's final title replaces an exec card's.
            if (ctx.execCardId(terminal.id.call_id)) |stable_id| {
                try ctx.sendToolCallTerminalPresentation(stable_id, terminal.outcome);
            }
            try ctx.sendProviderTerminal(terminal.id.call_id, terminal.outcome, terminal.result);
        },
        .turn_finished => try ctx.flushToolTerminals(),
        .progress => {},
    }
}

fn pushSystemNotice(raw_ctx: *anyopaque, text: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const message_id = ctx.operationalMessageId();
    // No system notice says why a turn ended. The text of a turn that ends on
    // an error goes through pushTurnFailureNotice, and the one system notice
    // that comes with a turn's end, the provider length limit warning, sits
    // beside the reply and the max_output_tokens stop reason, so a client
    // that ignores it loses nothing (`tests/tla/acp/AcpNotices.tla`
    // NoTurnEndingNotice).
    // Display only: a failed send (a closed client or no memory) drops this text, but must not end the turn, which still answers session/prompt with its stop reason.
    if (ctx.state.client_notices) return ctx.sendNotice(.warning, text) catch |err| {
        debug_trace.logf("acp", "dropped system notice for ACP: bytes={d}: {s}", .{ text.len, @errorName(err) });
    };
    ctx.sendNoticeAsText(message_id, text) catch |err| {
        debug_trace.logf("acp", "dropped system notice for ACP: bytes={d}: {s}", .{ text.len, @errorName(err) });
    };
}

/// The text that ends a turn on an error, such as a provider's error event or
/// a reply in the wrong language. The prompt then answers with a JSON-RPC
/// error, so this text is the only reason the turn ended, and ACP v1 says an
/// agent must not rely on a notice for that. It stays an agent message for
/// every client (`tests/tla/acp/AcpNotices.tla` NoTurnEndingNotice).
fn pushTurnFailureNotice(raw_ctx: *anyopaque, text: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    // A failed send (a closed client or no memory) must not end the turn early: the prompt still answers with its error.
    ctx.sendOwnText(ctx.operationalMessageId(), text) catch |err| {
        debug_trace.logf("acp", "dropped turn failure text for ACP: bytes={d}: {s}", .{ text.len, @errorName(err) });
    };
}

/// Shows the startup notes once per process, on the first session that starts, each as a warning or an info notice.
/// A client without `session.notices` gets none: agent text outside a turn would show as a stray message.
pub fn sendStartupNotes(state: *server.ServerState, session_id: []const u8) void {
    if (comptime host_target.is_wasm) return;
    const notes = state.startup_notes.items;
    if (notes.len == 0) return;
    defer state.clearStartupNotes();
    if (!state.client_notices) {
        debug_trace.logf("acp", "kept startup notes off ACP: client has no notices: count={d}", .{notes.len});
        return;
    }
    var ctx: AcpContext = .{ .alloc = state.alloc, .state = state, .session_id = session_id };
    for (notes) |note| {
        ctx.sendNotice(if (note.warning) .warning else .info, note.text) catch |err| {
            debug_trace.logf("acp", "dropped startup note for ACP: bytes={d}: {s}", .{ note.text.len, @errorName(err) });
        };
    }
}

/// Sends a notice of the session store's, such as that converting a v1
/// session is slow or that the subagent host left out a subagent it can't
/// read. It can hold text from the session's files, so it is made
/// terminal-safe. A client that shows notices gets an ACP v1 Session Notice,
/// and another gets agent text only while an open replays the session's
/// history: as with the startup notes, agent text outside a turn would show
/// as a stray message. The model never reads it.
pub fn sendStoreNotice(state: *server.ServerState, session_id: []const u8, text: []const u8, replays_history: bool) void {
    if (!state.client_notices and !replays_history) {
        debug_trace.logf("acp", "kept a store notice off ACP: client has no notices and the open replays no history: bytes={d}", .{text.len});
        return;
    }
    const safe = text_utils.dupeTerminalSafeText(state.alloc, text) catch {
        debug_trace.logf("acp", "dropped a store notice for ACP: bytes={d}: OutOfMemory", .{text.len});
        return;
    };
    defer state.alloc.free(safe);
    var ctx: AcpContext = .{ .alloc = state.alloc, .state = state, .session_id = session_id };
    const sent = if (state.client_notices) ctx.sendNotice(.info, safe) else sent: {
        var message_id: acp_types.MessageIdBuffer = undefined;
        break :sent ctx.sendNoticeAsText(acp_types.generateMessageId(&message_id), safe);
    };
    sent catch |err| debug_trace.logf("acp", "dropped a store notice for ACP: bytes={d}: {s}", .{ text.len, @errorName(err) });
}

/// Sends the store notices that the subagent host held while the session
/// opened (`sendStoreNotice`), then frees them.
pub fn sendHeldStoreNotices(state: *server.ServerState, session_id: []const u8, replays_history: bool) void {
    defer state.clearStoreNotices();
    for (state.store_notices.items) |text| sendStoreNotice(state, session_id, text, replays_history);
}

/// ACP sends a notice as plain text, so the topic is not shown. A session
/// notice, such as the served-model notice, reaches libfx too
/// (`tests/tla/acp/AcpNotices.tla` LibfxOtherwisePlain).
fn pushSessionNotice(raw_ctx: *anyopaque, _: []const u8, text: []const u8) !void {
    return pushInfoNotice(raw_ctx, text);
}

fn pushContextNotice(raw_ctx: *anyopaque, text: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    // libfx never shows what fx put in the model's context, so its kernel
    // sends none: its text stays the model's text and the notices it shows,
    // with no line break for a notice it would hide
    // (`tests/tla/acp/AcpNotices.tla` LibfxShowsNoContext).
    if (ctx.state.cfg.minimalKernel()) {
        debug_trace.logf("acp", "kept context notice off libfx: bytes={d}", .{text.len});
        return;
    }
    return pushInfoNotice(raw_ctx, text);
}

/// A context or session notice, once each per live session.
fn pushInfoNotice(raw_ctx: *anyopaque, text: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const session = if (ctx.state.active_session) |*active| active else return;
    if (!try session.session_rt.claimContextNotice(ctx.alloc, text)) return;
    // ACP v1 Session Notices where the client shows them;
    // otherwise a message, as ACP allows.
    if (ctx.state.client_notices) return ctx.sendNotice(.info, text) catch |err| {
        debug_trace.logf("acp", "dropped info notice for ACP: bytes={d}: {s}", .{ text.len, @errorName(err) });
    };
    try pushSystemNotice(raw_ctx, text);
}

fn pushDiffBlock(raw_ctx: *anyopaque, payload: agent_runtime.DiffEntryPayload) !void {
    defer diff_mod.freeDiffEntryPayload(std.heap.c_allocator, payload);
    // A diff is conversation content for every client, never a notice.
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const message_id = ctx.operationalMessageId();
    if (payload.preview.len == 0) return;
    // Display only: a failed send (a closed client or no memory) drops this text, but must not end the turn, which still answers session/prompt with its stop reason.
    ctx.sendOwnText(message_id, payload.preview) catch |err| {
        debug_trace.logf("acp", "dropped diff preview for ACP: bytes={d}: {s}", .{ payload.preview.len, @errorName(err) });
    };
}

fn pushCommandOutputComplete(raw_ctx: *anyopaque, lifecycle_id: ?types.ToolLifecycleId) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const id = lifecycle_id orelse return;
    try ctx.finishCommandOutput(id.call_id);
}

fn pushHttpError(raw_ctx: *anyopaque, status: std.http.Status, detail: []const u8, credential_source: ?types.CredentialSource) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    var buf: [1024]u8 = undefined;
    const auth_failure = auth_runtime.FailureSnapshot.fromHttp(status, credential_source);
    const owned_message = if (auth_failure) |failure|
        try failure.renderText(ctx.alloc)
    else
        null;
    defer if (owned_message) |message| ctx.alloc.free(message);
    const msg = owned_message orelse if (detail.len > 0)
        std.mem.print(&buf, "HTTP {d}: {s}", .{ @backingInt(status), detail }) catch "HTTP error"
    else
        std.mem.print(&buf, "HTTP {d}", .{@backingInt(status)}) catch "HTTP error";
    // The failure that ends the turn stays an agent message even for a
    // client that shows notices: a failed turn returns only its stop reason,
    // and ACP v1 says an agent must not rely on a notice to report a fatal
    // error (`tests/tla/acp/AcpNotices.tla` FailureReportIsMessage).
    ctx.sendOwnText(ctx.operationalMessageId(), msg) catch |err| {
        debug_trace.logf("acp", "dropped HTTP error text for ACP: bytes={d}: {s}", .{ msg.len, @errorName(err) });
    };
}

fn formatToolExecutionError(_: *anyopaque, arena: Allocator, tool_name: []const u8, err: anyerror) ![]const u8 {
    return tool_result_errors.formatToolExecutionErrorJson(arena, tool_name, err);
}

fn onCommandOutputChunk(raw_ctx: *anyopaque, lifecycle_id: ?types.ToolLifecycleId, stream: command_output_content.Stream, chunk: []const u8) !void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const id = lifecycle_id orelse return;
    if (ctx.execCardId(id.call_id)) |stable_id| return ctx.appendCommandOutput(stable_id, stream, chunk);
    try ctx.sendCommandOutput(id.call_id, stream, chunk);
}

/// fork(byok): the drain tick of a Unified Exec command
/// (`unified_exec.Manager.OutputDrained`): sends its card's new output when
/// it is due. Runs on the thread that waits for the command.
fn onCommandOutputDrained(raw_ctx: *anyopaque, lifecycle_id: ?types.ToolLifecycleId) void {
    const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
    const id = lifecycle_id orelse return;
    ctx.refreshCommandOutputPreview(id.call_id, io_mod.monotonicMillis(io_mod.getIo())) catch |err| {
        debug_trace.logf("acp", "exec card output update failed err={s}", .{@errorName(err)});
    };
}

pub const mapToolKind = tool_call_presentation.mapToolKind;

fn isUnifiedExecToolName(name: []const u8) bool {
    return std.mem.eql(u8, name, "exec_command") or std.mem.eql(u8, name, "write_stdin");
}

const acpToolName = tool_call_presentation.acpToolName;

const describeToolTitle = tool_call_presentation.describeToolTitle;

fn providerTerminalStatus(outcome: types.ToolOutcomeKind) ?acp_types.ToolCallStatus {
    return switch (outcome) {
        .completed => .completed,
        .denied, .cancelled, .failed => .failed,
        .deferred => null,
    };
}

test "ACP subagent titles and terminal descriptions share request projection" {
    const alloc = std.testing.allocator;
    const call: ToolCall = .{ .id = "review", .name = "subagent", .arguments_json = "{\"request\":{\"action\":\"message\",\"agent\":\"reviewer\",\"message\":\"Check replay\"}}" };
    const title = try describeToolTitle(builtin_tools.registry, alloc, call);
    defer alloc.free(title);
    try std.testing.expectEqualStrings("reviewer · Check replay", title);
    const completed = (try tool_presentation.formatSubagentPlainAction(alloc, call, .completed)).?;
    defer alloc.free(completed);
    try std.testing.expectEqualStrings("sent to reviewer · Check replay", completed);
    const interrupted = (try tool_presentation.formatSubagentPlainAction(alloc, call, .{ .stopped = "Interrupted" })).?;
    defer alloc.free(interrupted);
    try std.testing.expectEqualStrings("reviewer interrupted · Check replay", interrupted);
}

test "a native resume keeps a saved record that sends at once and drops one that would wait for the user" {
    // A request a crash cut off, then the resume of it that crashed too. Both
    // send at once: the host counts crashes, and the guard stops the turn.
    var first: recovery_rules.State = .{};
    const sending = recovery_rules.step(&first, .{ .start = .{} }, 1_000).save.?;
    var second: recovery_rules.State = .{};
    const resumed_once = recovery_rules.step(&second, .{ .start = .{ .resume_from = sending } }, 2_000).save.?;
    // A request that waited for its user to fix the account.
    var third: recovery_rules.State = .{};
    _ = recovery_rules.step(&third, .{ .start = .{} }, 1_000);
    const waiting = recovery_rules.step(&third, .{ .failed = .{ .kind = .quota } }, 1_500).save.?;

    try std.testing.expectEqual(sending, resumeRecord(sending, false).?);
    try std.testing.expectEqual(sending, resumeRecord(sending, true).?);
    try std.testing.expectEqual(resumed_once, resumeRecord(resumed_once, false).?);
    try std.testing.expect(resumeRecord(waiting, false) == null);
    try std.testing.expect(resumeRecord(null, false) == null);
}

/// Keeps a test's frames off stdout, which the test runner reads as its protocol.
fn discardFrameForTest(_: ?*anyopaque, _: []const u8) anyerror!void {}

test "a libfx steer cuts short a step that is Working, Thinking, or Generating, and waits for one that runs tools" {
    const cases = [_]struct { types.TurnPhase, bool }{
        .{ .working, true },
        .{ .thinking, true },
        .{ .generating, true },
        .{ .running, false },
        .{ .waiting_for_subagent, false },
    };
    for (cases) |case| {
        errdefer std.debug.print("failed phase: {s}\n", .{@tagName(case[0])});
        var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena_state.deinit();
        const alloc = arena_state.allocator();
        var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
        defer state.deinit();
        state.writer = jsonrpc.Writer.initCallback(null, discardFrameForTest);
        state.cfg.minimal_kernel = true;
        const session = &state.active_session.?;
        session.steering.open(alloc);
        try session.steering.enqueue(alloc, "use tabs");
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        try pushEvent(@ptrCast(&ctx), .{ .turn_phase_update = .{ .turn_id = 1, .step_id = 1, .phase = case[0] } });
        try std.testing.expectEqual(case[1], session.cancel_flag.load(.seq_cst));
    }
}

test "FXC-2586: pendingToolCallId reports call_unknown when the card write fails" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, failEveryFrame);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    const call: ToolCall = .{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" };
    try std.testing.expectEqualStrings("call_unknown", try pendingToolCallId(&ctx, alloc, call));
}

test "FXC-2586: ResumeRerun passes OutOfMemory up when its card cannot be announced" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, discardFrameForTest);
    // A host tool lets the rerun reach its card. The flag is already set, so
    // the host call stops before it allocates or waits for the client.
    var host_tool = builtin_tools.registry.lookup("read_file").?.*;
    state.host_tools.tools = (&host_tool)[0..1];
    defer state.host_tools.tools = &.{};
    var cancelled = std.atomic.Value(bool).init(true);
    const call: ToolCall = .{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" };

    // Each allocation in turn fails, once. A card that swallows out of memory
    // shows up as a rerun that returns without error after the induced failure.
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var backing = std.heap.ArenaAllocator.init(testing_allocator.no_resize);
        defer backing.deinit();
        var once: testing_allocator.OneShotFailure = .{ .child = backing.allocator(), .fail_index = fail_index };
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        defer ctx.deinitPublishedToolCalls();
        const rerun: ResumeRerun = .{
            .ctx = &ctx,
            .cancel_flag = &cancelled,
            .max_result_bytes = 1024,
            .call_ids = &.{call.id},
        };
        if (rerun.run(once.allocator(), call)) |_| {
            if (once.induced) {
                const swallowed: anyerror = error.SwallowedOutOfMemory;
                try std.testing.expectEqual(@as(anyerror, error.OutOfMemory), swallowed);
            }
            break;
        } else |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "FXC-2427: recordToolCallFailed passes OutOfMemory up when its card cannot be announced" {
    var backing = std.heap.ArenaAllocator.init(testing_allocator.no_resize);
    defer backing.deinit();
    var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = 0 });
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, discardFrameForTest);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    const call: ToolCall = .{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" };
    try std.testing.expectError(error.OutOfMemory, recordToolCallFailed(&ctx, failing.allocator(), call, "failed", null, null));
}

test "FXC-2427: recordToolCallRejected passes OutOfMemory up when its card cannot be announced" {
    var backing = std.heap.ArenaAllocator.init(testing_allocator.no_resize);
    defer backing.deinit();
    var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = 0 });
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, discardFrameForTest);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    const call: ToolCall = .{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" };
    try std.testing.expectError(error.OutOfMemory, recordToolCallRejected(&ctx, failing.allocator(), call, "refused", null, null));
}

test "FXC-2427: executeToolCall passes OutOfMemory up when its card cannot be announced" {
    var backing = std.heap.ArenaAllocator.init(testing_allocator.no_resize);
    defer backing.deinit();
    var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = 0 });
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, discardFrameForTest);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    const call: ToolCall = .{ .id = "call_1", .name = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" };
    try std.testing.expectError(error.OutOfMemory, executeToolCall(&ctx, .{
        .call = call,
        .call_allocator = failing.allocator(),
        .result_allocator = alloc,
        .authority = .ordinary,
        .permission_mode = .yolo,
        .session_grants = &.{},
        .live_authority = null,
        .advertised_dynamic_tool_names = &.{},
        .agent_settings = .{ .max_tool_result_bytes = 64 * 1024 },
    }));
}

test "mapToolKind maps common tools" {
    try std.testing.expectEqual(acp_types.ToolCallKind.read, mapToolKind("read_file"));
    try std.testing.expectEqual(acp_types.ToolCallKind.edit, mapToolKind("write_file"));
    try std.testing.expectEqual(acp_types.ToolCallKind.edit, mapToolKind("edit_file"));
    try std.testing.expectEqual(acp_types.ToolCallKind.search, mapToolKind("grep_files"));
    try std.testing.expectEqual(acp_types.ToolCallKind.fetch, mapToolKind("web_fetch"));
    try std.testing.expectEqual(acp_types.ToolCallKind.search, mapToolKind("exa_search"));
    try std.testing.expectEqual(acp_types.ToolCallKind.execute, mapToolKind("run_command"));
    try std.testing.expectEqual(acp_types.ToolCallKind.other, mapToolKind("unknown_tool"));
}

test "ACP ends a turn stopped at the crash-loop guard with the notice and its code" {
    const outcome = try promptExecutionFailure(error.CrashLoop);
    switch (outcome) {
        .rpc_error => |rpc_error| {
            try std.testing.expectEqual(ErrorCode.crash_loop, rpc_error.code);
            try std.testing.expectEqualStrings(recovery_rules.crash_loop_notice, rpc_error.message);
            try std.testing.expectEqualStrings("crash_loop", rpc_error.data.?.code);
            try std.testing.expect(rpc_error.data.?.model == null);
            try std.testing.expect(rpc_error.data.?.capability == null);
        },
        .stop_reason => return error.UnexpectedStopReason,
    }
}

test "ACP ends a turn whose compaction could not confirm its save by telling the client to reopen the session" {
    const outcome = try promptExecutionFailure(error.SessionPersistenceUncertain);
    switch (outcome) {
        .rpc_error => |rpc_error| {
            try std.testing.expectEqual(ErrorCode.internal_error, rpc_error.code);
            try std.testing.expectEqualStrings("Compaction could not confirm saved context. Reopen the session before retrying.", rpc_error.message);
        },
        .stop_reason => return error.UnexpectedStopReason,
    }
}

test "ACP maps selected-model image capability failures to one stable error" {
    const failures = [_]anyerror{
        error.ModelImageCapabilityUnavailable,
        error.SubscriptionNativeImageUnavailable,
    };
    for (failures) |failure| {
        const outcome = try promptExecutionFailure(failure);
        switch (outcome) {
            .rpc_error => |rpc_error| {
                try std.testing.expectEqual(ErrorCode.invalid_params, rpc_error.code);
                try std.testing.expectEqualStrings(
                    "Image prompts are unavailable for the selected model",
                    rpc_error.message,
                );
            },
            .stop_reason => return error.UnexpectedStopReason,
        }
    }
    try std.testing.expectError(error.OutOfMemory, promptExecutionFailure(error.OutOfMemory));
}

test "provider terminal status maps only terminal outcomes" {
    try std.testing.expectEqual(acp_types.ToolCallStatus.completed, providerTerminalStatus(.completed).?);
    try std.testing.expectEqual(acp_types.ToolCallStatus.failed, providerTerminalStatus(.failed).?);
    try std.testing.expectEqual(acp_types.ToolCallStatus.failed, providerTerminalStatus(.denied).?);
    try std.testing.expectEqual(acp_types.ToolCallStatus.failed, providerTerminalStatus(.cancelled).?);
    try std.testing.expect(providerTerminalStatus(.deferred) == null);
}

test "parsePromptInput extracts text blocks" {
    const alloc = std.testing.allocator;
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"Hello world\"}]}";
    var result = try parsePromptInput(alloc, params);
    defer result.deinit(alloc);
    try std.testing.expectEqualStrings("Hello world", result.text);
}

test "parsePromptInput handles multiple text blocks" {
    const alloc = std.testing.allocator;
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"Hello\"},{\"type\":\"text\",\"text\":\"World\"}]}";
    var result = try parsePromptInput(alloc, params);
    defer result.deinit(alloc);
    try std.testing.expectEqualStrings("Hello\nWorld", result.text);
}

test "parsePromptInput returns empty for missing prompt" {
    const alloc = std.testing.allocator;
    var result = try parsePromptInput(alloc, "{\"sessionId\":\"s1\"}");
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 0), result.text.len);
}

test "parsePromptInput handles empty prompt array" {
    const alloc = std.testing.allocator;
    var result = try parsePromptInput(alloc, "{\"sessionId\":\"s1\",\"prompt\":[]}");
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 0), result.text.len);
}

test "parsePromptInput accepts explicit recovery continuation metadata" {
    const alloc = std.testing.allocator;
    const params =
        "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true}}}";
    var result = try parsePromptInput(alloc, params);
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 0), result.text.len);
    try std.testing.expect(result.continue_recovery);
    try std.testing.expect(!result.fresh_output);
    try std.testing.expectEqual(@as(usize, 0), result.rerun_call_ids.len);
}

test "parsePromptInput reads whether a resume's host holds the turn's earlier output" {
    const alloc = std.testing.allocator;
    const params =
        "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true,\"freshOutput\":true}}}";
    var result = try parsePromptInput(alloc, params);
    defer result.deinit(alloc);
    try std.testing.expect(result.continue_recovery);
    try std.testing.expect(result.fresh_output);
}

test "parsePromptInput reads whether the host stopped a resumed turn itself, as a close" {
    const alloc = std.testing.allocator;
    const params =
        "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true,\"hostStopped\":true}}}";
    var stopped = try parsePromptInput(alloc, params);
    defer stopped.deinit(alloc);
    try std.testing.expect(stopped.continue_recovery);
    try std.testing.expect(stopped.host_stopped);
    var plain = try parsePromptInput(alloc, "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true}}}");
    defer plain.deinit(alloc);
    try std.testing.expect(!plain.host_stopped);
}

test "parsePromptInput reads a resume that ends its turn as cancelled, only on a resume" {
    const alloc = std.testing.allocator;
    var cancelled = try parsePromptInput(alloc, "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true,\"cancelled\":true}}}");
    defer cancelled.deinit(alloc);
    try std.testing.expect(cancelled.continue_recovery);
    try std.testing.expect(cancelled.resume_cancelled);
    var plain = try parsePromptInput(alloc, "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true}}}");
    defer plain.deinit(alloc);
    try std.testing.expect(!plain.resume_cancelled);
    // A new prompt is never a cancelled resume.
    var fresh = try parsePromptInput(alloc, "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"hi\"}],\"_meta\":{\"fx\":{\"cancelled\":true}}}");
    defer fresh.deinit(alloc);
    try std.testing.expect(!fresh.continue_recovery);
    try std.testing.expect(!fresh.resume_cancelled);
}

test "parsePromptInput keeps the call ids a resume runs again and drops the rest" {
    const alloc = std.testing.allocator;
    const params =
        "{\"sessionId\":\"s1\",\"prompt\":[],\"_meta\":{\"fx\":{\"continueRecovery\":true,\"rerun\":[\"call-1\",7,\"\",\"call-2\"]}}}";
    var result = try parsePromptInput(alloc, params);
    defer result.deinit(alloc);
    try std.testing.expect(result.continue_recovery);
    try std.testing.expectEqual(@as(usize, 2), result.rerun_call_ids.len);
    try std.testing.expectEqualStrings("call-1", result.rerun_call_ids[0]);
    try std.testing.expectEqualStrings("call-2", result.rerun_call_ids[1]);
}

test "parsePromptInput accepts image blocks as owned pending images" {
    const alloc = std.testing.allocator;
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"Only text\"},{\"type\":\"image\",\"data\":\"aGVsbG8=\",\"mimeType\":\"image/png\"}]}";
    var parsed = try parsePromptInputWithFirstImageId(alloc, params, 7, null);
    defer parsed.deinit(alloc);

    try std.testing.expectEqualStrings("Only text\n[Image #7]", parsed.text);
    try std.testing.expectEqual(@as(usize, 1), parsed.pending_images.len);
    try std.testing.expectEqual(@as(usize, 7), parsed.pending_images[0].id);
    try std.testing.expectEqualStrings("hello", parsed.pending_images[0].bytes);
    try std.testing.expectEqualStrings("image/png", parsed.pending_images[0].media_type);
}

test "captureImagesInline retains validated bytes on the attachment" {
    const alloc = std.testing.allocator;
    const png_b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR42mNkAAAAAgAB4iG8MwAAAABJRU5ErkJggg==";
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"describe\"},{\"type\":\"image\",\"data\":\"" ++ png_b64 ++ "\",\"mimeType\":\"image/png\"}]}";
    var parsed = try parsePromptInputWithFirstImageId(alloc, params, 4, null);
    defer parsed.deinit(alloc);

    try parsed.captureImagesInline(alloc);
    try std.testing.expectEqual(@as(usize, 1), parsed.images.len);
    const image = parsed.images[0];
    try std.testing.expectEqual(@as(usize, 4), image.id);
    try std.testing.expectEqualStrings("image/png", image.media_type);
    try std.testing.expect(image.inline_data != null);
    try std.testing.expect(image.snapshot_path == null);
    var verified = try image_attachments.loadVerifiedSnapshot(alloc, image, .{});
    defer verified.deinit(alloc);
    const expected = try alloc.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(png_b64));
    defer alloc.free(expected);
    try std.base64.standard.Decoder.decode(expected, png_b64);
    try std.testing.expectEqualStrings(expected, verified.bytes);

    parsed.retainImageSnapshots();
}

test "captureImagesInline rejects a declared media type that contradicts the bytes" {
    const alloc = std.testing.allocator;
    const png_b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR42mNkAAAAAgAB4iG8MwAAAABJRU5ErkJggg==";
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"data\":\"" ++ png_b64 ++ "\",\"mimeType\":\"image/jpeg\"}]}";
    var parsed = try parsePromptInput(alloc, params);
    defer parsed.deinit(alloc);
    try std.testing.expectError(error.ImageSnapshotMediaTypeMismatch, parsed.captureImagesInline(alloc));
    try std.testing.expectEqual(@as(usize, 0), parsed.images.len);
}

test "prompt image decoding uses only decoded storage" {
    var storage: [5]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    const alloc = fixed.allocator();
    const decoded = try decodePromptImageData(alloc, .{ .string = "aGVsbG8=" });
    defer alloc.free(decoded);
    try std.testing.expectEqualStrings("hello", decoded);
}

test "prompt image decoding requires canonical standard base64" {
    const alloc = std.testing.allocator;
    const cases = [_]struct { encoded: []const u8, bytes: []const u8 }{
        .{ .encoded = "Zg==", .bytes = "f" },
        .{ .encoded = "Zm8=", .bytes = "fo" },
        .{ .encoded = "Zm9v", .bytes = "foo" },
        .{ .encoded = "/w==", .bytes = "\xff" },
        .{ .encoded = "//8=", .bytes = "\xff\xff" },
    };
    for (cases) |case| {
        const decoded = try decodePromptImageData(alloc, .{ .string = case.encoded });
        defer alloc.free(decoded);
        try std.testing.expectEqualSlices(u8, case.bytes, decoded);
    }
    for ([_][]const u8{ "", "Zh==", "Zm9=", "///=", "Zg", "Zg=", "Zg===", "Zm9v=", "Zg==\n", "Zg== ", " Zg==", "Z g=", "AA=A", "__8=" }) |encoded| {
        try std.testing.expectError(error.InvalidPromptImage, decodePromptImageData(alloc, .{ .string = encoded }));
    }
}

test "parsePromptInput rejects malformed base64 image data" {
    const alloc = std.testing.allocator;
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"data\":\"not-base64\",\"mimeType\":\"image/png\"}]}";
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInput(alloc, params));
}

test "parsePromptInput rejects empty image data" {
    const alloc = std.testing.allocator;
    const params = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"data\":\"\",\"mimeType\":\"image/png\"}]}";
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInput(alloc, params));
}

const TestAttachmentStore = struct {
    id: host_attachments.Id,
    bytes: ?[]const u8,
    too_large: bool = false,
    taken: usize = 0,

    fn store(self: *TestAttachmentStore) host_attachments.Store {
        return .{ .context = self, .take_fn = take, .put_fn = put };
    }

    fn take(
        raw: ?*anyopaque,
        alloc: Allocator,
        id: host_attachments.Id,
        max_bytes: usize,
    ) host_attachments.TakeError![]u8 {
        const self: *TestAttachmentStore = @ptrCast(@alignCast(raw.?));
        if (id != self.id) return error.AttachmentUnavailable;
        const bytes = self.bytes orelse return error.AttachmentUnavailable;
        self.bytes = null;
        self.taken += 1;
        if (self.too_large or bytes.len > max_bytes) return error.AttachmentTooLarge;
        return alloc.dupe(u8, bytes);
    }

    fn put(_: ?*anyopaque, _: []const u8) host_attachments.PutError!host_attachments.Id {
        return error.AttachmentStoreFull;
    }
};

test "parsePromptInput takes raw image bytes from a host attachment" {
    const alloc = std.testing.allocator;
    const cases = [_][]const u8{
        "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"look\"},{\"type\":\"image\",\"mimeType\":\"image/png\",\"_meta\":{\"fx\":{\"attachment\":3}}}]}",
        "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"look\"},{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:raw\",\"_meta\":{\"fx\":{\"attachment\":3}}}]}",
    };
    for (cases, 0..) |params, index| {
        var attachments = TestAttachmentStore{ .id = 3, .bytes = "\x89PNG\r\n\x1a\nraw" };
        var parsed = try parsePromptInputWithFirstImageId(alloc, params, 2, attachments.store());
        defer parsed.deinit(alloc);

        try std.testing.expectEqualStrings("look\n[Image #2]", parsed.text);
        try std.testing.expectEqual(@as(usize, 1), parsed.pending_images.len);
        try std.testing.expectEqual(@as(usize, 2), parsed.pending_images[0].id);
        try std.testing.expectEqualStrings("\x89PNG\r\n\x1a\nraw", parsed.pending_images[0].bytes);
        try std.testing.expectEqualStrings("image/png", parsed.pending_images[0].media_type);
        if (index == 0) {
            try std.testing.expect(parsed.pending_images[0].source_ref == null);
        } else {
            try std.testing.expectEqualStrings("host:raw", parsed.pending_images[0].source_ref.?);
        }
        try std.testing.expectEqual(@as(usize, 1), attachments.taken);
    }
}

test "parsePromptInput rejects unusable image attachment references" {
    const alloc = std.testing.allocator;
    const reference = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:original\",\"_meta\":{\"fx\":{\"attachment\":3}}}]}";

    // Standard ACP hosts have no attachment store.
    try std.testing.expectError(error.UnsupportedPromptImage, parsePromptInput(alloc, reference));

    var missing = TestAttachmentStore{ .id = 4, .bytes = "x" };
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInputWithFirstImageId(alloc, reference, 1, missing.store()));

    var empty = TestAttachmentStore{ .id = 3, .bytes = "" };
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInputWithFirstImageId(alloc, reference, 1, empty.store()));

    var oversized = TestAttachmentStore{ .id = 3, .bytes = "x", .too_large = true };
    try std.testing.expectError(error.ImageTooLarge, parsePromptInputWithFirstImageId(alloc, reference, 1, oversized.store()));

    const zero_id = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"_meta\":{\"fx\":{\"attachment\":0}}}]}";
    var unused = TestAttachmentStore{ .id = 0, .bytes = "x" };
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInputWithFirstImageId(alloc, zero_id, 1, unused.store()));
    try std.testing.expectEqual(@as(usize, 0), unused.taken);

    const ambiguous = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"host:original\",\"data\":\"aGVsbG8=\",\"_meta\":{\"fx\":{\"attachment\":3}}}]}";
    var stored = TestAttachmentStore{ .id = 3, .bytes = "x" };
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInputWithFirstImageId(alloc, ambiguous, 1, stored.store()));
    try std.testing.expectEqual(@as(usize, 0), stored.taken);

    const invalid_ref = "{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"image\",\"mimeType\":\"image/png\",\"sourceRef\":\"bad\\nref\",\"_meta\":{\"fx\":{\"attachment\":3}}}]}";
    try std.testing.expectError(error.InvalidPromptImage, parsePromptInputWithFirstImageId(alloc, invalid_ref, 1, stored.store()));
    try std.testing.expectEqual(@as(usize, 0), stored.taken);
}

test "parsePromptInput preserves resource text and accepts only local absolute file targets" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "Fx Project/src");
    var file = try tmp.dir.createFile(std.testing.io, "Fx Project/src/main.zig", .{});
    file.close(std.testing.io);
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const expected_path = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "Fx Project/src/main.zig");
    defer alloc.free(expected_path);
    const local_uri = try alloc.print("file://{s}/Fx%20Project/src/main.zig", .{root});
    defer alloc.free(local_uri);
    const remote_uri = "https://example.test/reference.txt";
    const params = try alloc.print(
        "{{\"sessionId\":\"s1\",\"prompt\":[" ++
            "{{\"type\":\"resource\",\"resource\":{{\"uri\":\"{s}\",\"text\":\"local body\"}}}}," ++
            "{{\"type\":\"resource\",\"resource\":{{\"uri\":\"{s}\",\"text\":\"remote body\"}}}}]}}",
        .{ local_uri, remote_uri },
    );
    defer alloc.free(params);

    var parsed = try parsePromptInput(alloc, params);
    defer parsed.deinit(alloc);

    const expected_text = try alloc.print(
        "File: {s}\nlocal body\nFile: {s}\nremote body",
        .{ local_uri, remote_uri },
    );
    defer alloc.free(expected_text);
    try std.testing.expectEqualStrings(
        expected_text,
        parsed.text,
    );
    try std.testing.expectEqual(@as(usize, 1), parsed.targets.len);
    try std.testing.expectEqual(context_contract.TargetKind.file, parsed.targets[0].kind);
    try std.testing.expectEqualStrings(expected_path, parsed.targets[0].path);
    try std.testing.expectEqual(@as(usize, 1), parsed.omissions.len);
    try std.testing.expectEqualStrings(remote_uri, parsed.omissions[0].source);
    try std.testing.expectEqual(context_contract.OmissionReason.unsafe_target, parsed.omissions[0].reason);
}

test "parsePromptInput rejects unsafe file URI targeting without losing embedded text" {
    const alloc = std.testing.allocator;
    const uris = [_][]const u8{
        "file://remote.example/tmp/file.txt",
        "file:relative.txt",
        "file:///tmp/../secret.txt",
        "file:///tmp/%00secret.txt",
        "file:///tmp/file.txt?revision=1",
        "file:///tmp/file.txt#fragment",
    };

    for (uris) |uri| {
        const params = try alloc.print(
            "{{\"sessionId\":\"s1\",\"prompt\":[{{\"type\":\"resource\",\"resource\":{{\"uri\":\"{s}\",\"text\":\"embedded text\"}}}}]}}",
            .{uri},
        );
        defer alloc.free(params);

        var parsed = try parsePromptInput(alloc, params);
        defer parsed.deinit(alloc);

        try std.testing.expect(std.mem.endsWith(u8, parsed.text, "embedded text"));
        try std.testing.expectEqual(@as(usize, 0), parsed.targets.len);
        try std.testing.expectEqual(@as(usize, 1), parsed.omissions.len);
        try std.testing.expectEqualStrings(uri, parsed.omissions[0].source);
        try std.testing.expectEqual(context_contract.OmissionReason.unsafe_target, parsed.omissions[0].reason);
    }
}

test "parsePromptInput bounds remote resource omissions with a stable summary" {
    const alloc = std.testing.allocator;
    var params: std.Io.Writer.Allocating = .init(alloc);
    defer params.deinit();
    try params.writer.writeAll("{\"sessionId\":\"s1\",\"prompt\":[{\"type\":\"text\",\"text\":\"hello\"}");
    for (0..128) |index| {
        try params.writer.print(
            ",{{\"type\":\"resource\",\"resource\":{{\"uri\":\"https://example.test/resource/{d}\"}}}}",
            .{index},
        );
    }
    try params.writer.writeAll("]}");

    var parsed = try parsePromptInput(alloc, params.written());
    defer parsed.deinit(alloc);

    try std.testing.expectEqual(context_contract.Limits.project_omission_records, parsed.omissions.len);
    try std.testing.expectEqualStrings("https://example.test/resource/0", parsed.omissions[0].source);
    try std.testing.expect(std.mem.find(u8, parsed.omissions[parsed.omissions.len - 1].source, "/31") != null);
    const summary = parsed.omission_summary orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 96), summary.omitted_count);
    try std.testing.expectEqual(@as(usize, 96), summary.reason_counts[@backingInt(context_contract.OmissionReason.unsafe_target)]);
    const zero_digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = @splat(0);
    try std.testing.expect(!std.mem.eql(u8, &summary.digest, &zero_digest));
}

test "localFileTargetPath canonicalizes a local symlink target" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var file = try tmp.dir.createFile(std.testing.io, "real.txt", .{});
    file.close(std.testing.io);
    try createSymlinkOrSkip(tmp.dir, "real.txt", "alias.txt");

    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const alias_path = try std.Io.Dir.path.join(alloc, &.{ root, "alias.txt" });
    defer alloc.free(alias_path);
    const expected = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "real.txt");
    defer alloc.free(expected);
    const uri = try alloc.print("file://{s}", .{alias_path});
    defer alloc.free(uri);

    const actual = (try localFileTargetPath(alloc, uri)) orelse
        return error.TestExpectedEqual;
    defer alloc.free(actual);
    try std.testing.expectEqualStrings(expected, actual);
}

test "parsePromptInput releases partial resource state across allocation failures" {
    const backing = testing_allocator.no_resize;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var file = try tmp.dir.createFile(std.testing.io, "local.txt", .{});
    file.close(std.testing.io);
    const local_path = try io_mod.dirRealpathAlloc(backing, tmp.dir, "local.txt");
    defer backing.free(local_path);
    const params = try backing.print(
        "{{\"sessionId\":\"s1\",\"prompt\":[" ++
            "{{\"type\":\"resource\",\"resource\":{{\"uri\":\"file://{s}\",\"text\":\"local body\"}}}}," ++
            "{{\"type\":\"resource\",\"resource\":{{\"uri\":\"https://example.test/reference.txt\",\"text\":\"remote body\"}}}}]}}",
        .{local_path},
    );
    defer backing.free(params);

    var probe = std.testing.FailingAllocator.init(backing, .{});
    var parsed = try parsePromptInput(probe.allocator(), params);
    parsed.deinit(probe.allocator());
    try std.testing.expectEqual(probe.allocated_bytes, probe.freed_bytes);

    for (0..probe.alloc_index) |fail_index| {
        var failing = std.testing.FailingAllocator.init(backing, .{ .fail_index = fail_index });
        if (parsePromptInput(failing.allocator(), params)) |input| {
            var owned = input;
            owned.deinit(failing.allocator());
        } else |err| switch (err) {
            error.OutOfMemory => {},
            else => return err,
        }
        try std.testing.expect(failing.has_induced_failure);
        try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
    }
}

test "mapToolKind maps surviving tools" {
    try std.testing.expectEqual(acp_types.ToolCallKind.read, mapToolKind("glob_files"));
    try std.testing.expectEqual(acp_types.ToolCallKind.other, mapToolKind("skill"));
    try std.testing.expectEqual(acp_types.ToolCallKind.other, mapToolKind("install_skill"));
}

test "ACP permission arguments nested 257 levels deep are refused, not written" {
    const alloc = std.testing.allocator;
    const text = try alloc.alloc(u8, 2 * 257);
    defer alloc.free(text);
    @memset(text[0..257], '[');
    @memset(text[257..], ']');
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try std.testing.expectError(error.InvalidToolArgumentsJson, writeValidatedToolArguments(alloc, &out.writer, text));
}

test "ACP permission arguments are validated and reserialized before emission" {
    const alloc = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();

    try writeValidatedToolArguments(alloc, &out.writer, " { \"path\" : \"README.md\" } ");
    try std.testing.expectEqualStrings("{\"path\":\"README.md\"}", out.written());

    var malformed: std.Io.Writer.Allocating = .init(alloc);
    defer malformed.deinit();
    try std.testing.expectError(
        error.InvalidToolArgumentsJson,
        writeValidatedToolArguments(alloc, &malformed.writer, "{\"path\":}"),
    );
    try std.testing.expectEqual(@as(usize, 0), malformed.written().len);
}

test "FXC-2206: ACP permission arguments return OutOfMemory when the parse runs out of memory, and bad JSON stays invalid" {
    var once: testing_allocator.OneShotFailure = .{ .child = testing_allocator.no_resize, .fail_index = 0 };
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expectError(
        error.OutOfMemory,
        writeValidatedToolArguments(once.allocator(), &out.writer, "{\"path\":\"README.md\"}"),
    );
    try std.testing.expect(once.induced);
    try std.testing.expectError(
        error.InvalidToolArgumentsJson,
        writeValidatedToolArguments(std.testing.allocator, &out.writer, "{\"path\":}"),
    );
}

test "acp exposes web_search progress updates" {
    const alloc = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();

    try writeWebSearchProgressUpdate(alloc, &out.writer, "call_search", .{ .results_received = .{
        .query = "current news",
        .result_count = 4,
    } });

    try std.testing.expect(std.mem.find(u8, out.written(), "\"toolCallId\":\"call_search\"") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "\"status\":\"in_progress\"") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "Found 4 results for current news") != null);
    try std.testing.expectEqual(acp_types.ToolCallKind.search, mapToolKind("web_search"));
}

test "ACP tool notifications preserve UTF-8 for clipped and unsafe output" {
    const alloc = std.testing.allocator;
    var model_output: [202]u8 = undefined;
    @memset(model_output[0..199], 'x');
    model_output[199] = 0xc3;
    model_output[200] = 0xa9;
    model_output[201] = 'z';

    const preview = toolUpdateContentText(.{
        .status = .failure,
        .model_output = model_output[0..],
    });
    try std.testing.expectEqual(@as(usize, 199), preview.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(preview));

    const unsafe_preview = toolUpdateContentText(.{
        .status = .success,
        .model_output = "command output: \xff",
    });
    try std.testing.expectEqualStrings(
        "binary or non-utf8 tool output omitted",
        unsafe_preview,
    );
    try std.testing.expect(std.unicode.utf8ValidateSlice(unsafe_preview));

    for ([_][]const u8{ preview, unsafe_preview }, 0..) |content, index| {
        var update: std.Io.Writer.Allocating = .init(alloc);
        defer update.deinit();
        try acp_types.writeToolCallUpdate(
            &update.writer,
            if (index == 0) "call_clipped" else "call_unsafe",
            if (index == 0) .failed else .completed,
            content,
        );

        var params: std.Io.Writer.Allocating = .init(alloc);
        defer params.deinit();
        try acp_types.writeSessionUpdate(
            &params.writer,
            "session_1",
            update.written(),
        );

        var notification: std.Io.Writer.Allocating = .init(alloc);
        defer notification.deinit();
        try notification.writer.writeAll(
            "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":",
        );
        try notification.writer.writeAll(params.written());
        try notification.writer.writeByte('}');

        try std.testing.expect(std.unicode.utf8ValidateSlice(notification.written()));
        var parsed = try std.json.parseFromSlice(
            std.json.Value,
            alloc,
            notification.written(),
            .{},
        );
        defer parsed.deinit();
    }
}

const ProgressCapture = struct {
    alloc: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn write(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        const self: *ProgressCapture = @ptrCast(@alignCast(raw.?));
        try self.out.appendSlice(self.alloc, bytes);
    }

    /// The text `call_id` got, in order. Checks that every frame is valid UTF-8
    /// and that no in_progress frame follows the call's final update.
    fn progressText(self: *const ProgressCapture, call_id: []const u8) ![]u8 {
        var text: std.ArrayList(u8) = .empty;
        errdefer text.deinit(self.alloc);
        var finished = false;
        var frames = std.mem.splitScalar(u8, self.out.items, '\n');
        while (frames.next()) |frame| {
            if (frame.len == 0) continue;
            try std.testing.expect(std.unicode.utf8ValidateSlice(frame));
            const parsed = try std.json.parseFromSlice(std.json.Value, self.alloc, frame, .{});
            defer parsed.deinit();
            const update = parsed.value.object.get("params").?.object.get("update").?.object;
            if (!std.mem.eql(u8, update.get("toolCallId").?.string, call_id)) continue;
            try std.testing.expect(!finished);
            // An omitted status is command output that arrived after its card
            // completed (#2154): it stays in the text. An explicit status is a
            // progress frame only while it reads in_progress.
            if (update.get("status")) |status| {
                try std.testing.expect(!finished);
                if (!std.mem.eql(u8, status.string, "in_progress")) {
                    finished = true;
                    continue;
                }
            }
            for (update.get("content").?.array.items) |item| {
                try text.appendSlice(self.alloc, item.object.get("content").?.object.get("text").?.string);
            }
        }
        try std.testing.expect(finished);
        return text.toOwnedSlice(self.alloc);
    }
};

test "ACP command progress joins characters split per call and stream and escapes the rest" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();

    const first: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_first" };
    const second: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_second" };
    try onCommandOutputChunk(&ctx, second, .stdout, "go ");
    try onCommandOutputChunk(&ctx, first, .stdout, "a\xd0");
    try onCommandOutputChunk(&ctx, second, .stdout, "\xe2\x82");
    try onCommandOutputChunk(&ctx, first, .stderr, "\xf0\x90");
    try onCommandOutputChunk(&ctx, first, .stdout, "\xafb");
    try onCommandOutputChunk(&ctx, second, .stdout, "\xac");
    try onCommandOutputChunk(&ctx, first, .stderr, "\x90\x80");
    try onCommandOutputChunk(&ctx, first, .stdout, "\xff\xd0");
    try std.testing.expectEqual(@as(usize, 1), ctx.command_output_tails.items.len);
    try pushCommandOutputComplete(&ctx, first);
    try ctx.sendToolCallError(first.call_id, "failed");
    try onCommandOutputChunk(&ctx, second, .stdout, "\xf0\x90");
    try ctx.sendToolCallCompletedWithCommandResult(second.call_id, "completed", null);
    try std.testing.expectEqual(@as(usize, 0), ctx.command_output_tails.items.len);

    const first_text = try capture.progressText(first.call_id);
    defer alloc.free(first_text);
    try std.testing.expectEqualStrings("a\xd0\xafb\xf0\x90\x90\x80\\xff\\xd0", first_text);
    const second_text = try capture.progressText(second.call_id);
    defer alloc.free(second_text);
    try std.testing.expectEqualStrings("go \xe2\x82\xac\\xf0\\x90", second_text);
}

test "ACP command output from a worker thread keeps its own lock beside the turn's cards" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();

    const rounds = 200;
    // A command that outlived its yield keeps printing from its worker
    // thread, splitting characters on both streams.
    const Worker = struct {
        fn run(context: *AcpContext) !void {
            const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_worker" };
            for (0..rounds) |_| {
                try onCommandOutputChunk(context, id, .stdout, "\xd0");
                try onCommandOutputChunk(context, id, .stderr, "\xf0\x9f\x98");
                try onCommandOutputChunk(context, id, .stdout, "\xaf\n");
                try onCommandOutputChunk(context, id, .stderr, "\x80");
            }
        }
    };
    // fx installs its process Io before it starts any thread; a test sets up
    // its fallback Io on first use, so do that before the worker starts.
    _ = io_mod.getIo();
    const worker = try io_mod.spawn(.{}, Worker.run, .{&ctx});
    // Meanwhile the turn goes on: other calls print, finish, and get cards.
    for (0..rounds) |index| {
        var buffer: [32]u8 = undefined;
        const call_id = try std.mem.print(&buffer, "call_main_{d}", .{index});
        try onCommandOutputChunk(&ctx, .{ .turn_id = 1, .call_id = call_id }, .stdout, "\xe2\x82");
        try ctx.sendToolCallCompletedWithCommandResult(call_id, "done", null);
        // Fork (byok) change: the worker's output looks its call up in this
        // map (`execCardId`), so the map changes under its lock, as
        // production code changes it.
        ctx.published_tool_calls_mutex.lockUncancelable(io_mod.getIo());
        defer ctx.published_tool_calls_mutex.unlock(io_mod.getIo());
        try ctx.published_tool_calls.ensureUnusedCapacity(alloc, 1);
        ctx.published_tool_calls.putAssumeCapacity(try alloc.dupe(u8, call_id), .{ .card = .finished, .state = .published });
    }
    worker.join();
    try ctx.sendToolCallCompletedWithCommandResult("call_worker", "done", null);
    try std.testing.expectEqual(@as(usize, 0), ctx.command_output_tails.items.len);

    const worker_text = try capture.progressText("call_worker");
    defer alloc.free(worker_text);
    try std.testing.expectEqualStrings(text_utils.repeat("\xd0\xaf\n\xf0\x9f\x98\x80", rounds), worker_text);
    const main_text = try capture.progressText("call_main_7");
    defer alloc.free(main_text);
    try std.testing.expectEqualStrings("\\xe2\\x82", main_text);
}

/// Records the frames the JSON-RPC writer sends, for the notice tests.
const NoticeCapture = struct {
    bytes: std.ArrayList(u8) = .empty,

    fn write(raw: ?*anyopaque, frame: []const u8) anyerror!void {
        const self: *NoticeCapture = @ptrCast(@alignCast(raw.?));
        try self.bytes.appendSlice(std.testing.allocator, frame);
    }
};

test "a store notice is a Session Notice where the client shows them, agent text only while an open replays history, and shows control bytes as text" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: NoticeCapture = .{};
    defer capture.bytes.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, NoticeCapture.write);
    // A subagent id from the session's log, with escape bytes in it.
    const text = "fx left out subagent reviewer (x\x1b[2J\x1b]0;pwned\x07y).";
    // Each control byte shown as text, its backslash escaped in the JSON.
    const shown = "fx left out subagent reviewer (x\\\\x1b[2J\\\\x1b]0;pwned\\\\x07y).";
    for ([_]bool{ true, false }, [_][]const u8{ "\"sessionUpdate\":\"notice\"", "\"sessionUpdate\":\"agent_message_chunk\"" }) |notices, kind| {
        state.client_notices = notices;
        capture.bytes.clearRetainingCapacity();
        sendStoreNotice(&state, "session_1", text, true);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, capture.bytes.items, "session/update"));
        try std.testing.expect(std.mem.find(u8, capture.bytes.items, kind) != null);
        try std.testing.expect(std.mem.find(u8, capture.bytes.items, shown) != null);
        try std.testing.expect(std.mem.find(u8, capture.bytes.items, "\\u001b") == null);
        try std.testing.expect(std.mem.find(u8, capture.bytes.items, "\\u0007") == null);
    }
    // With no history replayed, a client that shows notices still gets one,
    // and any other gets none.
    state.client_notices = true;
    capture.bytes.clearRetainingCapacity();
    sendStoreNotice(&state, "session_1", text, false);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, capture.bytes.items, "\"sessionUpdate\":\"notice\""));
    state.client_notices = false;
    capture.bytes.clearRetainingCapacity();
    sendStoreNotice(&state, "session_1", text, false);
    try std.testing.expectEqual(@as(usize, 0), capture.bytes.items.len);
    // Held notices are sent once, then freed.
    try state.store_notices.append(alloc, try alloc.dupe(u8, text));
    sendHeldStoreNotices(&state, "session_1", true);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, capture.bytes.items, "session/update"));
    try std.testing.expectEqual(@as(usize, 0), state.store_notices.items.len);
}

test "every held store notice is sent once, in order, each as its own message, then freed" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: NoticeCapture = .{};
    defer capture.bytes.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, NoticeCapture.write);
    state.client_notices = false;
    const texts = [_][]const u8{ "fx left out subagent reviewer.", "fx left out subagent tester." };
    for (texts) |text| try state.store_notices.append(alloc, try alloc.dupe(u8, text));
    sendHeldStoreNotices(&state, "session_1", true);
    const frames = capture.bytes.items;
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, frames, "session/update"));
    const first = std.mem.find(u8, frames, texts[0]) orelse return error.TestUnexpectedResult;
    const second = std.mem.find(u8, frames, texts[1]) orelse return error.TestUnexpectedResult;
    try std.testing.expect(first < second);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, frames, texts[0]));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, frames, texts[1]));
    // Each notice is a message of its own, not a second part of the first.
    const key = "\"messageId\":\"";
    const first_id_at = (std.mem.find(u8, frames, key) orelse return error.TestUnexpectedResult) + key.len;
    const second_id_at = (std.mem.findPos(u8, frames, first_id_at, key) orelse return error.TestUnexpectedResult) + key.len;
    const first_id = frames[first_id_at..][0 .. std.mem.findScalar(u8, frames[first_id_at..], '"') orelse return error.TestUnexpectedResult];
    const second_id = frames[second_id_at..][0 .. std.mem.findScalar(u8, frames[second_id_at..], '"') orelse return error.TestUnexpectedResult];
    try std.testing.expect(!std.mem.eql(u8, first_id, second_id));
    try std.testing.expectEqual(@as(usize, 0), state.store_notices.items.len);
}

test "no sender sends an empty agent chunk: live text, a notice, or reasoning" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: NoticeCapture = .{};
    defer capture.bytes.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, NoticeCapture.write);
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    try ctx.sendAgentText(ctx.assistantMessageId(), "");
    try ctx.sendNoticeAsText(ctx.operationalMessageId(), "");
    try pushReasoningDelta(@ptrCast(&ctx), "");
    try std.testing.expectEqual(@as(usize, 0), capture.bytes.items.len);

    try pushReasoningDelta(@ptrCast(&ctx), "thinking");
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, capture.bytes.items, "\"sessionUpdate\":\"agent_thought_chunk\""));
}

/// Fails unless each of `parts` appears in `frames` once, in this order.
fn expectInOrder(frames: []const u8, parts: []const []const u8) !void {
    var from: usize = 0;
    for (parts) |part| {
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, frames, part));
        const at = std.mem.findPos(u8, frames, from, part) orelse return error.TestUnexpectedResult;
        from = at + part.len;
    }
}

test "every startup note is sent once, in order, with its severity, then cleared" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: NoticeCapture = .{};
    defer capture.bytes.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, NoticeCapture.write);
    const notes = [_]server.StartupNote{
        .{ .text = @constCast("Profile settings.json has an unknown key"), .warning = true },
        .{ .text = @constCast("Loaded 2 skills"), .warning = false },
    };

    // A client with no notices gets none, and the notes are cleared.
    state.client_notices = false;
    for (notes) |note| try state.startup_notes.append(state.alloc, .{ .text = try state.alloc.dupe(u8, note.text), .warning = note.warning });
    sendStartupNotes(&state, "session_1");
    try std.testing.expectEqual(@as(usize, 0), capture.bytes.items.len);
    try std.testing.expectEqual(@as(usize, 0), state.startup_notes.items.len);

    state.client_notices = true;
    for (notes) |note| try state.startup_notes.append(state.alloc, .{ .text = try state.alloc.dupe(u8, note.text), .warning = note.warning });
    sendStartupNotes(&state, "session_1");
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, capture.bytes.items, "\"sessionUpdate\":\"notice\""));
    try expectInOrder(capture.bytes.items, &.{
        "\"severity\":\"warning\",\"title\":\"Profile settings.json has an unknown key\"",
        "\"severity\":\"info\",\"title\":\"Loaded 2 skills\"",
    });
    try std.testing.expectEqual(@as(usize, 0), state.startup_notes.items.len);
}

/// Joins the agent text an ACP client gets, as a client that ignores message
/// ids does, and counts the notices and the empty chunks, for the notice
/// paragraph test.
const AgentTextCapture = struct {
    text: std.ArrayList(u8) = .empty,
    notices: usize = 0,
    empty_chunks: usize = 0,

    fn write(raw: ?*anyopaque, frame: []const u8) anyerror!void {
        const self: *AgentTextCapture = @ptrCast(@alignCast(raw.?));
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, frame, .{});
        defer parsed.deinit();
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        const kind = update.get("sessionUpdate").?.string;
        if (std.mem.eql(u8, kind, "notice")) self.notices += 1;
        if (!std.mem.eql(u8, kind, "agent_message_chunk")) return;
        const text = update.get("content").?.object.get("text").?.string;
        if (text.len == 0) self.empty_chunks += 1;
        try self.text.appendSlice(std.testing.allocator, text);
    }
};

test "fx's notice that a client without notices reads as text is its own paragraph" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: AgentTextCapture = .{};
    defer capture.text.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    const notice = recovery_rules.crash_loop_notice;
    const Case = struct { before: []const u8, after: []const u8, joined: []const u8 };
    const cases = [_]Case{
        // The text a resumed turn's earlier run wrote, then the crash-loop
        // guard's notice (`sdk/tests/test-journal.mjs`).
        .{ .before = "answer to remember plums", .after = "", .joined = "answer to remember plums\n\n" ++ notice },
        .{ .before = "a line\n", .after = "", .joined = "a line\n\n" ++ notice },
        .{ .before = "a paragraph\n\n", .after = "", .joined = "a paragraph\n\n" ++ notice },
        .{ .before = "a paragraph\r\n\r\n", .after = "", .joined = "a paragraph\r\n\r\n" ++ notice },
        .{ .before = "a line\r\n", .after = "", .joined = "a line\r\n\n" ++ notice },
        .{ .before = "", .after = "", .joined = notice },
        .{ .before = "", .after = "the reply", .joined = notice ++ "\n\nthe reply" },
    };
    state.client_notices = false;
    for (cases) |case| {
        capture.text.clearRetainingCapacity();
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        if (case.before.len > 0) try pushText(@ptrCast(&ctx), .{ .assistant_source = case.before });
        try pushSystemNotice(@ptrCast(&ctx), notice);
        if (case.after.len > 0) try pushText(@ptrCast(&ctx), .{ .assistant_source = case.after });
        try std.testing.expectEqualStrings(case.joined, capture.text.items);
    }
    try std.testing.expectEqual(@as(usize, 0), capture.notices);

    // A reply streams in chunks, and fx's operational text brings its own
    // line breaks: the agent loop sends a "\n" after a notice line, and one
    // before the notice that follows a cut reply. Either way a notice sits
    // one blank line from the text around it.
    const restarted = "\n\n↻ Restarted the answer\n\n";
    const ultrafast = "Ultrafast was requested, but Gateway did not confirm it was served; this response may have used a standard or lower tier.\n";
    const Step = union(enum) { reply: []const u8, system: []const u8, operational: []const u8, restarted: []const u8, saved: []const u8 };
    const Run = struct { steps: []const Step, joined: []const u8 };
    const runs = [_]Run{
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .reply = "\n" }, .{ .system = notice } }, .joined = "a line\n\n" ++ notice },
        .{ .steps = &.{ .{ .reply = "a line\r\n" }, .{ .reply = "\r\n" }, .{ .system = notice } }, .joined = "a line\r\n\r\n" ++ notice },
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .reply = "\r" }, .{ .system = notice } }, .joined = "a line\n\r\n" ++ notice },
        .{ .steps = &.{ .{ .system = notice }, .{ .reply = "\r\nthe reply" } }, .joined = notice ++ "\n\r\nthe reply" },
        .{ .steps = &.{ .{ .system = notice }, .{ .system = notice } }, .joined = notice ++ "\n\n" ++ notice },
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .reply = "\x1b[0m" }, .{ .system = notice }, .{ .reply = "\x1b[1m" }, .{ .reply = "the reply" } }, .joined = "a line\n\n" ++ notice ++ "\n\nthe reply" },
        .{ .steps = &.{ .{ .system = notice }, .{ .reply = "\nthe reply" } }, .joined = notice ++ "\n\nthe reply" },
        .{ .steps = &.{ .{ .reply = "ok" }, .{ .operational = ultrafast } }, .joined = "ok\n\n" ++ ultrafast },
        .{ .steps = &.{ .{ .reply = "cut reply" }, .{ .operational = "\n" }, .{ .operational = "Asking the model to continue." }, .{ .operational = "\n" }, .{ .reply = "continued reply" } }, .joined = "cut reply\n\nAsking the model to continue.\n\ncontinued reply" },
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .reply = "\n" }, .{ .operational = "\n" }, .{ .operational = "Asking the model to continue." }, .{ .operational = "\n" }, .{ .reply = "continued reply" } }, .joined = "a line\n\nAsking the model to continue.\n\ncontinued reply" },
        .{ .steps = &.{ .{ .operational = "Asking it to continue." }, .{ .operational = "\n" }, .{ .reply = "the reply" } }, .joined = "Asking it to continue.\n\nthe reply" },
        .{ .steps = &.{ .{ .operational = "\n" }, .{ .operational = "Asking it to continue." } }, .joined = "Asking it to continue." },
        .{ .steps = &.{ .{ .system = "a notice\n\n\n" }, .{ .reply = "the reply" } }, .joined = "a notice\n\nthe reply" },
        .{ .steps = &.{ .{ .reply = "partial reply" }, .{ .restarted = restarted }, .{ .reply = "restarted reply" } }, .joined = "partial reply\n\n↻ Restarted the answer\n\nrestarted reply" },
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .restarted = restarted } }, .joined = "a line\n\n↻ Restarted the answer\n\n" },
    };
    for (runs) |run| {
        capture.text.clearRetainingCapacity();
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        for (run.steps) |step| switch (step) {
            .reply => |text| try pushText(@ptrCast(&ctx), .{ .assistant_source = text }),
            .system => |text| try pushSystemNotice(@ptrCast(&ctx), text),
            .operational => |text| try pushText(@ptrCast(&ctx), .{ .operational = text }),
            .restarted => |text| try pushText(@ptrCast(&ctx), .{ .assistant_restarted = text }),
            .saved => unreachable,
        };
        try std.testing.expectEqualStrings(run.joined, capture.text.items);
    }
    try std.testing.expectEqual(@as(usize, 0), capture.notices);
    // A part that adds nothing, such as the "\n" before any text or an
    // escape sequence alone, sends no chunk at all.
    try std.testing.expectEqual(@as(usize, 0), capture.empty_chunks);

    // A client that shows notices gets the notice apart and the text as sent.
    state.client_notices = true;
    capture.text.clearRetainingCapacity();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    try pushText(@ptrCast(&ctx), .{ .assistant_source = "the answer" });
    try pushSystemNotice(@ptrCast(&ctx), notice);
    try pushText(@ptrCast(&ctx), .{ .assistant_source = " goes on" });
    try std.testing.expectEqualStrings("the answer goes on", capture.text.items);
    try std.testing.expectEqual(@as(usize, 1), capture.notices);

    // Why the turn stopped stays in the conversation, on a line of its own,
    // also when the line break before it went out with a notice.
    const stopped = "The reply reached the output limit before it was complete, so fx stopped the turn.";
    const own_runs = [_]Run{
        .{ .steps = &.{ .{ .reply = "The first half" }, .{ .operational = "\n" }, .{ .operational = ultrafast }, .{ .saved = stopped } }, .joined = "The first half\n" ++ stopped },
        .{ .steps = &.{ .{ .reply = "The first half" }, .{ .saved = "\n" }, .{ .saved = stopped } }, .joined = "The first half\n" ++ stopped },
        .{ .steps = &.{ .{ .reply = "a line\n" }, .{ .saved = stopped } }, .joined = "a line\n" ++ stopped },
        .{ .steps = &.{.{ .saved = stopped }}, .joined = stopped },
    };
    for (own_runs) |run| {
        capture.text.clearRetainingCapacity();
        var run_ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        for (run.steps) |step| switch (step) {
            .reply => |text| try pushText(@ptrCast(&run_ctx), .{ .assistant_source = text }),
            .operational => |text| try pushText(@ptrCast(&run_ctx), .{ .operational = text }),
            .saved => |text| try pushText(@ptrCast(&run_ctx), .{ .saved_reply = text }),
            .system, .restarted => unreachable,
        };
        try std.testing.expectEqualStrings(run.joined, capture.text.items);
    }
}

test "fx's failure text starts a line of its own after open agent text" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: AgentTextCapture = .{};
    defer capture.text.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    const Failure = enum { turn_failure_notice, http_error, content_filter };
    const Case = struct { failure: Failure, before: []const u8, failure_text: []const u8 };
    const cases = [_]Case{
        .{ .failure = .turn_failure_notice, .before = "The first half", .failure_text = "The model stopped." },
        .{ .failure = .http_error, .before = "The first half", .failure_text = "HTTP 500: boom" },
        .{ .failure = .content_filter, .before = "The first half", .failure_text = content_filter_refusal_text },
        .{ .failure = .turn_failure_notice, .before = "a line\n", .failure_text = "The model stopped." },
        .{ .failure = .http_error, .before = "", .failure_text = "HTTP 500: boom" },
    };
    for ([_]bool{ true, false }) |notices| {
        state.client_notices = notices;
        for (cases) |case| {
            errdefer std.debug.print("failed case: {s} after \"{s}\", notices: {}\n", .{ @tagName(case.failure), case.before, notices });
            capture.text.clearRetainingCapacity();
            var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
            if (case.before.len > 0) try pushText(@ptrCast(&ctx), .{ .assistant_source = case.before });
            switch (case.failure) {
                .turn_failure_notice => try pushTurnFailureNotice(@ptrCast(&ctx), case.failure_text),
                .http_error => try pushHttpError(@ptrCast(&ctx), .internal_server_error, "boom", null),
                .content_filter => ctx.refuseAfterContentFilter(),
            }
            const line_end = if (case.before.len > 0 and case.before[case.before.len - 1] != '\n') "\n" else "";
            const joined = try std.mem.concat(alloc, u8, &.{ case.before, line_end, case.failure_text });
            defer alloc.free(joined);
            try std.testing.expectEqualStrings(joined, capture.text.items);
        }
    }
}

test "fx's own text after open agent text adds no second break, sends nothing when empty, and keeps a notice's paragraph" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: AgentTextCapture = .{};
    defer capture.text.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    const Step = union(enum) { reply: []const u8, notice: []const u8, failure: []const u8, http_error, diff: []const u8 };
    const Run = struct { name: []const u8, notices: bool, steps: []const Step, joined: []const u8 };
    const runs = [_]Run{
        .{ .name = "failure text that starts its own line", .notices = true, .steps = &.{ .{ .reply = "The first half" }, .{ .failure = "\nThe model stopped." } }, .joined = "The first half\nThe model stopped." },
        .{ .name = "empty failure text", .notices = true, .steps = &.{ .{ .reply = "The first half" }, .{ .failure = "" } }, .joined = "The first half" },
        .{ .name = "failure text after a notice shown as text", .notices = false, .steps = &.{ .{ .reply = "The first half" }, .{ .notice = "a notice" }, .http_error }, .joined = "The first half\n\na notice\n\nHTTP 500: boom" },
        .{ .name = "a diff after open text", .notices = true, .steps = &.{ .{ .reply = "The first half" }, .{ .diff = "  │ + added line" } }, .joined = "The first half\n  │ + added line" },
        .{ .name = "a diff after text that ended its line", .notices = true, .steps = &.{ .{ .reply = "a line\n" }, .{ .diff = "  │ + added line" } }, .joined = "a line\n  │ + added line" },
    };
    for (runs) |run| {
        errdefer std.debug.print("failed case: {s}\n", .{run.name});
        state.client_notices = run.notices;
        capture.text.clearRetainingCapacity();
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        for (run.steps) |step| switch (step) {
            .reply => |text| try pushText(@ptrCast(&ctx), .{ .assistant_source = text }),
            .notice => |text| try pushSystemNotice(@ptrCast(&ctx), text),
            .failure => |text| try pushTurnFailureNotice(@ptrCast(&ctx), text),
            .http_error => try pushHttpError(@ptrCast(&ctx), .internal_server_error, "boom", null),
            // pushDiffBlock owns the payload and frees it with c_allocator.
            .diff => |text| try pushDiffBlock(@ptrCast(&ctx), .{ .preview = try std.heap.c_allocator.dupe(u8, text) }),
        };
        try std.testing.expectEqualStrings(run.joined, capture.text.items);
    }
}

test "a text part that fails to send leaves how the text ends as it was" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: AgentTextCapture = .{};
    defer capture.text.deinit(alloc);
    const Closed = struct {
        fn write(_: ?*anyopaque, _: []const u8) anyerror!void {
            return error.BrokenPipe;
        }
    };
    state.client_notices = false;
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    try pushText(@ptrCast(&ctx), .{ .assistant_source = "a line" });
    state.writer = jsonrpc.Writer.initCallback(null, Closed.write);
    try std.testing.expectError(error.BrokenPipe, ctx.sendNoticeAsText(ctx.operationalMessageId(), "a notice"));
    try std.testing.expectEqual(AgentTextEnd.open_line, ctx.text_end);
    try std.testing.expect(!ctx.after_notice);
    // The next part reads the text as the client has it.
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    try ctx.sendNoticeAsText(ctx.operationalMessageId(), "a notice");
    try pushText(@ptrCast(&ctx), .{ .assistant_source = "the reply" });
    try std.testing.expectEqualStrings("a line\n\na notice\n\nthe reply", capture.text.items);
}

test "libfx gets no context notice, and its text has no line break for one, but it gets a session notice" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: AgentTextCapture = .{};
    defer capture.text.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, AgentTextCapture.write);
    state.client_notices = false;
    const notice = "[context] Tool description for \"x\" was shortened";
    for ([_]bool{ true, false }) |libfx| {
        state.cfg.minimal_kernel = libfx;
        capture.text.clearRetainingCapacity();
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        try pushText(@ptrCast(&ctx), .{ .assistant_source = "a line" });
        try pushContextNotice(@ptrCast(&ctx), notice);
        try pushText(@ptrCast(&ctx), .{ .assistant_source = " goes on" });
        // An ACP client without notices still reads the notice as text.
        try std.testing.expectEqualStrings(if (libfx) "a line goes on" else "a line\n\n" ++ notice ++ "\n\n goes on", capture.text.items);
    }
    try std.testing.expectEqual(@as(usize, 0), capture.notices);

    // A session notice is no context notice: libfx shows it as text, as
    // before (`noteServedModel` in the agent loop).
    state.cfg.minimal_kernel = true;
    capture.text.clearRetainingCapacity();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const served = "requested model \"local-model\", but the server answered with \"llama3\"";
    try pushText(@ptrCast(&ctx), .{ .assistant_source = "hello there" });
    try pushSessionNotice(@ptrCast(&ctx), "model", served);
    try std.testing.expectEqualStrings("hello there\n\n" ++ served, capture.text.items);
}

test "a failed ACP send of turn text, a diff, or a system notice is traced on the acp topic" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const trace_path = try std.Io.Dir.path.join(alloc, &.{ root, "acp-trace.log" });
    defer alloc.free(trace_path);
    debug_trace.resetForTest();
    defer debug_trace.resetForTest();
    try debug_trace.configureForTestWithScopes(alloc, trace_path, "acp");

    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = jsonrpc.Writer.initCallback(null, failEveryFrame);
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };

    // Every push still returns: a dropped display write must not end the turn.
    state.client_notices = false;
    try pushText(@ptrCast(&ctx), .{ .assistant_source = "reply" });
    try pushText(@ptrCast(&ctx), .{ .saved_reply = "Done." });
    try pushSystemNotice(@ptrCast(&ctx), "plain warning");
    state.client_notices = true;
    try pushText(@ptrCast(&ctx), .{ .operational = "Asking it to continue." });
    try pushSystemNotice(@ptrCast(&ctx), "warning");
    // pushDiffBlock owns the payload and frees it with c_allocator.
    try pushDiffBlock(@ptrCast(&ctx), .{ .preview = try std.heap.c_allocator.dupe(u8, "+ added line") });
    try pushHttpError(@ptrCast(&ctx), .internal_server_error, "boom", null);
    debug_trace.shutdown();

    var trace_file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), trace_path, .{});
    defer trace_file.close(io_mod.getIo());
    const trace = try io_mod.readFileToEnd(alloc, &trace_file, 64 * 1024);
    defer alloc.free(trace);
    // Each line without its timestamp. The trace says the kind and size of
    // what was dropped, never the text (RULES.md R3.8).
    var lines: std.ArrayList(u8) = .empty;
    defer lines.deinit(alloc);
    var it = std.mem.splitScalar(u8, trace, '\n');
    while (it.next()) |line| {
        const scope_at = std.mem.find(u8, line, "[") orelse continue;
        try lines.appendSlice(alloc, line[scope_at..]);
        try lines.append(alloc, '\n');
    }
    try std.testing.expectEqualStrings(
        "[acp] dropped assistant_source text for ACP: bytes=5: BrokenPipe\n" ++
            "[acp] dropped saved_reply text for ACP: bytes=5: BrokenPipe\n" ++
            "[acp] dropped system notice for ACP: bytes=13: BrokenPipe\n" ++
            "[acp] dropped operational notice for ACP: bytes=22: BrokenPipe\n" ++
            "[acp] dropped system notice for ACP: bytes=7: BrokenPipe\n" ++
            "[acp] dropped diff preview for ACP: bytes=12: BrokenPipe\n" ++
            "[acp] dropped HTTP error text for ACP: bytes=14: BrokenPipe\n",
        lines.items,
    );
}

test "ACP message IDs rotate when the logical message kind resumes" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };

    var first: acp_types.MessageIdBuffer = undefined;
    @memcpy(&first, ctx.operationalMessageId());
    var second: acp_types.MessageIdBuffer = undefined;
    @memcpy(&second, ctx.assistantMessageId());
    var third: acp_types.MessageIdBuffer = undefined;
    @memcpy(&third, ctx.operationalMessageId());

    try std.testing.expect(!std.mem.eql(u8, &first, &second));
    try std.testing.expect(!std.mem.eql(u8, &second, &third));
    try std.testing.expect(!std.mem.eql(u8, &first, &third));
}

test "ACP stream adapter forwards raw Markdown and suppresses rendered duplicates and writer failure" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const source_spans = [_][]const u8{
        "# Heading\n\n- **bold** item\n",
        "| A | B |\n| - | - |\n| 1 | 2 |\n",
        "```zig\nconst x = 1;\n```\n",
    };
    const rendered_spans = [_][]const u8{
        "Heading\n\nbold item\n",
        "A  B\n1  2\n",
        "\xe2\x94\x82 const x = 1;\n",
    };
    const expected_spans = [_][]const u8{
        source_spans[0],
        source_spans[1],
        source_spans[2],
        // fx's operational text and the restart line are each a paragraph of
        // their own for a client without notices, and so is the reply after them.
        "\nstatus\n[docs](https://example.com)\n",
        "\nResponse interrupted. Restarting.\n",
        "\nReplacement response.",
    };
    const operational_span =
        "\x1b[1mstatus\x1b[22m\n" ++
        "\x1b]8;id=fx-1;https://example.com\x1b\\docs\x1b]8;;\x1b\\\n";
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(
        io_mod.getIo(),
        "acp-stream.jsonl",
        .{ .read = true },
    );
    defer capture.close(io_mod.getIo());
    {
        var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
        defer state.deinit();
        state.writer = .{ .stdout = capture };
        var ctx = AcpContext{
            .alloc = alloc,
            .state = &state,
            .session_id = "session_1",
        };
        const deps = agentRuntimeDeps(&ctx);

        for (source_spans, rendered_spans) |source, rendered| {
            try deps.push_text(deps.ctx, .{ .assistant_source = source });
            try deps.push_text(deps.ctx, .{ .assistant_rendered = rendered });
        }
        try deps.push_text(deps.ctx, .{ .assistant_source = "" });
        try deps.push_text(deps.ctx, .{ .operational = operational_span });
        try deps.push_text(deps.ctx, .{ .assistant_restarted = "Response interrupted. Restarting.\n" });
        const interrupted_message_id = ctx.message_id;
        try deps.push_text(deps.ctx, .assistant_started);
        try deps.push_text(deps.ctx, .{ .assistant_source = "Replacement response." });
        try std.testing.expect(!std.mem.eql(u8, &interrupted_message_id, &ctx.message_id));
        try capture.sync(io_mod.getIo());
    }

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-stream.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 64 * 1024);
    defer alloc.free(captured);

    var notifications = std.mem.splitScalar(u8, captured, '\n');
    var notification_count: usize = 0;
    while (notifications.next()) |line| {
        if (line.len == 0) continue;

        var parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        defer parsed.deinit();

        try std.testing.expectEqualStrings("session/update", parsed.value.object.get("method").?.string);
        const params = parsed.value.object.get("params").?.object;
        try std.testing.expectEqualStrings("session_1", params.get("sessionId").?.string);
        const update = params.get("update").?.object;
        try std.testing.expectEqualStrings("agent_message_chunk", update.get("sessionUpdate").?.string);
        const content = update.get("content").?.object;
        try std.testing.expectEqualStrings("text", content.get("type").?.string);
        try std.testing.expectEqualStrings(expected_spans[notification_count], content.get("text").?.string);
        try std.testing.expect(std.mem.find(u8, content.get("text").?.string, "\x1b") == null);

        notification_count += 1;
    }
    try std.testing.expectEqual(expected_spans.len, notification_count);

    var failed_output = try tmp.dir.createFile(io_mod.getIo(), "acp-stream-failure.jsonl", .{});
    failed_output.close(io_mod.getIo());
    var failed_state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer failed_state.deinit();
    failed_state.writer = .{ .stdout = failed_output };
    var failed_ctx = AcpContext{
        .alloc = alloc,
        .state = &failed_state,
        .session_id = "session_1",
    };

    var writer_failed = false;
    failed_ctx.sendAgentText(failed_ctx.assistantMessageId(), "writer failure probe") catch {
        writer_failed = true;
    };
    try std.testing.expect(writer_failed);

    const failed_deps = agentRuntimeDeps(&failed_ctx);
    try failed_deps.push_text(failed_deps.ctx, .{ .assistant_source = "writer failure remains suppressed" });
}

test "ACP auth failure emits a valid detail-free JSON-RPC notification" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-auth-failure.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    state.active_session.?.credential_source = .vercel_oidc_token;
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const arena = sign_in_arena.allocator();
    try std.testing.expectEqual(
        types.CredentialSource.vercel_oidc_token,
        (try ctx.toolContext(arena)).credential_source.?,
    );

    const deps = agentRuntimeDeps(&ctx);
    try deps.push_http_error(
        deps.ctx,
        .unauthorized,
        "provider rejected access-token-secret",
        state.active_session.?.credential_source,
    );
    try capture.sync(io_mod.getIo());

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-auth-failure.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 16 * 1024);
    defer alloc.free(captured);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, captured, .{});
    defer parsed.deinit();

    try std.testing.expectEqualStrings("2.0", parsed.value.object.get("jsonrpc").?.string);
    try std.testing.expectEqualStrings("session/update", parsed.value.object.get("method").?.string);
    const update = parsed.value.object.get("params").?.object.get("update").?.object;
    const content = update.get("content").?.object;
    try std.testing.expectEqualStrings(
        "VERCEL_OIDC_TOKEN authentication failed · HTTP 401",
        content.get("text").?.string,
    );
    try std.testing.expect(std.mem.find(u8, captured, "access-token-secret") == null);
    try std.testing.expect(std.mem.find(u8, captured, "provider rejected") == null);
    try std.testing.expect(std.mem.find(u8, captured, "\x1b") == null);
}

test "ACP tool updates preserve typed permission failures without truncation" {
    const alloc = std.testing.allocator;
    const payload = try tool_result_errors.toolPermissionDeniedJson(alloc, "run_command", .permission_required);
    defer alloc.free(payload);

    const output_text = toolUpdateContentText(.{
        .status = .failure,
        .model_output = payload,
    });

    try std.testing.expectEqualStrings(payload, output_text);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, output_text, .{});
    defer parsed.deinit();
    const error_obj = parsed.value.object.get("error").?.object;
    try std.testing.expectEqualStrings("tool_permission_denied", error_obj.get("type").?.string);
    try std.testing.expectEqualStrings("run_command", error_obj.get("tool_name").?.string);
    try std.testing.expectEqualStrings("permission_required", error_obj.get("reason").?.string);
    try std.testing.expect(error_obj.get("denied").?.bool);
}

test "ACP plan mode validates registered tools against mode policy" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/fx-acp-plan-mode", .ask);
    defer state.deinit();
    state.active_session.?.mode = "plan";
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = state.active_session.?.session_id,
    };

    var validation_arena = std.heap.ArenaAllocator.init(alloc);
    defer validation_arena.deinit();
    const arena = validation_arena.allocator();

    const allowed = try validateToolCallTexts(&ctx, arena, .{
        .id = "call_read",
        .name = "read_file",
        .arguments_json = "{\"path\":\"README.md\"}",
    });
    switch (allowed.result) {
        .valid => {},
        else => return error.TestExpectedEqual,
    }

    const denied = try validateToolCallTexts(&ctx, arena, .{
        .id = "call_write",
        .name = "write_file",
        .arguments_json = "{}",
    });
    switch (denied.result) {
        .failure => |body| {
            // The validation arena owns `body`.
            try std.testing.expect(std.mem.find(u8, body, "\"tool_name\":\"write_file\"") != null);
            try std.testing.expect(std.mem.find(u8, body, "Plan mode only allows read-only workspace inspection tools.") != null);
        },
        else => return error.TestExpectedEqual,
    }
}

const AcpContextRegistryFixture = struct {
    var gather_calls: usize = 0;
    var gather_error: ?context_contract.ProviderError = null;
    var static_context: ?[]const u8 = null;
    var transient_calls: usize = 0;
    var transient_permission_mode: ?PermissionMode = null;

    fn reset() void {
        gather_calls = 0;
        gather_error = null;
        static_context = null;
        transient_calls = 0;
        transient_permission_mode = null;
    }

    fn gather(alloc: Allocator, _: context_contract.InitialContextInput) context_contract.ProviderError!context_contract.ProviderContext {
        gather_calls += 1;
        if (gather_error) |err| return err;
        return .{ .content = try alloc.print("ACP registry context {d}", .{gather_calls}) };
    }

    fn appendStatic(input: context_contract.StaticContextInput, alloc: Allocator, messages: *std.ArrayList(ChatMessage)) context_contract.ProviderError!void {
        static_context = input.project_context;
        try messages.append(alloc, .{ .role = .system, .content = input.project_context });
    }

    fn appendTransient(input: context_contract.TransientContextInput, alloc: Allocator, messages: *std.ArrayList(ChatMessage)) context_contract.ProviderError!void {
        transient_calls += 1;
        transient_permission_mode = input.permission_mode;
        try messages.append(alloc, .{ .role = .system, .content = "ACP registry transient" });
    }
};

const test_acp_context_registry = context_contract.Registry{ .default_provider = .{
    .id = "test.acp_context",
    .gather_project_context_fn = AcpContextRegistryFixture.gather,
    .select_applicable_project_context_fn = context_contract.selectNoApplicableProjectContext,
    .append_static_fn = AcpContextRegistryFixture.appendStatic,
    .append_transient_fn = AcpContextRegistryFixture.appendTransient,
} };

const test_acp_modes = [_]mode_registry.ModeSpec{
    .{ .id = "normal", .name = "Normal" },
    .{
        .id = "plan",
        .name = "Plan",
        .permission_mode = .ask,
        .tool_policy = .read_only,
        .tool_policy_denial_message = "Plan mode only allows read-only workspace inspection tools.",
    },
};

const test_acp_mode_registry = mode_registry.Registry{
    .default_mode_id = "normal",
    .modes = test_acp_modes[0..],
};

fn testModelPromptOverlay(model: []const u8) ?[]const u8 {
    return if (std.mem.eql(u8, model, "test-model")) "ACP test model overlay" else null;
}

pub fn testServerConfig() server.Config {
    return .{
        .default_model = "test-model",
        .default_agent_step_limit = 4,
        .gateway_retry_count = 0,
        .gateway_chat_url = "http://127.0.0.1",
        .gateway_models_path = "/models",
        .gateway_provider = test_builtin_gateway.provider,
        .provider_set = provider_set.gateway_only(test_builtin_gateway.provider_bundle),
        .secret_store = host.unavailable_secret_store,
        .prompt_policy = .{
            .system_prompt = "test",
            .model_prompt_overlay_fn = testModelPromptOverlay,
        },
        .ignored_list_entries = &.{},
        .max_list_entries = 32,
        .max_read_file_bytes = 1024 * 1024,
        .max_read_file_lines = 1000,
        .max_read_file_line_len = 4096,
        .max_command_output_bytes = 1024 * 1024,
        .max_tool_result_bytes = 1024 * 1024,
        .max_history_turns = 8,
        .context_registry = test_acp_context_registry,
        .mode_registry = test_acp_mode_registry,
    };
}

test "a subagent's tool context borrows the sign-in its run already owns" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    // What `runSubagentChild` passes: the slices of its own `ModelRoute`.
    const sign_in = ToolSignIn{
        .api_key = "route-key",
        .credential_source = .ai_gateway_api_key,
        .account_id = "route-account",
        .gateway_team = "route-team",
    };
    // Nothing is allocated here, so `std.testing.allocator` would report a
    // leak if this path copied the sign-in into memory nobody frees.
    const tool_ctx = ctx.toolContextWithSignIn(sign_in, &.{});
    try std.testing.expectEqualStrings("route-key", tool_ctx.api_key);
    try std.testing.expect(tool_ctx.api_key.ptr == sign_in.api_key.ptr);
}

test "a gateway turn's request and tool context carry the session's provider routing, and every tool context its review model" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .auto);
    defer state.deinit();
    const slugs = [_][]const u8{ "azure", "anthropic" };
    var settings = state.turn_settings;
    settings.provider_order = &slugs;
    settings.provider_strict = true;
    settings.review_model = "openai/test-review-model";
    state.turn_settings.deinit(alloc);
    state.turn_settings = try settings.clone(alloc);
    // A session starts from the server's settings.
    state.active_session.?.turn_settings = state.turn_settings;
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const sign_in = ToolSignIn{ .api_key = "route-key", .credential_source = .ai_gateway_api_key, .account_id = null, .gateway_team = null };
    const session = &state.active_session.?;

    // A turn's requests take the routing from the job's settings, which are
    // the session's (`AgentTurnSettings.gatewayRouting`).
    const gateway_routing = session.turn_settings.gatewayRouting(session.provider);
    try std.testing.expectEqualDeep(@as([]const []const u8, &slugs), gateway_routing.order);
    try std.testing.expect(gateway_routing.strict);
    const gateway_tools = ctx.toolContextWithSignIn(sign_in, &.{});
    try std.testing.expectEqualDeep(@as([]const []const u8, &slugs), gateway_tools.gatewayRouting().order);
    try std.testing.expect(gateway_tools.gatewayRouting().strict);
    try std.testing.expectEqualStrings("openai/test-review-model", gateway_tools.agent_settings.review_model);

    // Another provider's requests send no gateway routing, as in the
    // terminal and `fx ask`.
    session.provider = .codex;
    const codex_routing = session.turn_settings.gatewayRouting(session.provider);
    try std.testing.expectEqual(@as(usize, 0), codex_routing.order.len);
    try std.testing.expect(!codex_routing.strict);
    const codex_tools = ctx.toolContextWithSignIn(sign_in, &.{});
    try std.testing.expectEqual(@as(usize, 0), codex_tools.gatewayRouting().order.len);
    try std.testing.expect(!codex_tools.gatewayRouting().strict);
    try std.testing.expectEqualStrings("openai/test-review-model", codex_tools.agent_settings.review_model);
    // The context keeps the session's settings, so a subagent on AI Gateway
    // that this turn messages still sends them.
    try std.testing.expectEqualDeep(@as([]const []const u8, &slugs), codex_tools.agent_settings.provider_order);
    try std.testing.expect(codex_tools.agent_settings.provider_strict);
}

test "a refresh and a tool call share the server's sign-in" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const Caller = struct {
        const rounds: usize = 100;
        /// Reads a key on every round and counts it: a call that fails is
        /// counted too, so a thread that stopped early shows in the round
        /// count instead of passing unseen.
        fn run(context: *AcpContext, a: Allocator, calls: *std.atomic.Value(usize), failures: *std.atomic.Value(usize)) void {
            for (0..rounds) |_| {
                var arena = std.heap.ArenaAllocator.init(a);
                defer arena.deinit();
                const tool_ctx = context.toolContext(arena.allocator()) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                if (tool_ctx.api_key.len == 0) {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                }
                _ = calls.fetchAdd(1, .monotonic);
            }
        }
    };
    const Adopter = struct {
        const rounds: usize = 100;
        fn run(server_state: *server.ServerState, a: Allocator, adopted: *std.atomic.Value(usize), failures: *std.atomic.Value(usize)) void {
            for (0..rounds) |_| {
                var credential: credentials.Credential = .{
                    .token = a.dupe(u8, "rotating-token") catch {
                        _ = failures.fetchAdd(1, .monotonic);
                        continue;
                    },
                    .source = .ai_gateway_api_key,
                };
                server_state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
                defer server_state.subagent_authority_mutex.unlock(io_mod.getIo());
                server.adoptServerCredential(server_state, &credential);
                _ = adopted.fetchAdd(1, .monotonic);
            }
        }
    };
    var calls = std.atomic.Value(usize).init(0);
    var adopted = std.atomic.Value(usize).init(0);
    var failures = std.atomic.Value(usize).init(0);
    // Both threads join once when this block ends, so a failing assertion
    // below cannot join one twice.
    {
        const caller = try io_mod.spawn(.{}, Caller.run, .{ &ctx, alloc, &calls, &failures });
        defer caller.join();
        const adopter = try io_mod.spawn(.{}, Adopter.run, .{ &state, alloc, &adopted, &failures });
        defer adopter.join();
    }
    // Both threads ran every round without a failure, so neither stopped early.
    try std.testing.expectEqual(Caller.rounds, calls.load(.monotonic));
    try std.testing.expectEqual(Adopter.rounds, adopted.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 0), failures.load(.monotonic));
}

test "a tool call keeps the sign-in a refresh replaces" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const tool_ctx = try ctx.toolContext(sign_in_arena.allocator());

    var refreshed: credentials.Credential = .{
        .token = try alloc.dupe(u8, "refreshed-token"),
        .source = .ai_gateway_api_key,
    };
    state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
    server.adoptServerCredential(&state, &refreshed);
    state.subagent_authority_mutex.unlock(io_mod.getIo());

    // The call still sends the sign-in it started with, and the server holds
    // the new one. Its own copy is the arena's, so the test's allocator would
    // report a leak if nobody freed it.
    try std.testing.expectEqualStrings("test-api-key", tool_ctx.api_key);
    try std.testing.expectEqualStrings("refreshed-token", state.api_key);
}

fn initTestAcpState(alloc: Allocator, workspace_root: []const u8, mode: PermissionMode) !server.ServerState {
    const owned_workspace = try alloc.dupe(u8, workspace_root);
    errdefer alloc.free(owned_workspace);
    const session_id = try alloc.dupe(u8, "session_1");
    errdefer alloc.free(session_id);
    const model = try alloc.dupe(u8, "test-model");
    errdefer alloc.free(model);
    const api_key = try alloc.dupe(u8, "test-api-key");
    errdefer alloc.free(api_key);

    const cfg = testServerConfig();
    return .{
        .alloc = alloc,
        .cfg = cfg,
        .writer = jsonrpc.Writer.init(),
        .workspace_root = owned_workspace,
        .api_key = api_key,
        .credential_source = .ai_gateway_api_key,
        .web_search_runtime = @import("../core/tooling/web_search_runtime.zig").Runtime.init(.{
            .provider = cfg.provider_set.gateway.web_search.executor.?,
        }),
        .active_session = .{
            .session_id = session_id,
            .model = model,
            .mode = "normal",
            .workspace_root = owned_workspace,
            .api_key = api_key,
            .credential_source = .ai_gateway_api_key,
            .agent_step_limit = 4,
            .turn_settings = .{ .max_tool_result_bytes = 1024 * 1024 },
            .permission_mode = mode,
            .permission_rules = .{},
            .session_rt = .{ .max_history_turns = 8 },
            .cancel_flag = std.atomic.Value(bool).init(false),
            .pending_prompt_id = null,
        },
    };
}

test "stripAnsiAlloc returns the original slice for clean text and strips escapes" {
    const alloc = std.testing.allocator;
    const clean = "plain **markdown** text\n";
    const untouched = try stripAnsiAlloc(alloc, clean);
    try std.testing.expect(untouched.ptr == clean.ptr);

    const stripped = try stripAnsiAlloc(alloc, "\x1b[31mred\x1b[0m and \x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\");
    defer alloc.free(stripped);
    try std.testing.expectEqualStrings("red and [link](https://example.com)", stripped);
    try std.testing.expect(std.mem.find(u8, stripped, "\x1b") == null);
}

test "stripAnsiAlloc drops an escape with intermediate bytes whole" {
    const alloc = std.testing.allocator;
    // Command output that resets its style as `tput sgr0` does.
    const stripped = try stripAnsiAlloc(alloc, "Build failed\x1b(B\x1b[m\n");
    defer alloc.free(stripped);
    try std.testing.expectEqualStrings("Build failed\n", stripped);
}

test "stripAnsiAlloc converts OSC-8 hyperlinks with params and BEL terminators" {
    const alloc = std.testing.allocator;
    const with_params = try stripAnsiAlloc(alloc, "\x1b]8;id=fx-1;https://ziglang.org/download/\x1b\\Zig downloads\x1b]8;;\x1b\\ ready");
    defer alloc.free(with_params);
    try std.testing.expectEqualStrings("[Zig downloads](https://ziglang.org/download/) ready", with_params);

    const bel_terminated = try stripAnsiAlloc(alloc, "\x1b]8;;https://example.com\x07docs\x1b]8;;\x07");
    defer alloc.free(bel_terminated);
    try std.testing.expectEqualStrings("[docs](https://example.com)", bel_terminated);

    const unterminated = try stripAnsiAlloc(alloc, "\x1b]8;;https://example.com\x1b\\split chunk");
    defer alloc.free(unterminated);
    try std.testing.expectEqualStrings("[split chunk](https://example.com)", unterminated);
}

test "ACP pending tool_call updates keep provider ids stable and dedupe" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-tool-call.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    const call = ToolCall{
        .id = "provider_call_7",
        .name = "shell",
        .arguments_json = "{\"action\":\"run\",\"command\":\"ls\",\"api_key\":\"secret-value\"}",
    };
    const first = try ctx.sendToolCallPending(alloc, call);
    const second = try ctx.sendToolCallPending(alloc, call);
    try std.testing.expectEqualStrings("provider_call_7", first);
    try std.testing.expect(first.ptr == second.ptr);
    _ = try ctx.sendToolCallPending(alloc, .{
        .id = "malformed_call",
        .name = "read_file",
        .arguments_json = "{",
        .argument_integrity = .malformed_json,
    });
    try capture.sync(io_mod.getIo());

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-tool-call.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 64 * 1024);
    var lines = std.mem.splitScalar(u8, captured, '\n');
    var pending_count: usize = 0;
    var malformed_count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        defer parsed.deinit();
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        try std.testing.expectEqualStrings("tool_call", update.get("sessionUpdate").?.string);
        const call_id = update.get("toolCallId").?.string;
        if (std.mem.eql(u8, call_id, "provider_call_7")) {
            try std.testing.expectEqualStrings("shell", update.get("name").?.string);
            const raw_input = update.get("rawInput").?.object;
            try std.testing.expectEqualStrings("run", raw_input.get("action").?.string);
            try std.testing.expectEqualStrings("ls", raw_input.get("command").?.string);
            try std.testing.expectEqualStrings("[REDACTED]", raw_input.get("api_key").?.string);
            pending_count += 1;
        } else if (std.mem.eql(u8, call_id, "malformed_call")) {
            try std.testing.expect(update.get("rawInput") == null);
            malformed_count += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), pending_count);
    try std.testing.expectEqual(@as(usize, 1), malformed_count);
}

test "FXC-2296: sendToolCallPending allocation sweep returns OutOfMemory and never WriteFailed" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-oom.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());

    const Sweep = struct {
        fn run(arena_alloc: Allocator, file: std.Io.File) !void {
            var state = try initTestAcpState(std.testing.allocator, "/tmp/workspace", .ask);
            defer state.deinit();
            state.writer = .{ .stdout = file };
            var ctx = AcpContext{
                .alloc = std.testing.allocator,
                .state = &state,
                .session_id = "session_1",
            };
            defer ctx.deinitPublishedToolCalls();
            const call = ToolCall{
                .id = "subagent:worker:call_1",
                .name = "shell",
                .arguments_json = "{\"action\":\"run\",\"command\":\"ls\"}",
            };
            var arena_state = std.heap.ArenaAllocator.init(arena_alloc);
            defer arena_state.deinit();
            _ = ctx.sendToolCallPending(arena_state.allocator(), call) catch |err| {
                try std.testing.expectEqual(error.OutOfMemory, err);
                return err;
            };
        }
    };
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, Sweep.run, .{capture});
}

test "ACP provider search lifecycle publishes only public terminal updates" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-provider-search.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    try pushToolLifecycle(&ctx, .{ .provisional = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_1" },
        .tool_name = "exa_search",
        .activity_kind = .read,
    } });
    const completed = types.ToolLifecycleEvent{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_1" },
        .outcome = .{ .kind = .completed, .summary = "Searched web" },
    } };
    try pushToolLifecycle(&ctx, completed);
    try pushToolLifecycle(&ctx, completed);
    try pushToolLifecycle(&ctx, .{ .provisional = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_2" },
        .tool_name = "perplexity_search",
        .activity_kind = .read,
    } });
    const failed = types.ToolLifecycleEvent{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_2" },
        .outcome = .{ .kind = .failed, .summary = "perplexity_search failed: invalid JSON arguments" },
    } };
    try pushToolLifecycle(&ctx, failed);
    try pushToolLifecycle(&ctx, failed);
    try pushToolLifecycle(&ctx, .{ .provisional = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_3" },
        .tool_name = "parallel_search",
        .activity_kind = .read,
    } });
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_3" },
        .outcome = .{ .kind = .cancelled, .summary = "Cancelled parallel_search" },
    } });
    try pushToolLifecycle(&ctx, .{ .provisional = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_4" },
        .tool_name = "exa_search",
        .activity_kind = .read,
    } });
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "provider_search_4" },
        .outcome = .{ .kind = .deferred, .summary = "Deferred exa_search" },
    } });
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "unknown_provider_search" },
        .outcome = .{ .kind = .failed, .summary = "exa_search failed" },
    } });
    try pushToolLifecycle(&ctx, .{ .authoritative_started = .{
        .id = .{ .turn_id = 1, .call_id = "read_1" },
        .reconciles_provisional_call_id = null,
        .tool_name = "read_file",
        .activity_kind = .read,
        .arguments_json = "{\"path\":\"README.md\"}",
    } });
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "read_1" },
        .outcome = .{ .kind = .completed, .summary = "Read README.md" },
    } });
    try capture.sync(io_mod.getIo());

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-provider-search.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 64 * 1024);
    var lines = std.mem.splitScalar(u8, captured, '\n');
    var provider_pending: usize = 0;
    var provider_completed: usize = 0;
    var provider_failed: usize = 0;
    var read_pending: usize = 0;
    var read_completed: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try std.testing.expect(std.mem.find(u8, line, "exa_search") == null);
        try std.testing.expect(std.mem.find(u8, line, "perplexity_search") == null);
        try std.testing.expect(std.mem.find(u8, line, "parallel_search") == null);
        var parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        defer parsed.deinit();
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        const call_id = update.get("toolCallId").?.string;
        const session_update = update.get("sessionUpdate").?.string;
        if (std.mem.eql(u8, call_id, "provider_search_1")) {
            if (std.mem.eql(u8, session_update, "tool_call")) {
                provider_pending += 1;
                try std.testing.expectEqualStrings("web_search", update.get("name").?.string);
                try std.testing.expectEqualStrings("Searching web", update.get("title").?.string);
                try std.testing.expectEqualStrings("search", update.get("kind").?.string);
                try std.testing.expectEqual(@as(usize, 0), update.get("rawInput").?.object.count());
            } else if (std.mem.eql(u8, session_update, "tool_call_update")) {
                provider_completed += 1;
                try std.testing.expectEqualStrings("completed", update.get("status").?.string);
                try std.testing.expectEqualStrings(
                    "Web search completed",
                    update.get("content").?.array.items[0].object.get("content").?.object.get("text").?.string,
                );
            }
        } else if (std.mem.eql(u8, call_id, "provider_search_2") or
            std.mem.eql(u8, call_id, "provider_search_3"))
        {
            if (std.mem.eql(u8, session_update, "tool_call")) {
                provider_pending += 1;
            } else if (std.mem.eql(u8, session_update, "tool_call_update")) {
                provider_failed += 1;
                try std.testing.expectEqualStrings("failed", update.get("status").?.string);
                try std.testing.expectEqualStrings(
                    "Web search failed",
                    update.get("content").?.array.items[0].object.get("content").?.object.get("text").?.string,
                );
            }
        } else if (std.mem.eql(u8, call_id, "provider_search_4")) {
            try std.testing.expectEqualStrings("tool_call", session_update);
            provider_pending += 1;
        } else if (std.mem.eql(u8, call_id, "read_1")) {
            if (std.mem.eql(u8, session_update, "tool_call")) read_pending += 1;
            if (std.mem.eql(u8, session_update, "tool_call_update")) read_completed += 1;
        } else {
            return error.TestUnexpectedToolCallId;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), provider_pending);
    try std.testing.expectEqual(@as(usize, 1), provider_completed);
    try std.testing.expectEqual(@as(usize, 2), provider_failed);
    try std.testing.expectEqual(@as(usize, 1), read_pending);
    try std.testing.expectEqual(@as(usize, 0), read_completed);
}

test "ACP rejection of a finished provider search sends no second card or update" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-rejected-search.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    try pushToolLifecycle(&ctx, .{ .provisional = .{
        .id = .{ .turn_id = 1, .call_id = "streamed_search" },
        .tool_name = "exa_search",
        .activity_kind = .read,
    } });
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = .{ .turn_id = 1, .call_id = "streamed_search" },
        .outcome = .{ .kind = .failed, .summary = "Failed exa_search" },
    } });
    try recordToolCallRejected(&ctx, alloc, .{
        .id = "streamed_search",
        .name = "exa_search",
        .arguments_json = "{}",
    }, "Unsupported tool: exa_search", null, null);
    try recordToolCallRejected(&ctx, alloc, .{
        .id = "final_search",
        .provisional_id = "streamed_search",
        .name = "exa_search",
        .arguments_json = "{}",
    }, "Unsupported tool: exa_search", null, null);
    try capture.sync(io_mod.getIo());

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-rejected-search.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 64 * 1024);
    var lines = std.mem.splitScalar(u8, captured, '\n');
    var updates: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        updates += 1;
        try std.testing.expect(std.mem.find(u8, line, "final_search") == null);
        try std.testing.expect(std.mem.find(u8, line, "exa_search") == null);
    }
    try std.testing.expectEqual(@as(usize, 2), updates);
}

test "ACP finishes each open tool-call card once when a turn is cancelled" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-cancelled-cards.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    for ([_][]const u8{ "ran", "skipped" }) |call_id| {
        try pushToolLifecycle(&ctx, .{ .authoritative_started = .{
            .id = .{ .turn_id = 1, .call_id = call_id },
            .reconciles_provisional_call_id = null,
            .tool_name = "read_file",
            .activity_kind = .read,
            .arguments_json = "{\"path\":\"README.md\"}",
        } });
    }
    try ctx.sendToolCallCompletedWithCommandResult("ran", "read", null);
    ctx.finishOpenToolCalls("Cancelled");
    ctx.finishOpenToolCalls("Cancelled");
    try capture.sync(io_mod.getIo());

    var captured_file = try tmp.dir.openFile(io_mod.getIo(), "acp-cancelled-cards.jsonl", .{});
    defer captured_file.close(io_mod.getIo());
    const captured = try io_mod.readFileToEnd(alloc, &captured_file, 64 * 1024);
    var lines = std.mem.splitScalar(u8, captured, '\n');
    var finals: [2]usize = .{ 0, 0 };
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        if (!std.mem.eql(u8, update.get("sessionUpdate").?.string, "tool_call_update")) continue;
        const status = update.get("status").?.string;
        if (std.mem.eql(u8, update.get("toolCallId").?.string, "ran")) {
            try std.testing.expectEqualStrings("completed", status);
            finals[0] += 1;
        } else {
            try std.testing.expectEqualStrings("failed", status);
            try std.testing.expectEqualStrings(
                "Cancelled",
                update.get("content").?.array.items[0].object.get("content").?.object.get("text").?.string,
            );
            finals[1] += 1;
        }
    }
    try std.testing.expectEqual([2]usize{ 1, 1 }, finals);
}

test "ACP propagateGrant stores deduped runtime session grants" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };

    try retainAcpGrant(&ctx, "run_command", "git status*", 0);
    try retainAcpGrant(&ctx, "run_command", "git status*", 0);
    try retainAcpGrant(&ctx, "write_file", "/tmp/workspace/**", 0);

    const session = &state.active_session.?;
    try std.testing.expectEqual(@as(usize, 2), session.session_grants.len);
    try std.testing.expectEqualStrings("run_command", session.session_grants[0].tool_name);
    try std.testing.expectEqualStrings("git status*", session.session_grants[0].target_path);
    try std.testing.expectEqualStrings("write_file", session.session_grants[1].tool_name);

    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const arena = sign_in_arena.allocator();
    const tool_ctx = try ctx.toolContext(arena);
    try std.testing.expectEqual(session.session_grants.len, tool_ctx.permission_grants.len);
    try std.testing.expect(tool_ctx.permission_grants.ptr != session.session_grants.ptr);
}

test "a subagent's model route is its own copy, which a switch of the session leaves as it was" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    const session = &state.active_session.?;
    const first_key = "first-key";
    const first_account = "first-account";
    session.provider = .codex;
    session.credential_source = .chatgpt_subscription;
    session.api_key = first_key;
    session.account_id = first_account;
    session.turn_settings.fast_mode = true;
    session.turn_settings.effort = .auto;

    var route = try ModelRoute.take(alloc, &state, session);
    defer route.deinit(alloc);
    // The copy is in memory of its own, so a switch that frees the session's strings leaves it whole.
    try std.testing.expect(route.api_key.ptr != first_key.ptr);
    try std.testing.expect(route.model.ptr != session.model.ptr);
    try std.testing.expect(route.account_id.?.ptr != first_account.ptr);

    // A switch of the provider, as `session/set_config_option` makes it.
    session.provider = .gateway;
    session.credential_source = .ai_gateway_api_key;
    session.api_key = "second-key";
    session.account_id = null;
    session.turn_settings.fast_mode = false;

    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const arena = sign_in_arena.allocator();

    var child = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1", .route = &route };
    const kept = child.routeView(session);
    try std.testing.expectEqual(model_provider.ProviderId.codex, kept.provider);
    const kept_sign_in = try child.toolSignIn(arena);
    try std.testing.expectEqual(@as(?types.CredentialSource, .chatgpt_subscription), kept_sign_in.credential_source);
    try std.testing.expectEqualStrings(first_key, kept_sign_in.api_key);
    try std.testing.expectEqualStrings(first_account, kept_sign_in.account_id.?);
    try std.testing.expect(kept.turn_settings.fast_mode);
    try std.testing.expect(kept.turn_settings.effort == .auto);
    try std.testing.expect(child.capabilityResolver() == &route.resolver);

    // A context without a copy, a prompt's own, reads the session as it is.
    var own = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const live = own.routeView(session);
    try std.testing.expectEqual(model_provider.ProviderId.gateway, live.provider);
    try std.testing.expectEqualStrings("second-key", (try own.toolSignIn(arena)).api_key);
    try std.testing.expect(own.capabilityResolver() == &state.capability_resolver);
}

/// What a subagent's one model request carried, and how often its run read
/// fx's own sign-in through the OAuth transport or the secret store.
const AcpRoutedChildForTest = struct {
    const oauth_transport = @import("../core/auth/oauth_transport.zig");
    const authority = @import("../core/subagent/authority.zig");

    source: ?types.CredentialSource = null,
    secret_buf: [64]u8 = undefined,
    secret_len: usize = 0,
    requests: usize = 0,
    transport_calls: usize = 0,
    store_calls: usize = 0,

    fn secret(self: *const AcpRoutedChildForTest) []const u8 {
        return self.secret_buf[0..self.secret_len];
    }

    fn stream(raw: ?*anyopaque, _: Allocator, request: agent_stream_provider.ModelRequest) anyerror!agent_stream_provider.Result {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        try request.admission.admit();
        self.requests += 1;
        self.source = request.credential.credentialSource();
        const bytes = request.credential.secret() orelse "";
        self.secret_len = @min(bytes.len, self.secret_buf.len);
        @memcpy(self.secret_buf[0..self.secret_len], bytes[0..self.secret_len]);
        return .{ .completed = .{ .completion = .{ .content = "done", .finish_reason = .stop } } };
    }

    fn execute(raw: ?*anyopaque, _: Allocator, _: oauth_transport.Request) !oauth_transport.Response {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        self.transport_calls += 1;
        return error.TestUnexpectedResult;
    }

    fn storePresence(raw: ?*anyopaque) host.SecretStorePresence {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        self.store_calls += 1;
        return .missing;
    }

    fn storeLoad(raw: ?*anyopaque, _: Allocator) host.SecretStoreLoadError!?[]u8 {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        self.store_calls += 1;
        return null;
    }

    fn storeWrite(raw: ?*anyopaque, _: Allocator, _: []const u8) host.SecretStoreWriteError!void {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        self.store_calls += 1;
    }

    fn storeInteractive(raw: ?*anyopaque) host.SecretStoreWriteError!bool {
        const self: *AcpRoutedChildForTest = @ptrCast(@alignCast(raw.?));
        self.store_calls += 1;
        return false;
    }

    fn resolve(_: ?*anyopaque, alloc: Allocator, _: []const u8) authority.HostResolveError!authority.HostAuthority {
        return authority.HostAuthority.capture(alloc, &.{}, &.{}, .{}, &.{});
    }
};

const AcpRoutedChildCase = struct {
    parent_provider: model_provider.ProviderId = .gateway,
    child_provider: model_provider.ProviderId,
    child_model: []const u8,
    /// A libfx host that manages every provider route but Gateway and hands
    /// fx its Gateway key; otherwise plain `fx acp`.
    libfx_host: bool = true,
    /// The live session holds a ready Grok login of its own.
    live_grok_login: bool = false,
    /// When that login is due for a refresh; null when never.
    live_refresh_after_ms: ?i64 = null,
    /// Runs the adapter with ACP's route rule on this copy of the parent's
    /// sign-in, the copy `runSubagentChild` holds when the client switched
    /// the session after it was taken.
    stale_copy: ?ToolSignIn = null,
};

/// Runs one subagent turn as `case` says: through `runSubagentChild`, or the
/// adapter with ACP's route rule on a stale copy. HOME holds a stored Grok
/// and Codex login.
fn runAcpRoutedChildForTest(case: AcpRoutedChildCase) !AcpRoutedChildForTest {
    const parent_provider = case.parent_provider;
    const alloc = std.testing.allocator;
    const profile_paths = @import("../core/shared/profile_paths.zig");
    const stored_login_testing = @import("../core/auth/stored_login_testing.zig");
    const child_state = @import("../core/subagent/child_state.zig");
    const tool_host = @import("../core/subagent/tool_host.zig");

    var home: stored_login_testing.StoredLoginHome = undefined;
    try home.install(alloc);
    defer home.deinit();
    const login = "{\"version\":1,\"access_token\":\"stored-access\",\"refresh_token\":\"saved-refresh\",\"expires_at_ms\":4102444800000,\"account_id\":\"acct_fixture\"}";
    for ([_][]const u8{ profile_paths.grok_auth_file_name, profile_paths.chatgpt_auth_file_name }) |file_name| {
        var path_buf: [128]u8 = undefined;
        try home.tmp.dir.writeFile(io_mod.getIo(), .{
            .sub_path = try std.mem.print(&path_buf, ".fx/{s}", .{file_name}),
            .data = login,
            .flags = .{ .permissions = io_mod.permissionsFromMode(0o600) },
        });
    }

    var observed: AcpRoutedChildForTest = .{};
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.cfg.auth_mode = .local;
    if (case.libfx_host) {
        // What a libfx host's ACP config sets (`napi_core_main.zig`, `wasm_core_main.zig`).
        state.cfg.provider_auth_mode = .host_managed;
        state.cfg.credential_override = "host-gateway-key";
    }
    state.cfg.gateway_provider.oauth_transport = .{ .context = &observed, .execute_fn = AcpRoutedChildForTest.execute };
    state.cfg.secret_store = .{
        .context = &observed,
        .backend_label = "counting store",
        .presence_fn = AcpRoutedChildForTest.storePresence,
        .load_fn = AcpRoutedChildForTest.storeLoad,
        .store_fn = AcpRoutedChildForTest.storeWrite,
        .store_interactive_fn = AcpRoutedChildForTest.storeInteractive,
    };
    const fake_stream: provider_set.Bundle = .{
        .agent_stream = .{ .context = &observed, .stream_fn = AcpRoutedChildForTest.stream },
    };
    state.cfg.provider_set = .{ .gateway = fake_stream, .codex = fake_stream, .grok = fake_stream, .google = fake_stream };
    var capture_dir = std.testing.tmpDir(.{});
    defer capture_dir.cleanup();
    var capture = try capture_dir.dir.createFile(io_mod.getIo(), "acp-out.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());
    state.writer = .{ .stdout = capture };

    const active = &state.active_session.?;
    active.provider = parent_provider;
    if (case.live_grok_login) {
        // The client switched the session to Grok, which signed in.
        secret.zeroAndFree(alloc, state.api_key);
        state.api_key = try alloc.dupe(u8, "live-grok-token");
        state.credential_source = .grok_subscription;
        state.credential_refresh_after_ms = case.live_refresh_after_ms;
        active.api_key = state.api_key;
        active.credential_source = .grok_subscription;
        active.credential_refresh_after_ms = case.live_refresh_after_ms;
    } else if (parent_provider != .gateway) {
        // The parent's turn on a route the host manages left the host marker.
        secret.zeroAndFree(alloc, state.api_key);
        state.api_key = &.{};
        state.credential_source = .host_managed;
        active.api_key = &.{};
        active.credential_source = .host_managed;
    }

    var parent: child_state.TestParent = undefined;
    try parent.init(alloc);
    defer parent.deinit();
    const subagent_host = try tool_host.Runtime.create(alloc, &parent.children, .{ .resolve_fn = AcpRoutedChildForTest.resolve }, .{});
    state.subagent_host = subagent_host;
    // The host ends here, before the store it reads, and not in `state.deinit`.
    defer {
        state.subagent_host = null;
        subagent_host.deinit();
    }
    const child = try session_adapter.Session.openChild(alloc, &parent.store, parent.parent.id(), "routed-child", parent.home, parent.seed(""));
    defer child.close();
    var turn = try subagent_execution.TurnContext.init(alloc, child, 0);
    defer turn.deinit();
    turn.active_work_id = "routed-work";
    var child_registry = try child_state.Registry.init(alloc, parent.parent.id());
    defer child_registry.deinit(alloc);
    var work = child_state.ActiveWork{
        .id = try alloc.dupe(u8, "routed-work"),
        .message = try alloc.dupe(u8, "hello"),
        .permission_mode = .yolo,
        .created_at_ms = 1,
    };
    defer work.deinit(alloc);
    try child_registry.appendPersistent(alloc, "routed-child", "worker", "", work);
    try parent.stateStore().save(alloc, child_registry);
    var resolver = AcpRoutedChildForTest.authority.Resolver{
        .children = &parent.children,
        .root_id = parent.parent.id(),
        .host = .{ .resolve_fn = AcpRoutedChildForTest.resolve },
    };
    turn.live_authority = &resolver;
    turn.child_id = "routed-child";
    var admission = try subagent_domain.captureAdmission(alloc, .{
        .parent_id = parent.parent.id(),
        .source_id = parent.parent.id(),
        .model = case.child_model,
        .effort = .auto,
        .permission_mode = .yolo,
        .provider = case.child_provider,
    });
    defer admission.deinit(alloc);
    var cancel = std.atomic.Value(bool).init(false);
    const message: subagent_domain.QueuedMessage = .{
        .id = @constCast("routed-message"),
        .source_id = @constCast("parent"),
        .content = @constCast("hello"),
        .created_at_ms = 0,
    };
    const outcome = if (case.stale_copy) |copy| outcome: {
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        break :outcome try subagent_agent_adapter.run(.{
            .host = subagent_host,
            .tool_context = ctx.toolContextWithSignIn(copy, &.{}),
            .provider_set = state.cfg.provider_set,
            .system_prompt = "",
            .context_registry = state.cfg.context_registry,
            .context_enabled = false,
            .route_credential = .{ .context = &state, .prepare_fn = childRouteCredential },
        }, &turn, message, admission, &cancel);
    } else try runSubagentChild(&state, &turn, message, admission, &cancel);
    try std.testing.expectEqual(subagent_execution.RunOutcome.completed, outcome);
    return observed;
}

test "a libfx subagent sends the host marker on the routes its host manages and the host's key on Gateway" {
    // A Grok child under a Gateway parent reads no login of fx's own.
    const grok = try runAcpRoutedChildForTest(.{ .child_provider = .grok, .child_model = "grok-4.5" });
    try std.testing.expectEqual(@as(usize, 1), grok.requests);
    try std.testing.expectEqual(types.CredentialSource.host_managed, grok.source.?);
    try std.testing.expectEqualStrings("", grok.secret());
    try std.testing.expectEqual(@as(usize, 0), grok.transport_calls);
    try std.testing.expectEqual(@as(usize, 0), grok.store_calls);

    // A Gateway child under a Grok parent, which holds the host marker, sends the host's Gateway key.
    const gateway = try runAcpRoutedChildForTest(.{ .parent_provider = .grok, .child_provider = .gateway, .child_model = "test-model" });
    try std.testing.expectEqual(@as(usize, 1), gateway.requests);
    try std.testing.expectEqual(types.CredentialSource.ai_gateway_api_key, gateway.source.?);
    try std.testing.expectEqualStrings("host-gateway-key", gateway.secret());
    try std.testing.expectEqual(@as(usize, 0), gateway.transport_calls);
    try std.testing.expectEqual(@as(usize, 0), gateway.store_calls);
}

test "a subagent never sends its copy of the Gateway key on a Grok route that the live session signed in to" {
    // The child took its copy while the session was on Gateway; the client
    // then switched the session to Grok. Only the copy decides what it keeps.
    const grok = try runAcpRoutedChildForTest(.{
        .parent_provider = .grok,
        .child_provider = .grok,
        .child_model = "grok-4.5",
        .libfx_host = false,
        .live_grok_login = true,
        .stale_copy = .{ .api_key = "gateway-key", .credential_source = .ai_gateway_api_key, .account_id = null, .gateway_team = null },
    });
    try std.testing.expectEqual(@as(usize, 1), grok.requests);
    try std.testing.expectEqual(types.CredentialSource.grok_subscription, grok.source.?);
    try std.testing.expect(!std.mem.eql(u8, grok.secret(), "gateway-key"));
    try std.testing.expectEqualStrings("stored-access", grok.secret());
}

test "a subagent signs in again when its copy of the Grok login is due for a refresh, and keeps the copy before then" {
    // A refresh time long past: the copy is due, so the child reads the stored login.
    const refreshed = try runAcpRoutedChildForTest(.{
        .parent_provider = .grok,
        .child_provider = .grok,
        .child_model = "grok-4.5",
        .libfx_host = false,
        .live_grok_login = true,
        .live_refresh_after_ms = 1,
    });
    try std.testing.expectEqual(@as(usize, 1), refreshed.requests);
    try std.testing.expectEqual(types.CredentialSource.grok_subscription, refreshed.source.?);
    try std.testing.expectEqualStrings("stored-access", refreshed.secret());

    // A refresh time in 2100: the copy is not due, so the child sends it and reads nothing.
    const kept = try runAcpRoutedChildForTest(.{
        .parent_provider = .grok,
        .child_provider = .grok,
        .child_model = "grok-4.5",
        .libfx_host = false,
        .live_grok_login = true,
        .live_refresh_after_ms = 4102444800000,
    });
    try std.testing.expectEqual(@as(usize, 1), kept.requests);
    try std.testing.expectEqual(types.CredentialSource.grok_subscription, kept.source.?);
    try std.testing.expectEqualStrings("live-grok-token", kept.secret());
    try std.testing.expectEqual(@as(usize, 0), kept.transport_calls);
    try std.testing.expectEqual(@as(usize, 0), kept.store_calls);
}

test "ACP refreshes typed registry context and propagates enabled gathering errors" {
    const alloc = std.testing.allocator;
    AcpContextRegistryFixture.reset();

    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();

    try refreshProjectContext(&state, alloc);
    try std.testing.expectEqual(@as(usize, 1), AcpContextRegistryFixture.gather_calls);
    var contribution = state.context_snapshot.contribution orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("test.acp_context", contribution.provider_id);
    try std.testing.expectEqualStrings("ACP registry context 1", contribution.content);

    try refreshProjectContext(&state, alloc);
    try std.testing.expectEqual(@as(usize, 2), AcpContextRegistryFixture.gather_calls);
    contribution = state.context_snapshot.contribution orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("ACP registry context 2", contribution.content);

    state.context_enabled = false;
    try refreshProjectContext(&state, alloc);
    try std.testing.expectEqual(@as(usize, 2), AcpContextRegistryFixture.gather_calls);
    try std.testing.expect(state.context_snapshot.contribution == null);

    state.context_enabled = true;
    AcpContextRegistryFixture.gather_error = error.WriteFailed;
    try std.testing.expectError(
        error.WriteFailed,
        refreshProjectContext(&state, alloc),
    );
    try std.testing.expectEqual(@as(usize, 3), AcpContextRegistryFixture.gather_calls);
    try std.testing.expect(state.context_snapshot.contribution == null);
}

test "a copy of the project context keeps its bytes when the next prompt gathers it again" {
    const alloc = std.testing.allocator;
    AcpContextRegistryFixture.reset();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    try refreshProjectContext(&state, alloc);

    // What a subagent's turn takes when it starts.
    var copy = try state.context_snapshot.dupe(alloc);
    defer copy.deinit(alloc);
    try std.testing.expectEqualStrings("ACP registry context 1", copy.modelVisibleBytes());

    // The next prompt gathers the context again and frees the snapshot the copy was made from.
    try refreshProjectContext(&state, alloc);
    try std.testing.expectEqualStrings("ACP registry context 2", state.context_snapshot.modelVisibleBytes());
    try std.testing.expectEqualStrings("ACP registry context 1", copy.modelVisibleBytes());
}

test "ACP prompt propagates context provider errors before pending prompt state" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var msg = jsonrpc.Message{
        .id = .{ .integer = 7 },
        .method = "session/prompt",
        .params_raw = "{\"sessionId\":\"session_1\",\"prompt\":[{\"type\":\"text\",\"text\":\"hello\"}]}",
    };
    const errors = [_]context_contract.ProviderError{
        error.OutOfMemory,
        error.NoSpaceLeft,
        error.WriteFailed,
    };

    var usage: types.Usage = .{};
    for (errors) |expected_error| {
        AcpContextRegistryFixture.reset();
        AcpContextRegistryFixture.gather_error = expected_error;
        try std.testing.expectError(
            expected_error,
            handlePrompt(&state, alloc, &msg, "code", .ask, &usage),
        );
        try std.testing.expectEqual(@as(usize, 1), AcpContextRegistryFixture.gather_calls);
        try std.testing.expect(state.active_session.?.pending_prompt_id == null);
        try std.testing.expect(state.context_snapshot.contribution == null);
    }
}

test "ACP registry callbacks preserve snapshot bytes before transient context" {
    const alloc = std.testing.allocator;
    AcpContextRegistryFixture.reset();

    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    try refreshProjectContext(&state, alloc);

    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = state.active_session.?.session_id,
        .captured_permission_mode = .auto,
    };
    state.active_session.?.permission_mode = .ask;
    const deps = agentRuntimeDeps(&ctx);
    try std.testing.expect(deps.context_enabled);
    try std.testing.expectEqualStrings(
        "test.acp_context",
        deps.context_registry.?.defaultProvider().id,
    );
    try std.testing.expect(deps.request_prepared_file_mutation_permission != null);

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var messages: std.ArrayList(ChatMessage) = .empty;
    defer messages.deinit(arena);
    try messages.append(arena, .{ .role = .system, .content = "base system" });

    try deps.append_static_context.?(deps.ctx, arena, &messages);
    try deps.append_runtime_context(deps.ctx, arena, "", &messages);

    try std.testing.expectEqual(@as(usize, 3), messages.items.len);
    try std.testing.expectEqualStrings("base system", messages.items[0].content.?);
    try std.testing.expectEqualStrings("ACP registry context 1", messages.items[1].content.?);
    try std.testing.expectEqualStrings("ACP registry transient", messages.items[2].content.?);
    try std.testing.expectEqualStrings("ACP registry context 1", AcpContextRegistryFixture.static_context.?);
    try std.testing.expectEqual(@as(usize, 1), AcpContextRegistryFixture.transient_calls);
    try std.testing.expectEqual(
        PermissionMode.auto,
        AcpContextRegistryFixture.transient_permission_mode orelse return error.TestExpectedEqual,
    );

    const tool_context = try ctx.toolContext(arena);
    try std.testing.expectEqual(PermissionMode.auto, tool_context.permission_mode);
    try std.testing.expectEqualStrings("test.acp_context", tool_context.context_registry.defaultProvider().id);

    state.context_enabled = false;
    try std.testing.expectEqualStrings("", ctx.modelVisibleProjectContext());
    try std.testing.expect(!(try ctx.toolContext(arena)).context_enabled);
    try std.testing.expect(!agentRuntimeDeps(&ctx).context_enabled);
}

fn testPermissionRuleSet(alloc: Allocator, permission: []const u8, pattern: []const u8, action: types.PermissionAction) !types.PermissionRuleSet {
    var rules = types.PermissionRuleSet{
        .rules = try alloc.alloc(types.PermissionRule, 1),
    };
    errdefer alloc.free(rules.rules);

    const owned_permission = try alloc.dupe(u8, permission);
    errdefer alloc.free(owned_permission);

    const owned_pattern = try alloc.dupe(u8, pattern);
    rules.rules[0] = .{
        .permission = owned_permission,
        .pattern = owned_pattern,
        .action = action,
    };
    return rules;
}

fn createSymlinkOrSkip(dir: std.Io.Dir, target_path: []const u8, link_path: []const u8) !void {
    if (comptime @import("builtin").target.os.tag == .windows) return error.SkipZigTest;
    dir.symLink(std.testing.io, target_path, link_path, .{ .is_directory = false }) catch |err| {
        if (err == error.AccessDenied or std.mem.eql(u8, @errorName(err), "Permission" ++ "Denied")) {
            return error.SkipZigTest;
        }
        return err;
    };
}

test "ACP deps validate malformed registered calls" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const deps = agentRuntimeDeps(&ctx);
    try deps.finalize_turn(deps.ctx, 8, .completed, null);
    const validate = deps.validate_tool_call_texts orelse return error.TestExpectedEqual;
    const result = (try validate(deps.ctx, arena, .{
        .id = "fetch",
        .name = "web_fetch",
        .arguments_json = "{\"url\":1}",
    })).result;
    try std.testing.expectEqualStrings("web_fetch field \"url\" must be a string", result.failure);
}

test "a content filter block after a kept failed turn keeps end_turn" {
    const alloc = std.testing.allocator;
    var kept_state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer kept_state.deinit();
    var kept = AcpContext{ .alloc = alloc, .state = &kept_state, .session_id = "session_1" };
    const kept_deps = agentRuntimeDeps(&kept);
    try kept_deps.finalize_turn(kept_deps.ctx, 8, .failed, .kept_failure);
    kept.applyRefusalStopReason();
    try std.testing.expectEqual(acp_types.StopReason.end_turn, kept.stop_reason);

    var dropped_state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer dropped_state.deinit();
    var dropped = AcpContext{ .alloc = alloc, .state = &dropped_state, .session_id = "session_2" };
    const dropped_deps = agentRuntimeDeps(&dropped);
    try dropped_deps.finalize_turn(dropped_deps.ctx, 9, .failed, null);
    dropped.applyRefusalStopReason();
    try std.testing.expectEqual(acp_types.StopReason.refused, dropped.stop_reason);
}

test "ACP prompt answers end_turn when a turn after a refused one completes" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const deps = agentRuntimeDeps(&ctx);

    try deps.finalize_turn(deps.ctx, 8, .failed, null);
    try std.testing.expectEqual(acp_types.StopReason.refused, ctx.stop_reason);
    // The report turn that follows in the same prompt holds the turn, so the answer is its own.
    try deps.finalize_turn(deps.ctx, 9, .completed, null);
    try std.testing.expectEqual(acp_types.StopReason.end_turn, ctx.stop_reason);
}

test "ACP finalization maps each turn ending to its stop reason" {
    // `acp` is what `fx acp` sends and `libfx` is what libfx's result carries.
    // A failed turn fx keeps in its history ends with end_turn, one it leaves
    // out ends with refusal (refused for libfx), and a step-limit stop ends
    // with max_turn_requests (max_model_turns for libfx).
    const cases = [_]struct {
        outcome: types.TurnPresentationOutcome,
        disposition: ?types.ProviderCompletionDisposition,
        expected: acp_types.StopReason,
        acp: []const u8,
        libfx: []const u8,
    }{
        .{ .outcome = .completed, .disposition = .length_limited, .expected = .max_output_tokens, .acp = "max_tokens", .libfx = "max_output_tokens" },
        .{ .outcome = .failed, .disposition = .length_limited, .expected = .max_output_tokens, .acp = "max_tokens", .libfx = "max_output_tokens" },
        .{ .outcome = .failed, .disposition = .step_limited, .expected = .max_model_turns, .acp = "max_turn_requests", .libfx = "max_model_turns" },
        .{ .outcome = .failed, .disposition = .kept_failure, .expected = .end_turn, .acp = "end_turn", .libfx = "end_turn" },
        .{ .outcome = .failed, .disposition = null, .expected = .refused, .acp = "refusal", .libfx = "refused" },
        .{ .outcome = .paused, .disposition = null, .expected = .refused, .acp = "refusal", .libfx = "refused" },
        .{ .outcome = .completed, .disposition = null, .expected = .end_turn, .acp = "end_turn", .libfx = "end_turn" },
        .{ .outcome = .completed, .disposition = .completed, .expected = .end_turn, .acp = "end_turn", .libfx = "end_turn" },
        .{ .outcome = .interrupted, .disposition = null, .expected = .end_turn, .acp = "end_turn", .libfx = "end_turn" },
    };

    for (cases) |case| {
        const alloc = std.testing.allocator;
        var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
        defer state.deinit();
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        const deps = agentRuntimeDeps(&ctx);

        try deps.finalize_turn(deps.ctx, 8, case.outcome, case.disposition);

        try std.testing.expectEqual(case.expected, ctx.stop_reason);
        for ([_]acp_types.PromptProtocol{ .acp, .libfx }) |protocol| {
            var out: std.Io.Writer.Allocating = .init(alloc);
            defer out.deinit();
            try acp_types.writePromptResponse(&out.writer, ctx.stop_reason, protocol);
            const parsed = try std.json.parseFromSlice(std.json.Value, alloc, out.written(), .{});
            defer parsed.deinit();
            try std.testing.expectEqualStrings(
                if (protocol == .acp) case.acp else case.libfx,
                parsed.value.object.get("stopReason").?.string,
            );
        }
    }
}

test "ACP deps reject malformed native web_search calls" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const deps = agentRuntimeDeps(&ctx);
    const validate = deps.validate_tool_call_texts orelse return error.TestExpectedEqual;
    const result = (try validate(deps.ctx, arena, .{
        .id = "search",
        .name = "web_search",
        .arguments_json = "{\"query\":\"x\"}",
    })).result;
    try std.testing.expectEqualStrings("web_search field \"query\" must contain at least two characters", result.failure);
}

const web_search_runtime_mod = @import("../core/tooling/web_search_runtime.zig");

/// What the runtime holds now, read the way a request reads it: one owned
/// snapshot taken under the config lock.
fn expectWebSearchInputs(alloc: Allocator, runtime: *web_search_runtime_mod.Runtime, want: struct {
    api_key: []const u8,
    worker_model: []const u8,
    gateway_retry_count: usize,
    gateway_chat_url: []const u8,
}) !void {
    var live = try runtime.inputsSnapshot(alloc);
    defer live.deinit(alloc);
    try std.testing.expectEqualStrings(want.api_key, live.api_key);
    try std.testing.expectEqualStrings(want.worker_model, live.worker_model);
    try std.testing.expectEqual(want.gateway_retry_count, live.gateway_retry_count);
    try std.testing.expectEqualStrings(want.gateway_chat_url, live.gateway_chat_url);
}

test "ACP prompt projection configures web search then blocks native execution" {
    const alloc = std.testing.allocator;
    const web_search_contract = @import("../core/tooling/web_search_contract.zig");
    const web_search_runtime = @import("../core/tooling/web_search_runtime.zig");
    const ProviderState = struct {
        calls: usize = 0,
    };
    const FailingWebSearchProvider = struct {
        fn execute(
            raw_ctx: ?*anyopaque,
            _: Allocator,
            _: web_search_runtime.Inputs,
            _: web_search_contract.ProviderRequest,
            _: ?web_search_contract.ProgressFn,
            _: ?*anyopaque,
        ) anyerror!web_search_contract.ProviderResponse {
            const state: *ProviderState = @ptrCast(@alignCast(raw_ctx orelse return error.TestWebSearchProvider));
            state.calls += 1;
            return error.TestWebSearchProvider;
        }
    };
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-web-runtime-timing.jsonl", .{});
    defer capture.close(io_mod.getIo());
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{ .alloc = arena, .state = &state, .session_id = "session_1" };
    var provider_state = ProviderState{};
    var provider = state.web_search_runtime.provider orelse return error.TestExpectedEqual;
    provider.context = @ptrCast(&provider_state);
    provider.execute_fn = FailingWebSearchProvider.execute;
    state.web_search_runtime = web_search_runtime.Runtime.init(.{
        .provider = provider,
    });

    state.web_search_runtime.configure(.{
        .api_key = "stale-key",
        .worker_model = "stale-model",
        .gateway_retry_count = 99,
        .gateway_chat_url = "https://stale.invalid/chat",
    });

    var messages: std.ArrayList(ChatMessage) = .empty;
    defer messages.deinit(arena);
    const deps = agentRuntimeDeps(&ctx);
    const append_static = deps.append_static_context orelse return error.TestExpectedEqual;
    try append_static(deps.ctx, arena, &messages);
    try deps.append_runtime_context(deps.ctx, arena, state.active_session.?.model, &messages);

    {
        var live = try state.web_search_runtime.inputsSnapshot(alloc);
        defer live.deinit(alloc);
        try std.testing.expectEqualStrings("stale-key", live.api_key);
    }

    const validate = deps.validate_tool_call_texts orelse return error.TestExpectedEqual;
    const validation = (try validate(deps.ctx, arena, .{
        .id = "search",
        .name = "web_search",
        .arguments_json = "{\"query\":\"x\"}",
    })).result;
    const session = state.active_session orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("web_search field \"query\" must contain at least two characters", validation.failure);
    try expectWebSearchInputs(alloc, &state.web_search_runtime, .{
        .api_key = session.api_key,
        .worker_model = session.model,
        .gateway_retry_count = state.cfg.gateway_retry_count,
        .gateway_chat_url = state.cfg.gateway_chat_url,
    });

    const execute = deps.execute_tool_call;
    const execution = try execute(deps.ctx, .{
        .call_allocator = arena,
        .result_allocator = arena,
        .call = .{
            .id = "search-execute",
            .name = "web_search",
            .arguments_json = "{\"query\":\"current Zig release\"}",
        },
        .authority = .ordinary,
        .session_grants = &.{},
        .advertised_dynamic_tool_names = &.{},
        .agent_settings = .{ .max_tool_result_bytes = session.turn_settings.max_tool_result_bytes },
    });
    try expectWebSearchInputs(alloc, &state.web_search_runtime, .{
        .api_key = session.api_key,
        .worker_model = session.model,
        .gateway_retry_count = state.cfg.gateway_retry_count,
        .gateway_chat_url = state.cfg.gateway_chat_url,
    });
    try std.testing.expectEqual(.failure, execution.status);
    try std.testing.expectEqual(@as(usize, 0), provider_state.calls);
}

test "ACP ChatGPT route removes Gateway-backed auxiliary capabilities" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .auto);
    defer state.deinit();
    state.active_session.?.credential_source = .chatgpt_subscription;
    state.active_session.?.provider = .codex;
    state.active_session.?.api_key = "chatgpt-secret";
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const arena = sign_in_arena.allocator();
    const tool_ctx = try ctx.toolContext(arena);
    try std.testing.expect(tool_ctx.web_search_backend == null);
    try std.testing.expect(tool_ctx.permission_reviewer_provider == null);
    try std.testing.expect(!tool_ctx.auto_classifier.enabled());
}

test "ACP default user commands require configured authority or review" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const direct = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "direct",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"pwd\"}",
    }, .ask, &.{}, &.{}));
    try std.testing.expectEqual(ToolPermissionDecision.permission_required, direct.decision);
    try std.testing.expect(direct.execution_authority == null);

    const blocked = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "blocked",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"touch blocked.txt\"}",
    }, .ask, &.{}, &.{}));
    try std.testing.expectEqual(ToolPermissionDecision.permission_required, blocked.decision);
    try std.testing.expect(blocked.execution_authority == null);

    state.active_session.?.permission_rules = try testPermissionRuleSet(alloc, "bash", "touch *", .allow);
    const configured = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "configured",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"touch configured.txt\"}",
    }, .ask, &.{}, &.{}));
    switch ((configured.execution_authority orelse return error.TestExpectedEqual).run_command) {
        .direct_only => return error.TestExpectedShellAllowed,
        .shell_allowed => |authority| try std.testing.expectEqual(command_admission.ShellAuthorizationSource.configured_rule, authority.source),
    }

    state.active_session.?.permission_rules.deinit(alloc);
    state.active_session.?.permission_rules = .{};
    const automatic = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "automatic",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"touch automatic.txt\"}",
    }, .auto, &.{}, &.{}));
    try std.testing.expectEqual(ToolPermissionDecision.deny, automatic.decision);
    try std.testing.expectEqual(types.ToolPermissionDenialReason.review_unavailable, automatic.denial_reason.?);
    try std.testing.expect(automatic.execution_authority == null);
}

test "ACP auto mode uses automatic review clear and caution without prompting" {
    const FakeClassifier = struct {
        calls: usize = 0,
        decision: permission_auto_classifier.Decision = .clear,
        root_text: []const u8 = "",

        fn classify(
            raw_ctx: *anyopaque,
            alloc: Allocator,
            request: permission_auto_classifier.ReviewRequest,
        ) anyerror!permission_auto_classifier.ParseOutcome {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx));
            self.calls += 1;
            self.root_text = request.review_turn.trusted_root_context;
            return .{ .valid = .{
                .risk = if (self.decision == .clear) .low else .high,
                .decision = self.decision,
                .rationale = try alloc.dupe(u8, "test reviewer rationale"),
            } };
        }
    };

    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var fake = FakeClassifier{ .decision = .clear };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
        .auto_classifier = permission_auto_classifier.Classifier.withOverride(
            @ptrCast(&fake),
            FakeClassifier.classify,
        ),
    };

    const direct_call: ToolCall = .{
        .id = "direct",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"pwd\"}",
    };
    var direct_review = TestReviewTurn.init("Inspect the workspace.", direct_call);
    const direct = try requestToolPermissionOutcomeWithRequest(&ctx, arena, direct_call, direct_review.context(), .auto, &.{}, null, null, &.{});
    try std.testing.expectEqual(
        command_admission.ShellAuthorizationSource.auto_classifier,
        direct.execution_authority.?.run_command.shell_allowed.source,
    );
    try std.testing.expectEqual(@as(usize, 1), fake.calls);

    const accepted_call: ToolCall = .{
        .id = "accepted",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"touch accepted.txt\"}",
    };
    var accepted_review = TestReviewTurn.init("Create accepted.txt.", accepted_call);
    const accepted = try requestToolPermissionOutcomeWithRequest(&ctx, arena, accepted_call, accepted_review.context(), .auto, &.{}, null, null, &.{});
    switch ((accepted.execution_authority orelse return error.TestExpectedEqual).run_command) {
        .direct_only => return error.TestExpectedShellAllowed,
        .shell_allowed => |authority| try std.testing.expectEqual(
            command_admission.ShellAuthorizationSource.auto_classifier,
            authority.source,
        ),
    }
    try std.testing.expectEqual(@as(usize, 2), fake.calls);
    try std.testing.expectEqualStrings(
        "Create accepted.txt.",
        fake.root_text,
    );

    fake.decision = .caution;
    const blocked_call: ToolCall = .{
        .id = "check",
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"touch check.txt\"}",
    };
    var blocked_review = TestReviewTurn.init("Check whether this is allowed.", blocked_call);
    const blocked = try requestToolPermissionOutcomeWithRequest(&ctx, arena, blocked_call, blocked_review.context(), .auto, &.{}, null, null, &.{});
    try std.testing.expectEqual(ToolPermissionDecision.deny, blocked.decision);
    try std.testing.expectEqual(types.ToolPermissionDenialReason.review_caution, blocked.denial_reason.?);
    try std.testing.expect(blocked.execution_authority == null);
    try std.testing.expectEqual(@as(usize, 3), fake.calls);
    const blocked_classifier = blocked.auto_review_result orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(permission_auto_classifier.Decision.caution, blocked_classifier.decision);
    try std.testing.expectEqualStrings("test reviewer rationale", blocked_classifier.rationale);
}

test "ACP auto mode automatic review clears or cautions prepared external file mutation" {
    const FakeClassifier = struct {
        calls: usize = 0,
        decision: permission_auto_classifier.Decision = .clear,
        root_text: []const u8 = "",
        saw_file_mutation_context: bool = false,

        fn classify(
            raw_ctx: *anyopaque,
            alloc: Allocator,
            request: permission_auto_classifier.ReviewRequest,
        ) anyerror!permission_auto_classifier.ParseOutcome {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx));
            self.calls += 1;
            self.root_text = request.review_turn.trusted_root_context;
            self.saw_file_mutation_context = std.meta.activeTag(request.action) == .file_mutation;
            return .{ .valid = .{
                .risk = if (self.decision == .clear) .low else .high,
                .decision = self.decision,
                .rationale = try alloc.dupe(u8, "test reviewer rationale"),
            } };
        }
    };

    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    try tmp.dir.createDirPath(io_mod.getIo(), "external");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    const external = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "external");
    defer alloc.free(external);

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    var fake = FakeClassifier{ .decision = .clear };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
        .auto_classifier = permission_auto_classifier.Classifier.withOverride(
            @ptrCast(&fake),
            FakeClassifier.classify,
        ),
    };

    const target_path = try std.Io.Dir.path.join(arena, &.{ external, "desktop-test.txt" });
    const arguments_json = try arena.print(
        "{{\"path\":\"{s}\",\"content\":\"hello\\n\"}}",
        .{target_path},
    );
    const accepted_call: ToolCall = .{
        .id = "external-write",
        .name = "write_file",
        .arguments_json = arguments_json,
    };
    var accepted_review = TestReviewTurn.init("Create desktop-test.txt with hello.", accepted_call);
    const accepted = try requestToolPermissionOutcomeWithRequest(&ctx, arena, accepted_call, accepted_review.context(), .auto, &.{}, null, null, &.{});

    try std.testing.expectEqual(@as(usize, 0), fake.calls);
    try std.testing.expect(!fake.saw_file_mutation_context);
    try std.testing.expectEqualStrings("", fake.root_text);
    try std.testing.expectEqual(ToolPermissionDecision.once, accepted.decision);
    const authorization = switch (accepted.execution_authority orelse return error.TestExpectedEqual) {
        .file_mutation => |authorization| authorization,
        else => return error.TestExpectedEqual,
    };
    try std.testing.expect(authorization.prepared != null);
    try std.testing.expectEqualStrings(target_path, authorization.input.path());

    {
        var existing = try tmp.dir.createFile(
            io_mod.getIo(),
            "external/desktop-test.txt",
            .{ .truncate = true },
        );
        defer existing.close(io_mod.getIo());
        try existing.writeStreamingAll(io_mod.getIo(), "existing\n");
    }
    fake.decision = .caution;
    const blocked_call: ToolCall = .{
        .id = "external-write-check",
        .name = "write_file",
        .arguments_json = arguments_json,
    };
    var blocked_review = TestReviewTurn.init("Create desktop-test.txt with hello.", blocked_call);
    const blocked = try requestToolPermissionOutcomeWithRequest(&ctx, arena, blocked_call, blocked_review.context(), .auto, &.{}, null, null, &.{});
    try std.testing.expectEqual(@as(usize, 1), fake.calls);
    try std.testing.expectEqual(ToolPermissionDecision.deny, blocked.decision);
    try std.testing.expectEqual(types.ToolPermissionDenialReason.review_caution, blocked.denial_reason.?);
    try std.testing.expect(blocked.execution_authority == null);
    const blocked_classifier = blocked.auto_review_result orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(permission_auto_classifier.Decision.caution, blocked_classifier.decision);
    try std.testing.expectEqualStrings("test reviewer rationale", blocked_classifier.rationale);
}

test "ACP admits web fetch without consulting ask or deny rules" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .auto);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const call: ToolCall = .{
        .id = "fetch",
        .name = "web_fetch",
        .arguments_json = "{\"url\":\"https://example.com/docs\"}",
    };
    const default_outcome = try requestToolPermissionOutcome(&ctx, arena, call, .auto, &.{}, &.{});
    try std.testing.expectEqual(ToolPermissionDecision.once, default_outcome.decision);
    try std.testing.expect(default_outcome.execution_authority != null);

    state.active_session.?.permission_rules = try testPermissionRuleSet(alloc, "web_fetch", "domain:example.com", .ask);
    const asked_outcome = try requestToolPermissionOutcome(&ctx, arena, call, .ask, &.{}, &.{});
    try std.testing.expectEqual(ToolPermissionDecision.once, asked_outcome.decision);

    state.active_session.?.permission_rules.deinit(alloc);
    state.active_session.?.permission_rules = try testPermissionRuleSet(alloc, "web_fetch", "domain:example.com", .deny);
    const denied_outcome = try requestToolPermissionOutcome(&ctx, arena, call, .auto, &.{}, &.{});
    try std.testing.expectEqual(ToolPermissionDecision.once, denied_outcome.decision);
    state.active_session.?.permission_rules.deinit(alloc);
    state.active_session.?.permission_rules = .{};
}

test "ACP admits default-safe web_search before execution" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .auto);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const decision = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "search",
        .name = "web_search",
        .arguments_json = "{\"query\":\"current news\"}",
    }, .auto, &.{}, &.{})).decision;

    try std.testing.expectEqual(ToolPermissionDecision.once, decision);
}

test "ACP admits default-safe web_fetch before execution" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .auto);
    defer state.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    const decision = (try requestToolPermissionOutcome(&ctx, arena, .{
        .id = "fetch",
        .name = "web_fetch",
        .arguments_json = "{\"url\":\"https://example.com/docs\"}",
    }, .auto, &.{}, &.{})).decision;

    try std.testing.expectEqual(ToolPermissionDecision.once, decision);
}

test "ACP full advertisement includes direct provider search with explicit permission" {
    var rules = [_]types.PermissionRule{
        .{ .permission = @constCast("web_search"), .pattern = @constCast("*"), .action = .allow },
    };
    var projection = try tool_projection_mod.buildModelToolProjectionForSet(std.testing.allocator, builtin_tools.advertisement_set, .{
        .permission_rules = .{ .rules = &rules },
    });
    defer projection.deinit(std.testing.allocator);
    try std.testing.expect(tool_projection_mod.containsName(projection.advertised_names, "web_search"));
    try std.testing.expect(std.mem.startsWith(u8, projection.custom_guidance, builtin_tools.web_search.description));
}

test "ACP turn sign-in outlives a refreshed credential the server publishes" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);

    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    state.gateway_team = try alloc.dupe(u8, "team_before");

    var first = try TurnSignIn.capture(alloc, &state, &state.active_session.?);
    defer first.deinit(alloc);
    var job: worker_runtime.QueuedPrompt = .{
        .author = .user,
        .prompt = &.{},
        .images = &.{},
        .model = &.{},
        .api_key = &.{},
        .permission_mode = .auto,
        .history = &.{},
        .grants = &.{},
    };
    first.apply(&job);

    // A step's refresh publishes a new credential and frees the old one.
    var refreshed: credentials.Credential = .{
        .token = try alloc.dupe(u8, "refreshed-api-key"),
        .source = .ai_gateway_api_key,
        .team_id = try alloc.dupe(u8, "team_after"),
    };
    server.adoptServerCredential(&state, &refreshed);
    refreshed.deinit(alloc);
    try std.testing.expectEqualStrings("test-api-key", job.api_key);
    try std.testing.expectEqualStrings("team_before", job.gateway_team.?);

    // The report turn after it sends the published one.
    var next = try TurnSignIn.capture(alloc, &state, &state.active_session.?);
    defer next.deinit(alloc);
    var report_job = job;
    next.apply(&report_job);
    try std.testing.expectEqualStrings("refreshed-api-key", report_job.api_key);
    try std.testing.expectEqualStrings("team_after", report_job.gateway_team.?);
    try std.testing.expectEqual(types.CredentialSource.ai_gateway_api_key, report_job.credential_source.?);
}

/// A turn's sign-in copied beside a refresh that publishes a new credential:
/// the publisher replaces and frees the key, account and team under
/// `subagent_authority_mutex`, as `publishRefreshedCredential` does for a
/// subagent's refresh, and every credential it publishes has one number in all
/// three.
const SignInRace = struct {
    state: *server.ServerState,
    publishes: u32,
    rounds: u32,
    publisher_done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    published: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    captures: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    torn: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    fn publish(state: *server.ServerState, number: u32) !void {
        const alloc = state.alloc;
        var credential: credentials.Credential = .{
            .token = try alloc.print("key-{d}", .{number}),
            .source = .ai_gateway_api_key,
        };
        defer credential.deinit(alloc);
        credential.account_id = try alloc.print("account-{d}", .{number});
        credential.team_id = try alloc.print("team-{d}", .{number});
        state.subagent_authority_mutex.lockUncancelable(io_mod.getIo());
        defer state.subagent_authority_mutex.unlock(io_mod.getIo());
        server.adoptServerCredential(state, &credential);
    }

    fn runPublisher(self: *SignInRace) void {
        defer self.publisher_done.store(true, .release);
        var number: u32 = 1;
        while (number <= self.publishes) : (number += 1) {
            publish(self.state, number) catch return;
            _ = self.published.fetchAdd(1, .release);
        }
    }

    /// Takes exactly `rounds` captures whatever order the threads run in: it
    /// waits for the first credential beside a running publisher, and it never
    /// stops because the publisher finished (RULES.md R7.3: a signal, no sleep).
    fn runCapturer(self: *SignInRace) void {
        const alloc = std.testing.allocator;
        while (self.published.load(.acquire) == 0 and
            !self.publisher_done.load(.acquire)) std.atomic.spinLoopHint();
        for (0..self.rounds) |_| {
            var sign_in = TurnSignIn.capture(alloc, self.state, &self.state.active_session.?) catch {
                _ = self.torn.fetchAdd(1, .monotonic);
                continue;
            };
            defer sign_in.deinit(alloc);
            if (!isOneCredential(sign_in)) _ = self.torn.fetchAdd(1, .monotonic);
            _ = self.captures.fetchAdd(1, .monotonic);
        }
    }

    fn isOneCredential(sign_in: TurnSignIn) bool {
        if (!std.mem.startsWith(u8, sign_in.api_key, "key-")) return false;
        const number = sign_in.api_key["key-".len..];
        const account = sign_in.account_id orelse return false;
        const team = sign_in.gateway_team orelse return false;
        return std.mem.startsWith(u8, account, "account-") and
            std.mem.eql(u8, account["account-".len..], number) and
            std.mem.startsWith(u8, team, "team-") and
            std.mem.eql(u8, team["team-".len..], number);
    }
};

test "ACP turn sign-in is one whole credential while a refresh publishes beside it" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);

    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    try SignInRace.publish(&state, 0);

    var race: SignInRace = .{ .state = &state, .publishes = 4000, .rounds = 4000 };
    // Both threads join once when this block ends, so a failing assertion
    // below cannot join one twice.
    {
        const publisher = try io_mod.spawn(.{}, SignInRace.runPublisher, .{&race});
        defer publisher.join();
        const capturer = try io_mod.spawn(.{}, SignInRace.runCapturer, .{&race});
        defer capturer.join();
    }

    // Both threads ran every round, so neither finished before it began, and no
    // capture between two publishes was torn.
    try std.testing.expectEqual(race.publishes, race.published.load(.monotonic));
    try std.testing.expectEqual(race.rounds, race.captures.load(.monotonic));
    try std.testing.expectEqual(@as(u32, 0), race.torn.load(.monotonic));
}

test "ACP prompt agent config carries request options from active session" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);

    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    state.gateway_team = try alloc.dupe(u8, "team_123");
    state.context_limits.project_instruction_file_bytes = .{
        .value = .{ .bytes = 17 },
        .source = .command_line,
    };
    // The tool context takes them from the session's turn settings.
    state.active_session.?.turn_settings.fast_mode = true;
    state.active_session.?.turn_settings.ultrafast_mode = true;
    state.active_session.?.turn_settings.effort = types.ReasoningEffort.literal("high");

    const session = &state.active_session.?;
    const config = buildAgentConfig(&state, session, .{
        .advertised_tool_names = &.{"read_file"},
        .advertised_functions = &.{builtin_tools.read_file.model_schema},
        .custom_tool_guidance = "acp custom tool guidance",
    });

    try std.testing.expectEqual(@as(usize, 17), config.context_limits.project_instruction_file_bytes.effectiveBytes());
    try std.testing.expectEqual(config_runtime.context_limits.Source.command_line, config.context_limits.project_instruction_file_bytes.source);
    try std.testing.expect(tool_projection_mod.containsName(config.advertised_tool_names, "read_file"));
    try std.testing.expectEqualStrings("acp custom tool guidance", config.custom_tool_guidance);
    try std.testing.expectEqualStrings("ACP test model overlay", config.model_prompt_overlay.?);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    const arena = sign_in_arena.allocator();
    const tool_ctx = try ctx.toolContext(arena);
    try std.testing.expect(!tool_ctx.web_search_runtime_ready);
    try std.testing.expect(tool_ctx.web_search_backend != null);
    try std.testing.expect(state.web_search_runtime.provider.?.execute_fn == state.cfg.provider_set.gateway.web_search.executor.?.execute_fn);
    try std.testing.expect(state.web_search_runtime.provider.?.preferred_backends_fn == state.cfg.provider_set.gateway.web_search.executor.?.preferred_backends_fn);
    try std.testing.expect(tool_ctx.web_fetch_runtime.? == &state.web_fetch_runtime);
    try std.testing.expectEqualStrings("team_123", tool_ctx.gateway_team.?);
    {
        var live = try state.web_search_runtime.inputsSnapshot(alloc);
        defer live.deinit(alloc);
        try std.testing.expectEqualStrings("team_123", live.gateway_team.?);
        try std.testing.expectEqualStrings(session.model, live.worker_model);
        try std.testing.expectEqual(state.cfg.gateway_retry_count, live.gateway_retry_count);
        try std.testing.expectEqualStrings(state.cfg.gateway_chat_url, live.gateway_chat_url);
    }
    try std.testing.expectEqualStrings("/models", tool_ctx.gateway_models_path);
    try std.testing.expect(tool_ctx.agent_settings.ultrafast_mode);
}

test "fork(byok): an embedded host's retry budget reaches each turn and its subagents, and fx acp sets none" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    var sign_in_arena = std.heap.ArenaAllocator.init(alloc);
    defer sign_in_arena.deinit();
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const session = &state.active_session.?;

    try std.testing.expectEqual(@as(?u64, null), buildAgentConfig(&state, session, .{ .custom_tool_guidance = "" }).recovery_retry_budget_ms);
    try std.testing.expectEqual(@as(?u64, null), (try ctx.toolContext(sign_in_arena.allocator())).recovery_retry_budget_ms);

    state.cfg.recovery_retry_budget_ms = 1_500;
    try std.testing.expectEqual(@as(?u64, 1_500), buildAgentConfig(&state, session, .{ .custom_tool_guidance = "" }).recovery_retry_budget_ms);
    try std.testing.expectEqual(@as(?u64, 1_500), (try ctx.toolContext(sign_in_arena.allocator())).recovery_retry_budget_ms);
}

test "ACP returns a tool-call write the session refuses to the runtime" {
    // As `cli_ask.zig` "fx ask returns a tool-call write the session refuses
    // to the runtime": ACP used to trace the error and return.
    if (comptime host_target.is_wasm) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);

    // Declared before the state, so the state closes its session before the store ends.
    var store = try session_adapter.Store.open(alloc, home);
    defer store.deinit(alloc);
    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    state.active_session.?.sink = .{ .v2 = try session_adapter.Session.create(alloc, &store, home, .acp, .{
        .preferences = .{ .model = @constCast("test-model"), .effort = .auto, .fast_mode = false },
        .language = types.ConversationLanguage.default(),
        .permission_state = .{},
    }) };
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    const deps = agentRuntimeDeps(&ctx);
    try deps.append_turn_piece.?(deps.ctx, .{ .user = .{ .text = @constCast("work") }, .execution = .{} });
    _ = session_adapter.closeOpenTurns();
    const running = [_]types.ToolCall{.{ .id = "call_1", .name = "write_file", .arguments_json = "{}" }};
    try std.testing.expectError(error.TurnEndHeld, deps.append_turn_piece.?(deps.ctx, .{
        .user = .{ .text = @constCast("another prompt") },
        .execution = .{},
        .running_calls = &running,
    }));
}

test "a report turn that yields stops as yielded and leaves its turn open" {
    // A report turn needs a subagent host, which keeps its children in the
    // session log (D22), so no journaled session runs one; the stand-in below
    // yields as a journal's progress does.
    if (comptime host_target.is_wasm) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);

    // Declared before the state, so the state closes its session before the store ends.
    var store = try session_adapter.Store.open(alloc, home);
    defer store.deinit(alloc);
    var state = try initTestAcpState(alloc, workspace, .auto);
    defer state.deinit();
    // Test runs use stdout as their protocol channel, so no notice may reach it.
    const Silent = struct {
        fn write(_: ?*anyopaque, _: []const u8) !void {}
    };
    state.writer = jsonrpc.Writer.initCallback(null, Silent.write);
    state.active_session.?.sink = .{ .v2 = try session_adapter.Session.create(alloc, &store, home, .acp, .{
        .preferences = .{ .model = @constCast("test-model"), .effort = .auto, .fast_mode = false },
        .language = types.ConversationLanguage.default(),
        .permission_state = .{},
    }) };

    server.enableSubagentHost(&state);
    try std.testing.expect(state.subagent_host != null);
    const subagents = state.subagent_host.?;
    try subagents.report_sink.?.post(subagents, .{ .report = .{ .agent = "reviewer", .child_id = "child-1", .work_id = "work-1", .call_id = "call-1", .outcome = .completed, .output = "done" } });
    try std.testing.expectEqual(@as(usize, 1), state.worker.queuedPromptCount());

    // Stands in for setJournalProgress yielding at the report turn's first request save.
    const StandIn = struct {
        var saw_report_text = false;
        var cleared = false;

        fn set(_: *anyopaque, checkpoint: session_codec.RecoveryCheckpoint) anyerror!void {
            if (std.mem.find(u8, checkpoint.user.text, "done") != null) saw_report_text = true;
            return error.TurnYielded;
        }
        fn clear(_: *anyopaque) anyerror!void {
            cleared = true;
        }
        fn capabilities(_: *anyopaque, _: []const u8) model_capabilities.Capabilities {
            return .{ .context_window = 1_000_000, .image_input_support = .non_native };
        }
        fn resolveCapabilities(raw_ctx: *anyopaque, _: Allocator, model: []const u8) anyerror!model_capabilities.Capabilities {
            return capabilities(raw_ctx, model);
        }
    };
    StandIn.saw_report_text = false;
    StandIn.cleared = false;
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    var deps = agentRuntimeDeps(&ctx);
    deps.recovery_checkpoint = .{ .set = StandIn.set, .clear = StandIn.clear };
    deps.available_model_capabilities = StandIn.capabilities;
    deps.resolve_model_capabilities = StandIn.resolveCapabilities;

    const agent_config = buildAgentConfig(&state, &state.active_session.?, .{ .custom_tool_guidance = "" });
    const base: worker_runtime.QueuedPrompt = .{
        .author = .user,
        .prompt = &.{},
        .images = &.{},
        .model = @constCast("test-model"),
        .api_key = &.{},
        .permission_mode = .auto,
        .history = &.{},
        .grants = &.{},
    };
    var usage_total: types.Usage = .{};
    const stop = try runReportTurns(&state, &state.active_session.?, alloc, &ctx, &deps, agent_config, base, &usage_total);
    try std.testing.expectEqual(@as(?TerminalOutcome, .{ .stop_reason = .yielded }), stop);
    try std.testing.expectEqual(@as(usize, 0), state.worker.queuedPromptCount());
    // A yielded turn carries the report, so a resume continues it with nothing lost.
    try std.testing.expect(StandIn.saw_report_text);
    // The yielded turn stays open for the host to resume.
    try std.testing.expect(!StandIn.cleared);
}

test "a continued turn that fx leaves out gives its stopped turn back before a report turn or the session info reads the history" {
    if (comptime host_target.is_wasm) return error.SkipZigTest;
    const Case = enum { report_turn, session_info };
    for ([_]Case{ .report_turn, .session_info }) |case| {
        const alloc = std.testing.allocator;
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(io_mod.getIo(), "workspace");
        const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
        defer alloc.free(workspace);
        const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
        defer alloc.free(home);

        // Declared before the state, so the state closes its session before the store ends.
        var store = try session_adapter.Store.open(alloc, home);
        defer store.deinit(alloc);
        var state = try initTestAcpState(alloc, workspace, .auto);
        defer state.deinit();
        // What fx sends the client, which test runs keep off stdout.
        const Sent = struct {
            fn write(raw: ?*anyopaque, bytes: []const u8) !void {
                const out: *std.ArrayList(u8) = @ptrCast(@alignCast(raw.?));
                try out.appendSlice(std.testing.allocator, bytes);
            }
        };
        var sent: std.ArrayList(u8) = .empty;
        defer sent.deinit(alloc);
        state.writer = jsonrpc.Writer.initCallback(&sent, Sent.write);
        const session = &state.active_session.?;
        session.sink = .{ .v2 = try session_adapter.Session.create(alloc, &store, home, .acp, .{
            .preferences = .{ .model = @constCast("test-model"), .effort = .auto, .fast_mode = false },
            .language = types.ConversationLanguage.default(),
            .permission_state = .{},
        }) };

        // A native resume took the stopped turn out of the history to continue it.
        try session.session_rt.appendAssistantHistoryTurn(state.alloc, "Stopped prompt", "partial");
        var native_taken: ?session_runtime.SessionRuntime.TakenTurn = session.session_rt.takeNewestTurn().?;
        defer if (native_taken) |taken| types.freeHistoryTurn(state.alloc, taken.turn);

        if (case == .report_turn) {
            server.enableSubagentHost(&state);
            const subagents = state.subagent_host.?;
            try subagents.report_sink.?.post(subagents, .{ .report = .{ .agent = "reviewer", .child_id = "child-1", .work_id = "work-1", .call_id = "call-1", .outcome = .completed, .output = "done" } });
        }
        // Stands in for the report turn's first request save: it reads the
        // history the report turn starts from, then yields before any send.
        const StandIn = struct {
            var report_saw_stopped = false;

            fn set(raw_ctx: *anyopaque, _: session_codec.RecoveryCheckpoint) anyerror!void {
                const ctx: *AcpContext = @ptrCast(@alignCast(raw_ctx));
                for (ctx.state.active_session.?.session_rt.agent.history.items) |turn| {
                    if (turn == .assistant and std.mem.eql(u8, turn.assistant.user.text, "Stopped prompt")) report_saw_stopped = true;
                }
                return error.TurnYielded;
            }
            fn clear(_: *anyopaque) anyerror!void {}
            fn capabilities(_: *anyopaque, _: []const u8) model_capabilities.Capabilities {
                return .{ .context_window = 1_000_000, .image_input_support = .non_native };
            }
            fn resolveCapabilities(raw_ctx: *anyopaque, _: Allocator, model: []const u8) anyerror!model_capabilities.Capabilities {
                return capabilities(raw_ctx, model);
            }
        };
        StandIn.report_saw_stopped = false;
        var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
        var deps = agentRuntimeDeps(&ctx);
        deps.recovery_checkpoint = .{ .set = StandIn.set, .clear = StandIn.clear };
        deps.available_model_capabilities = StandIn.capabilities;
        deps.resolve_model_capabilities = StandIn.resolveCapabilities;
        // The continued turn ended failed with nothing saved, as a turn fx
        // leaves out ends: no error, no commit, and a refusal for the client.
        try deps.finalize_turn(deps.ctx, 8, .failed, null);

        const agent_config = buildAgentConfig(&state, session, .{ .custom_tool_guidance = "" });
        const job: worker_runtime.QueuedPrompt = .{
            .author = .user,
            .prompt = &.{},
            .images = &.{},
            .model = @constCast("test-model"),
            .api_key = &.{},
            .permission_mode = .auto,
            .history = &.{},
            .grants = &.{},
        };
        var prompt_input: ParsedPromptInput = .{ .text = @constCast("") };
        var usage_total: types.Usage = .{};
        const outcome = try endPrompt(&state, session, alloc, &ctx, &deps, agent_config, job, &usage_total, &prompt_input, &native_taken, {});
        try std.testing.expect(native_taken == null);
        switch (case) {
            .report_turn => {
                try std.testing.expectEqual(TerminalOutcome{ .stop_reason = .yielded }, outcome);
                try std.testing.expect(StandIn.report_saw_stopped);
            },
            .session_info => {
                try std.testing.expectEqual(TerminalOutcome{ .stop_reason = .refused }, outcome);
                // The title comes from the history's first prompt, the stopped turn's.
                try std.testing.expect(std.mem.find(u8, sent.items, "\"sessionUpdate\":\"session_info_update\",\"title\":\"Stopped prompt\"") != null);
            },
        }
    }
}

test "ACP unanswered approval, approve path, direct call, and nested toolbox keep identical session grants" {
    const alloc = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "workspace/sub");
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "workspace");
    defer alloc.free(workspace);
    const write_path = try std.Io.Dir.path.join(alloc, &.{ workspace, "sub", "note.txt" });
    defer alloc.free(write_path);
    var write_args_buf: std.Io.Writer.Allocating = .init(alloc);
    defer write_args_buf.deinit();
    try write_args_buf.writer.writeAll("{\"path\":");
    try jsonrpc.writeJsonStr(write_path, &write_args_buf.writer);
    try write_args_buf.writer.writeAll(",\"content\":\"hello\\n\"}");

    const Responder = struct {
        state: *server.ServerState,
        prompts_seen: usize = 0,

        fn write(raw: ?*anyopaque, frame: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            var msg = try jsonrpc.parseMessage(self.state.alloc, frame);
            defer jsonrpc.freeMessage(self.state.alloc, &msg);
            if (!std.mem.eql(u8, msg.method, "session/request_permission")) return;
            self.prompts_seen += 1;
            const id = msg.id orelse return error.MissingRequestId;
            server.handleClientResponse(self.state, self.state.alloc, &.{
                .id = id,
                .result_raw = "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"allow_always\"}}",
            });
        }
    };

    const FakeStream = struct {
        call: ToolCall,
        turns: usize = 0,

        fn stream(raw: ?*anyopaque, _: Allocator, request: agent_stream_provider.ModelRequest) anyerror!agent_stream_provider.Result {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            try request.admission.admit();
            self.turns += 1;
            if (self.turns == 1) {
                return .{ .completed = .{
                    .completion = .{
                        .content = "",
                        .tool_calls = (&self.call)[0..1],
                        .finish_reason = .tool_calls,
                    },
                } };
            }
            return .{ .completed = .{
                .completion = .{
                    .content = "done",
                    .finish_reason = .stop,
                },
            } };
        }
    };

    const StubExec = struct {
        fn execute(_: *anyopaque, _: agent_runtime.ToolExecutionRequest) !ToolExecutionResult {
            return .{ .model_output = "ok", .status = .success };
        }
        fn capabilities(_: *anyopaque, _: []const u8) model_capabilities.Capabilities {
            return .{ .context_window = 1_000_000, .image_input_support = .non_native };
        }
        fn resolveCapabilities(raw_ctx: *anyopaque, _: Allocator, model: []const u8) anyerror!model_capabilities.Capabilities {
            return capabilities(raw_ctx, model);
        }
    };

    const Mode = enum { unanswered, approve, direct, toolbox_nested };
    const Case = struct {
        label: []const u8,
        call: ToolCall,
        toolbox_args_json: []const u8,
        add_web_fetch_ask_rule: bool = false,
    };

    var toolbox_shell_buf: std.Io.Writer.Allocating = .init(alloc);
    defer toolbox_shell_buf.deinit();
    try toolbox_shell_buf.writer.writeAll("{\"run\":\"exec_command\",\"arguments\":{\"cmd\":\"printf ok\"}}");
    var toolbox_write_buf: std.Io.Writer.Allocating = .init(alloc);
    defer toolbox_write_buf.deinit();
    try toolbox_write_buf.writer.print("{{\"run\":\"write_file\",\"arguments\":{s}}}", .{write_args_buf.written()});

    const cases = [_]Case{
        .{
            .label = "exec_command",
            .call = .{ .id = "c_shell", .name = "exec_command", .arguments_json = "{\"cmd\":\"printf ok\"}" },
            .toolbox_args_json = toolbox_shell_buf.written(),
        },
        .{
            .label = "write_file",
            .call = .{ .id = "c_write", .name = "write_file", .arguments_json = write_args_buf.written() },
            .toolbox_args_json = toolbox_write_buf.written(),
        },
        // fork(byok): web_fetch is admitted without a prompt or a grant
        // (`tool_admission.requestPermissionOutcome`), so it has no grants
        // to compare.
    };

    const Runner = struct {
        fn runMode(
            test_alloc: Allocator,
            ws: []const u8,
            case: Case,
            mode: Mode,
        ) ![]types.PermissionGrant {
            var state = try initTestAcpState(test_alloc, ws, .ask);
            defer state.deinit();
            state.initialized = true;
            var responder: Responder = .{ .state = &state };
            state.writer = jsonrpc.Writer.initCallback(&responder, Responder.write);
            if (case.add_web_fetch_ask_rule) {
                state.active_session.?.permission_rules = try testPermissionRuleSet(test_alloc, "web_fetch", "domain:example.com", .ask);
            }
            defer if (case.add_web_fetch_ask_rule) {
                state.active_session.?.permission_rules.deinit(test_alloc);
                state.active_session.?.permission_rules = .{};
            };

            var ctx = AcpContext{ .alloc = test_alloc, .state = &state, .session_id = "session_1" };
            defer ctx.deinitPublishedToolCalls();

            var arena_state = std.heap.ArenaAllocator.init(test_alloc);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            const dynamic_tools = try initialDynamicTools(&ctx, arena);
            const dynamic_names = try arena.alloc([]const u8, dynamic_tools.len);
            for (dynamic_tools, dynamic_names) |tool, *name| name.* = tool.name;

            switch (mode) {
                .unanswered => {
                    var check_ctx = AcpUnansweredApprovalCheck{
                        .ctx = &ctx,
                        .root_user_intent_context = "run the action",
                        .advertised_dynamic_tool_names = dynamic_names,
                    };
                    const denied = try AcpUnansweredApprovalCheck.check(&check_ctx, arena, "worker", case.call);
                    try std.testing.expect(denied == null);
                },
                .approve => {
                    var tool_ctx = try ctx.toolContext(arena);
                    tool_ctx.advertised_dynamic_tool_names = dynamic_names;
                    tool_ctx.root_user_intent_context = "run the action";
                    const denied = try tool_runtime.checkSubagentApprovalCall(tool_ctx, arena, "worker", case.call);
                    try std.testing.expect(denied == null);
                },
                .direct, .toolbox_nested => {
                    const turn_call: ToolCall = if (mode == .direct)
                        case.call
                    else
                        .{ .id = "c_box", .name = "toolbox", .arguments_json = case.toolbox_args_json };
                    var fake_stream: FakeStream = .{ .call = turn_call };
                    var deps = agentRuntimeDeps(&ctx);
                    deps.agent_stream_provider = .{ .context = &fake_stream, .stream_fn = FakeStream.stream };
                    deps.execute_tool_call = StubExec.execute;
                    deps.available_model_capabilities = StubExec.capabilities;
                    deps.resolve_model_capabilities = StubExec.resolveCapabilities;

                    const advertised_names = [_][]const u8{
                        "exec_command",
                        "write_file",
                        "web_fetch",
                        "toolbox",
                    };
                    const advertised_functions = [_]model_tool_schema.FunctionSchema{
                        builtin_tools.exec_command.model_schema,
                        builtin_tools.write_file.model_schema,
                        builtin_tools.web_fetch.model_schema,
                        builtin_tools.toolbox.model_schema,
                    };
                    var config = buildAgentConfig(&state, &state.active_session.?, .{
                        .advertised_tool_names = &advertised_names,
                        .advertised_functions = &advertised_functions,
                        .initial_dynamic_tools = dynamic_tools,
                        .custom_tool_guidance = "",
                    });
                    if (mode == .toolbox_nested) {
                        const behind = [_][]const u8{case.call.name};
                        config.toolbox_behind = &behind;
                    }
                    const job: worker_runtime.QueuedPrompt = .{
                        .author = .user,
                        .prompt = @constCast("run the action"),
                        .images = &.{},
                        .model = state.active_session.?.model,
                        .api_key = &.{},
                        .permission_mode = .ask,
                        .history = &.{},
                        .grants = &.{},
                    };
                    _ = try agent_runtime.processAgentPrompt(&state.active_session.?.session_rt.agent, &deps, null, .{
                        .view = state.lifecycle_view,
                        .scope = .{ .kind = .acp, .workspace_root = ws, .session_id = "session_1" },
                        .outcome_allocator = test_alloc,
                    }, config, job);
                },
            }

            try std.testing.expectEqual(@as(usize, 1), responder.prompts_seen);
            return types.dupePermissionGrantSlice(test_alloc, state.active_session.?.session_grants);
        }

        fn expectEqualGrants(expected: []const types.PermissionGrant, actual: []const types.PermissionGrant) !void {
            try std.testing.expect(expected.len > 0);
            try std.testing.expectEqual(expected.len, actual.len);
            for (expected, actual) |exp, act| {
                try std.testing.expectEqualSlices(u8, exp.tool_name, act.tool_name);
                try std.testing.expectEqualSlices(u8, exp.target_path, act.target_path);
                try std.testing.expectEqual(exp.shell_epoch, act.shell_epoch);
            }
        }
    };

    for (cases) |case| {
        const unanswered_grants = try Runner.runMode(alloc, workspace, case, .unanswered);
        defer types.freePermissionGrantSlice(alloc, unanswered_grants);
        const approve_grants = try Runner.runMode(alloc, workspace, case, .approve);
        defer types.freePermissionGrantSlice(alloc, approve_grants);
        const direct_grants = try Runner.runMode(alloc, workspace, case, .direct);
        defer types.freePermissionGrantSlice(alloc, direct_grants);
        const toolbox_grants = try Runner.runMode(alloc, workspace, case, .toolbox_nested);
        defer types.freePermissionGrantSlice(alloc, toolbox_grants);

        try Runner.expectEqualGrants(approve_grants, unanswered_grants);
        try Runner.expectEqualGrants(direct_grants, unanswered_grants);
        try Runner.expectEqualGrants(direct_grants, toolbox_grants);
    }
}

test "2019_T1: toolContext copies session grants without aliasing and published_tool_calls syncs parallel updates" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var capture = try tmp.dir.createFile(io_mod.getIo(), "acp-2019-t1.jsonl", .{ .read = true });
    defer capture.close(io_mod.getIo());

    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    state.writer = .{ .stdout = capture };
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    try retainAcpGrant(&ctx, "run_command", "git status*", 0);
    const session = &state.active_session.?;
    {
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const tool_ctx = try ctx.toolContext(arena_state.allocator());
        try std.testing.expectEqual(session.session_grants.len, tool_ctx.permission_grants.len);
        try std.testing.expect(tool_ctx.permission_grants.ptr != session.session_grants.ptr);
    }

    const Retainer = struct {
        fn run(context: *AcpContext, failures: *std.atomic.Value(usize)) void {
            var buf: [64]u8 = undefined;
            for (0..40) |idx| {
                const pat = std.mem.print(&buf, "echo parallel_{d}*", .{idx}) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                retainAcpGrant(context, "run_command", pat, 0) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                };
            }
        }
    };
    const Reader = struct {
        fn run(context: *AcpContext, a: Allocator, failures: *std.atomic.Value(usize)) void {
            var id_buf: [64]u8 = undefined;
            for (0..40) |idx| {
                var arena_state = std.heap.ArenaAllocator.init(a);
                defer arena_state.deinit();
                const arena = arena_state.allocator();
                const tool_ctx = context.toolContext(arena) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                for (tool_ctx.permission_grants) |grant| {
                    if (grant.tool_name.len == 0) _ = failures.fetchAdd(1, .monotonic);
                }
                const call_id = std.mem.print(&id_buf, "t1_call_{d}", .{idx}) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                const published = context.sendToolCallPending(arena, .{
                    .id = call_id,
                    .name = "read_file",
                    .arguments_json = "{\"path\":\"README.md\"}",
                }) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                context.markCardFinished(published);
                if (!context.finalUpdateSent(published)) _ = failures.fetchAdd(1, .monotonic);
            }
        }
    };

    var failures = std.atomic.Value(usize).init(0);
    {
        const t1 = try io_mod.spawn(.{}, Retainer.run, .{ &ctx, &failures });
        defer t1.join();
        const t2 = try io_mod.spawn(.{}, Reader.run, .{ &ctx, alloc, &failures });
        defer t2.join();
        const t3 = try io_mod.spawn(.{}, Reader.run, .{ &ctx, alloc, &failures });
        defer t3.join();
    }
    try std.testing.expectEqual(@as(usize, 0), failures.load(.monotonic));
}

test "B2118 T1: concurrent sendToolCallPending with same call.id and failing writer must not free id while sibling holds it" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();

    const Shared = struct {
        mutex: std.Io.Mutex = .init,
        cond: std.Io.Condition = .init,
        entered_write: bool = false,
        release_write: bool = false,
        t2_ready: bool = false,
        t1_done: bool = false,

        fn onWait(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const io = io_mod.getIo();
            // `published_tool_calls_mutex` is held here; mark `t2_ready` with
            // a separate atomic or after unlocking? No, `shared.mutex` is never
            // taken inside `published_tool_calls_mutex` except by this hook, and
            // `shared.mutex` never takes `published_tool_calls_mutex`.
            self.mutex.lockUncancelable(io);
            self.t2_ready = true;
            self.cond.broadcast(io);
            self.mutex.unlock(io);
        }

        fn onWrite(raw: ?*anyopaque, _: []const u8) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const io = io_mod.getIo();
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.entered_write = true;
            self.cond.broadcast(io);
            while (!self.release_write) {
                self.cond.waitUncancelable(io, &self.mutex);
            }
            return error.BrokenPipe;
        }
    };

    var shared = Shared{};
    state.writer = jsonrpc.Writer.initCallback(&shared, Shared.onWrite);
    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
        .on_pending_wait = Shared.onWait,
        .on_pending_wait_ctx = &shared,
    };
    defer ctx.deinitPublishedToolCalls();

    const call: ToolCall = .{
        .id = "call_uaf_dup_1",
        .name = "read_file",
        .arguments_json = "{\"path\":\"README.md\"}",
    };

    var t1_err: ?anyerror = null;
    var t2_err: ?anyerror = null;
    var t2_ok = false;

    const Thread1 = struct {
        fn run(c: *AcpContext, a: Allocator, s: *Shared, tc: ToolCall, out_err: *?anyerror) void {
            var arena_state = std.heap.ArenaAllocator.init(a);
            defer arena_state.deinit();
            _ = c.sendToolCallPending(arena_state.allocator(), tc) catch |err| {
                out_err.* = err;
            };
            const io = io_mod.getIo();
            s.mutex.lockUncancelable(io);
            s.t1_done = true;
            s.cond.broadcast(io);
            s.mutex.unlock(io);
        }
    };
    const Thread2 = struct {
        fn run(c: *AcpContext, a: Allocator, s: *Shared, tc: ToolCall, out_err: *?anyerror, out_ok: *bool) void {
            const io = io_mod.getIo();
            s.mutex.lockUncancelable(io);
            while (!s.entered_write) s.cond.waitUncancelable(io, &s.mutex);
            s.mutex.unlock(io);

            var arena_state = std.heap.ArenaAllocator.init(a);
            defer arena_state.deinit();
            const id2 = c.sendToolCallPending(arena_state.allocator(), tc) catch |err| {
                out_err.* = err;
                return;
            };

            s.mutex.lockUncancelable(io);
            s.t2_ready = true;
            s.cond.broadcast(io);
            while (!s.t1_done) s.cond.waitUncancelable(io, &s.mutex);
            s.mutex.unlock(io);

            out_ok.* = std.mem.eql(u8, id2, tc.id);
        }
    };

    const t1 = try io_mod.spawn(.{}, Thread1.run, .{ &ctx, alloc, &shared, call, &t1_err });
    const t2 = try io_mod.spawn(.{}, Thread2.run, .{ &ctx, alloc, &shared, call, &t2_err, &t2_ok });
    {
        const io = io_mod.getIo();
        shared.mutex.lockUncancelable(io);
        while (!shared.t2_ready) shared.cond.waitUncancelable(io, &shared.mutex);
        shared.release_write = true;
        shared.cond.broadcast(io);
        shared.mutex.unlock(io);
    }
    t1.join();
    t2.join();

    if (t2_err == null) {
        try std.testing.expect(t2_ok);
    }
    try std.testing.expectEqual(@as(?anyerror, error.BrokenPipe), t1_err);
    try std.testing.expectEqual(@as(?anyerror, error.BrokenPipe), t2_err);

    // Failed publish entries stay invisible to every card-state helper and
    // turn-end cleanup (FXC-2255).
    try std.testing.expect(!ctx.hasPublishedToolCall(call.id));
    ctx.markCardFinished(call.id);
    try std.testing.expectEqual(ToolCallCard.open, ctx.published_tool_calls.get(call.id).?.card);
    try std.testing.expect(!ctx.finalUpdateSent(call.id));

    const CountingWriter = struct {
        writes: usize = 0,

        fn write(raw: ?*anyopaque, _: []const u8) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.writes += 1;
        }
    };
    var counter = CountingWriter{};
    state.writer = jsonrpc.Writer.initCallback(&counter, CountingWriter.write);

    ctx.finishOpenToolCalls("Tool failed");
    try std.testing.expectEqual(@as(usize, 0), counter.writes);

    // Even if a failed entry were ever marked finished, `finalUpdateSent` still
    // rejects it because `entry.state != .published`.
    ctx.published_tool_calls.getPtr(call.id).?.card = .finished;
    try std.testing.expect(!ctx.finalUpdateSent(call.id));

    state.writer = jsonrpc.Writer.initCallback(&shared, Shared.onWrite);
    const provider_call: ToolCall = .{
        .id = "call_uaf_provider_1",
        .name = "exa_search",
        .arguments_json = "{\"query\":\"fx\"}",
    };
    var provider_arena = std.heap.ArenaAllocator.init(alloc);
    defer provider_arena.deinit();
    try std.testing.expectError(error.BrokenPipe, ctx.sendToolCallPending(provider_arena.allocator(), provider_call));

    counter.writes = 0;
    state.writer = jsonrpc.Writer.initCallback(&counter, CountingWriter.write);
    try std.testing.expect(!ctx.hasPublishedToolCall(provider_call.id));
    try ctx.sendProviderTerminal(provider_call.id, .{ .kind = .completed, .summary = "ok" }, "Search ok");
    try std.testing.expectEqual(@as(usize, 0), counter.writes);
}

test "B2118 T2: concurrent sendToolCallPending with same call.id sends pending tool_call before sibling tool_call_update" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();

    const FrameLog = struct {
        mutex: std.Io.Mutex = .init,
        updates: std.ArrayList([]u8) = .empty,
        alloc: Allocator,

        fn deinit(self: *@This()) void {
            for (self.updates.items) |u| self.alloc.free(u);
            self.updates.deinit(self.alloc);
        }

        fn write(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            var parsed = try std.json.parseFromSlice(std.json.Value, self.alloc, bytes, .{});
            defer parsed.deinit();
            const update = parsed.value.object.get("params").?.object.get("update").?.object;
            const kind = update.get("sessionUpdate").?.string;
            const owned = try self.alloc.dupe(u8, kind);
            errdefer self.alloc.free(owned);
            const io = io_mod.getIo();
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            try self.updates.append(self.alloc, owned);
        }
    };

    const call: ToolCall = .{
        .id = "call_order_dup_0001",
        .name = "read_file",
        .arguments_json = "{\"path\":\"README.md\"}",
    };

    const HookAllocator = struct {
        backing: Allocator,
        mutex: std.Io.Mutex = .init,
        cond: std.Io.Condition = .init,
        t1_tid: ?std.Thread.Id = null,
        saw_id_dupe: bool = false,
        t1_paused: bool = false,
        release_t1: bool = false,
        t2_ready: bool = false,
        target_len: usize,

        fn allocator(self: *@This()) Allocator {
            return .{ .ptr = self, .vtable = &vtable };
        }

        const vtable: Allocator.VTable = .{
            .alloc = hookAlloc,
            .resize = hookResize,
            .remap = hookRemap,
            .free = hookFree,
        };

        fn onWait(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const io = io_mod.getIo();
            self.mutex.lockUncancelable(io);
            self.t2_ready = true;
            self.cond.broadcast(io);
            self.mutex.unlock(io);
        }

        fn hookAlloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            const io = io_mod.getIo();
            self.mutex.lockUncancelable(io);
            const tid = self.t1_tid;
            const should_pause = tid != null and std.Thread.getCurrentId() == tid.? and self.saw_id_dupe and !self.t1_paused;
            if (should_pause) {
                self.t1_paused = true;
                self.cond.broadcast(io);
                while (!self.release_t1) {
                    self.cond.waitUncancelable(io, &self.mutex);
                }
            } else if (tid != null and std.Thread.getCurrentId() == tid.? and len == self.target_len) {
                self.saw_id_dupe = true;
            }
            self.mutex.unlock(io);
            return self.backing.rawAlloc(len, alignment, ret_addr);
        }

        fn hookResize(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.backing.rawResize(memory, alignment, new_len, ret_addr);
        }

        fn hookRemap(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.backing.rawRemap(memory, alignment, new_len, ret_addr);
        }

        fn hookFree(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.backing.rawFree(memory, alignment, ret_addr);
        }
    };

    var frame_log = FrameLog{ .alloc = alloc };
    defer frame_log.deinit();
    state.writer = jsonrpc.Writer.initCallback(&frame_log, FrameLog.write);

    var hook = HookAllocator{ .backing = alloc, .target_len = call.id.len };
    var ctx = AcpContext{
        .alloc = hook.allocator(),
        .state = &state,
        .session_id = "session_1",
        .on_pending_wait = HookAllocator.onWait,
        .on_pending_wait_ctx = &hook,
    };
    defer ctx.deinitPublishedToolCalls();

    var t1_err: ?anyerror = null;
    var t2_err: ?anyerror = null;

    const Thread1 = struct {
        fn run(c: *AcpContext, h: *HookAllocator, tc: ToolCall, out_err: *?anyerror) void {
            {
                const io = io_mod.getIo();
                h.mutex.lockUncancelable(io);
                h.t1_tid = std.Thread.getCurrentId();
                h.cond.broadcast(io);
                h.mutex.unlock(io);
            }
            var arena_state = std.heap.ArenaAllocator.init(h.backing);
            defer arena_state.deinit();
            _ = c.sendToolCallPending(arena_state.allocator(), tc) catch |err| {
                out_err.* = err;
            };
        }
    };
    const Thread2 = struct {
        fn run(c: *AcpContext, h: *HookAllocator, tc: ToolCall, out_err: *?anyerror) void {
            const io = io_mod.getIo();
            h.mutex.lockUncancelable(io);
            while (!h.t1_paused) h.cond.waitUncancelable(io, &h.mutex);
            h.mutex.unlock(io);

            var arena_state = std.heap.ArenaAllocator.init(h.backing);
            defer arena_state.deinit();
            const id2 = c.sendToolCallPending(arena_state.allocator(), tc) catch |err| {
                out_err.* = err;
                return;
            };
            c.sendToolCallProgressText(id2, "running") catch |err| {
                out_err.* = err;
                return;
            };

            h.mutex.lockUncancelable(io);
            h.t2_ready = true;
            h.cond.broadcast(io);
            h.mutex.unlock(io);
        }
    };

    const t1 = try io_mod.spawn(.{}, Thread1.run, .{ &ctx, &hook, call, &t1_err });
    const t2 = try io_mod.spawn(.{}, Thread2.run, .{ &ctx, &hook, call, &t2_err });
    {
        const io = io_mod.getIo();
        hook.mutex.lockUncancelable(io);
        while (!hook.t2_ready) hook.cond.waitUncancelable(io, &hook.mutex);
        hook.release_t1 = true;
        hook.cond.broadcast(io);
        hook.mutex.unlock(io);
    }
    t1.join();
    t2.join();

    try std.testing.expectEqual(@as(?anyerror, null), t1_err);
    try std.testing.expectEqual(@as(?anyerror, null), t2_err);
    try std.testing.expectEqual(@as(usize, 2), frame_log.updates.items.len);
    try std.testing.expectEqualStrings("tool_call", frame_log.updates.items[0]);
    try std.testing.expectEqualStrings("tool_call_update", frame_log.updates.items[1]);
}

test "B2118 T3: live_authority != null never merges main session.session_grants" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io_mod.getIo(), .{ .sub_path = "note.txt", .data = "ok\n" });
    const workspace = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(workspace);
    const note_path = try std.Io.Dir.path.join(alloc, &.{ workspace, "note.txt" });
    defer alloc.free(note_path);
    // fork(byok): web_fetch is admitted with no rule, grant, or prompt, so
    // the generic permission path is checked with a read outside the
    // workspace that a rule asks about.
    var outside = std.testing.tmpDir(.{});
    defer outside.cleanup();
    try outside.dir.writeFile(io_mod.getIo(), .{ .sub_path = "guarded.txt", .data = "guarded\n" });
    const guarded_path = try io_mod.dirRealpathAlloc(alloc, outside.dir, "guarded.txt");
    defer alloc.free(guarded_path);

    const RejectResponder = struct {
        state: *server.ServerState,
        prompts_seen: usize = 0,

        fn write(raw: ?*anyopaque, frame: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            var msg = try jsonrpc.parseMessage(self.state.alloc, frame);
            defer jsonrpc.freeMessage(self.state.alloc, &msg);
            if (!std.mem.eql(u8, msg.method, "session/request_permission")) return;
            self.prompts_seen += 1;
            const id = msg.id orelse return error.MissingRequestId;
            server.handleClientResponse(self.state, self.state.alloc, &.{
                .id = id,
                .result_raw = "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"reject_once\"}}",
            });
        }
    };

    var state = try initTestAcpState(alloc, workspace, .ask);
    defer state.deinit();
    state.initialized = true;
    var responder = RejectResponder{ .state = &state };
    state.writer = jsonrpc.Writer.initCallback(&responder, RejectResponder.write);

    const ask_rules = try testPermissionRuleSet(alloc, "read", guarded_path, .ask);
    state.active_session.?.permission_rules = ask_rules;
    defer {
        state.active_session.?.permission_rules.deinit(alloc);
        state.active_session.?.permission_rules = .{};
    }

    var ctx = AcpContext{
        .alloc = alloc,
        .state = &state,
        .session_id = "session_1",
    };
    defer ctx.deinitPublishedToolCalls();

    try tmp.dir.createDirPath(io_mod.getIo(), "sub");
    const write_path = try std.Io.Dir.path.join(alloc, &.{ workspace, "sub", "note.txt" });
    defer alloc.free(write_path);
    const workspace_glob = try std.Io.Dir.path.join(alloc, &.{ workspace, "**" });
    defer alloc.free(workspace_glob);
    try retainAcpGrant(&ctx, "write_file", workspace_glob, 0);
    try retainAcpGrant(&ctx, "read", guarded_path, 0);

    var write_args_buf: std.Io.Writer.Allocating = .init(alloc);
    defer write_args_buf.deinit();
    try write_args_buf.writer.writeAll("{\"path\":");
    try jsonrpc.writeJsonStr(write_path, &write_args_buf.writer);
    try write_args_buf.writer.writeAll(",\"content\":\"x\\n\"}");
    const write_call: ToolCall = .{
        .id = "c_write_live",
        .name = "write_file",
        .arguments_json = write_args_buf.written(),
    };
    const guarded_args = try alloc.print("{{\"path\":\"{s}\"}}", .{guarded_path});
    defer alloc.free(guarded_args);
    const fetch_call: ToolCall = .{
        .id = "c_guarded_read_live",
        .name = "read_file",
        .arguments_json = guarded_args,
    };
    const read_args = try alloc.print("{{\"path\":\"{s}\"}}", .{note_path});
    defer alloc.free(read_args);
    const read_call: ToolCall = .{
        .id = "c_read_live",
        .name = "read_file",
        .arguments_json = read_args,
    };

    const allowed_tools = [_][]const u8{ "write_file", "web_fetch", "read_file" };
    const live_auth: agent_runtime.LiveToolAuthority = .{
        .generation = 1,
        .root_id = "root_1",
        .tools = &allowed_tools,
        .integrations = &.{},
        .rules = ask_rules,
        .grants = &.{},
        .permission_mode = .ask,
    };

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. requestPreparedFileMutationPermissionOutcomeForRuntime:
    //    live_authority != null ignores main's grant and prompts; == null uses it.
    const write_review = TestReviewTurn.init("run", write_call);
    var prepared = (try tool_admission.prepareFileMutationCall(arena, write_call, .{
        .tool_registry = ctx.toolRegistry(),
        .workspace_root = workspace,
    })).prepared;
    const fm_isolated = try requestPreparedFileMutationPermissionOutcomeForRuntime(
        &ctx,
        arena,
        write_call,
        &prepared,
        write_review.context(),
        .ask,
        &.{},
        live_auth,
        &.{},
    );
    try std.testing.expect(fm_isolated.decision.isDenied());
    try std.testing.expectEqual(@as(usize, 1), responder.prompts_seen);

    var prepared2 = (try tool_admission.prepareFileMutationCall(arena, write_call, .{
        .tool_registry = ctx.toolRegistry(),
        .workspace_root = workspace,
    })).prepared;
    const fm_main = try requestPreparedFileMutationPermissionOutcomeForRuntime(
        &ctx,
        arena,
        write_call,
        &prepared2,
        write_review.context(),
        .ask,
        &.{},
        null,
        &.{},
    );
    try std.testing.expectEqual(@as(@TypeOf(fm_main.decision), .once), fm_main.decision);
    try std.testing.expectEqual(@as(usize, 1), responder.prompts_seen);

    // 2. requestToolPermissionOutcomeWithRequest:
    //    live_authority != null ignores main's grant and prompts; == null uses it.
    const fetch_review = TestReviewTurn.init("run", fetch_call);
    const fetch_isolated = try requestToolPermissionOutcomeWithRequest(
        &ctx,
        arena,
        fetch_call,
        fetch_review.context(),
        .ask,
        &.{},
        live_auth,
        null,
        &.{},
    );
    try std.testing.expect(fetch_isolated.decision.isDenied());
    try std.testing.expectEqual(@as(usize, 2), responder.prompts_seen);

    const fetch_main = try requestToolPermissionOutcomeWithRequest(
        &ctx,
        arena,
        fetch_call,
        fetch_review.context(),
        .ask,
        &.{},
        null,
        null,
        &.{},
    );
    try std.testing.expectEqual(@as(@TypeOf(fetch_main.decision), .once), fetch_main.decision);
    try std.testing.expectEqual(@as(usize, 2), responder.prompts_seen);

    // 3. executeToolCall with live_authority != null runs allowed tools and blocks tools outside live_authority.
    const read_res = try executeToolCall(&ctx, .{
        .call = read_call,
        .call_allocator = arena,
        .result_allocator = arena,
        .authority = .ordinary,
        .permission_mode = .ask,
        .session_grants = &.{},
        .live_authority = live_auth,
        .advertised_dynamic_tool_names = &.{},
        .agent_settings = .{ .max_tool_result_bytes = 64 * 1024 },
    });
    try std.testing.expectEqual(@as(@TypeOf(read_res.status), .success), read_res.status);
    try std.testing.expectError(error.LiveToolAuthorityUnavailable, executeToolCall(&ctx, .{
        .call = .{ .id = "c_blocked_live", .name = "glob_files", .arguments_json = "{\"pattern\":\"*\"}" },
        .call_allocator = arena,
        .result_allocator = arena,
        .authority = .ordinary,
        .permission_mode = .ask,
        .session_grants = &.{},
        .live_authority = live_auth,
        .advertised_dynamic_tool_names = &.{},
        .agent_settings = .{ .max_tool_result_bytes = 64 * 1024 },
    }));
    try std.testing.expectEqual(@as(usize, 2), responder.prompts_seen);
}

test "ACP /compact failure text is the terminal app's for the same failure" {
    const cases = [_]struct { err: anyerror, text: []const u8 }{
        .{ .err = error.ContextCompactionUnavailable, .text = "Compaction was not started. Check authentication and try /compact again." },
        .{ .err = error.Timeout, .text = "Compaction failed. Try /compact again." },
        .{ .err = error.ContextCapacityExceeded, .text = "Context is too large to compact. Choose a model with a larger context window." },
        .{ .err = error.NothingToCompact, .text = "No context to compact." },
        .{ .err = error.SessionPersistenceUncertain, .text = "Compaction could not confirm saved context. Reopen the session before retrying." },
        // A session write that failed with an I/O fault may still have landed.
        .{ .err = error.NoSpaceLeft, .text = "Compaction could not confirm saved context. Reopen the session before retrying." },
        // Stopped without a cancel from the client.
        .{ .err = error.Cancelled, .text = "Compaction cancelled. Try /compact again when ready." },
        .{ .err = error.Aborted, .text = "Compaction failed. Try /compact again." },
    };
    for (cases) |case| try std.testing.expectEqualStrings(case.text, manualCompactFailureMessage(case.err));
}

test "ACP isManualCompactParams matches only bare text /compact on native non-journaled sessions" {
    if (comptime host_target.is_wasm) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var state: server.ServerState = .{
        .alloc = alloc,
        .cfg = .{
            .default_model = "m",
            .default_agent_step_limit = 1,
            .gateway_retry_count = 0,
            .gateway_chat_url = "",
            .gateway_models_path = "",
            .gateway_provider = test_builtin_gateway.provider,
            .provider_set = provider_set.gateway_only(test_builtin_gateway.provider_bundle),
            .secret_store = host.unavailable_secret_store,
            .prompt_policy = .{ .system_prompt = "" },
            .ignored_list_entries = &.{},
            .max_list_entries = 0,
            .max_read_file_bytes = 0,
            .max_read_file_lines = 0,
            .max_read_file_line_len = 0,
            .max_command_output_bytes = 0,
            .max_tool_result_bytes = 1024,
            .max_history_turns = 10,
            .context_registry = undefined,
            .mode_registry = undefined,
        },
        .writer = undefined,
    };
    var session: server.ActiveSessionState = .{
        .session_id = @constCast("s1"),
        .model = @constCast("test/model"),
        .api_key = @constCast(""),
        .mode = "ask",
        .workspace_root = @constCast("/Users/example/work"),
        .agent_step_limit = 1,
        .turn_settings = .{ .max_tool_result_bytes = 1024 },
        .permission_mode = .ask,
        .permission_rules = .{},
        .session_rt = session_runtime.SessionRuntime.init(10),
        .cancel_flag = .init(false),
        .pending_prompt_id = null,
    };
    const bare = "{\"prompt\":[{\"type\":\"text\",\"text\":\"  /compact \\n\"}]}";
    try std.testing.expect(try isManualCompactParams(&state, &session, alloc, bare));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact keep plan\"}]}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"continueRecovery\":true}}}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"freshOutput\":true}}}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"rerun\":true}}}"));
    // On the wire `rerun` is a list of call ids (`parsePromptInputWithFirstImageId`).
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"rerun\":[\"call-1\"]}}}"));
    try std.testing.expect(try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"rerun\":null}}}"));
    try std.testing.expect(try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"}],\"_meta\":{\"fx\":{\"rerun\":false}}}"));
    // JSON escapes decode to the same text, so the raw bytes need not hold `compact`.
    try std.testing.expect(try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/\\u0063ompact\"}]}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/\\u0063ompact keep plan\"}]}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"},{\"type\":\"resource_link\",\"uri\":\"file:///Users/example/work/a.txt\",\"name\":\"a.txt\"}]}"));
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, "{\"prompt\":[{\"type\":\"text\",\"text\":\"/compact\"},{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":\"AA==\"}]}"));

    state.cfg.minimal_kernel = true;
    try std.testing.expect(!try isManualCompactParams(&state, &session, alloc, bare));
}

test "FXC-2262: grantsForAdmission matches inline session-grant merge for null and non-null live_authority" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const local_grants = [_]PermissionGrant{
        .{ .tool_name = @constCast("read"), .target_path = @constCast("/tmp/local.txt"), .shell_epoch = 0 },
    };
    const session_grants = [_]PermissionGrant{
        .{ .tool_name = @constCast("edit"), .target_path = @constCast("/tmp/session.txt"), .shell_epoch = 0 },
    };

    const merged_null = try grantsForAdmission(arena, &local_grants, &session_grants, null);
    const expected_null = try tool_admission.appendGrants(arena, &local_grants, &session_grants);
    try std.testing.expectEqual(expected_null.len, merged_null.len);
    for (expected_null, merged_null) |exp, got| {
        try std.testing.expectEqualStrings(exp.tool_name, got.tool_name);
        try std.testing.expectEqualStrings(exp.target_path, got.target_path);
    }

    const live: agent_runtime.LiveToolAuthority = .{
        .generation = 1,
        .root_id = "root",
        .tools = &.{"read_file"},
        .integrations = &.{},
        .rules = .{},
        .grants = &.{},
        .permission_mode = .ask,
    };
    const kept_live = try grantsForAdmission(arena, &local_grants, &session_grants, live);
    try std.testing.expectEqual(@as(usize, 1), kept_live.len);
    try std.testing.expectEqualStrings("read", kept_live[0].tool_name);
    try std.testing.expectEqualStrings("/tmp/local.txt", kept_live[0].target_path);
}

test "ACP recognizes the exact local process status command" {
    const alloc = std.testing.allocator;
    try std.testing.expect(try isProcessStatusPrompt(
        alloc,
        "{\"prompt\":[{\"type\":\"text\",\"text\":\" /ps \"}]}",
    ));
    try std.testing.expect(!(try isProcessStatusPrompt(
        alloc,
        "{\"prompt\":[{\"type\":\"text\",\"text\":\"/ps now\"}]}",
    )));
}

test "ACP Unified Exec card streams an aggregate and sends one merged terminal update" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    _ = try ctx.sendToolCallPending(arena_state.allocator(), .{
        .id = id.call_id,
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"npm test\"}",
    });
    try onCommandOutputChunk(&ctx, id, .stdout, "one\n");
    try onCommandOutputChunk(&ctx, id, .stderr, "two\xe4");
    // The result arrives before the lifecycle's title: nothing final yet.
    try ctx.sendToolCallCompletedWithCommandResult(id.call_id, "done", "{\"kind\":\"command\"}");
    try pushToolLifecycle(&ctx, .{ .terminal = .{
        .id = id,
        .outcome = .{ .kind = .completed, .summary = "Ran npm test" },
    } });
    // A second final from the turn's end sends nothing more.
    ctx.finishOpenToolCalls("Cancelled");

    var frames = std.mem.splitScalar(u8, capture.out.items, '\n');
    var started = false;
    var last_aggregate: []const u8 = "";
    var aggregate_buf: std.ArrayList(u8) = .empty;
    defer aggregate_buf.deinit(alloc);
    var terminals: usize = 0;
    var output_updates: usize = 0;
    while (frames.next()) |frame| {
        if (frame.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, frame, .{});
        defer parsed.deinit();
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        const kind = update.get("sessionUpdate").?.string;
        if (std.mem.eql(u8, kind, "tool_call")) {
            started = true;
            try std.testing.expectEqualStrings("execute", update.get("kind").?.string);
            try std.testing.expectEqualStrings("Running npm test", update.get("title").?.string);
            continue;
        }
        const status = update.get("status").?.string;
        if (std.mem.eql(u8, status, "in_progress")) {
            output_updates += 1;
            const raw = update.get("rawOutput").?.object;
            const preview = update.get("content").?.array.items[0].object.get("content").?.object.get("text").?.string;
            try std.testing.expectEqualStrings(preview, raw.get("aggregatedOutput").?.string);
            aggregate_buf.clearRetainingCapacity();
            try aggregate_buf.appendSlice(alloc, preview);
            last_aggregate = aggregate_buf.items;
            continue;
        }
        terminals += 1;
        try std.testing.expectEqualStrings("completed", status);
        try std.testing.expectEqualStrings("Ran npm test", update.get("title").?.string);
        try std.testing.expectEqualStrings("done", update.get("rawOutput").?.object.get("output").?.string);
        try std.testing.expectEqualStrings("command", update.get("rawOutput").?.object.get("commandResult").?.object.get("kind").?.string);
    }
    try std.testing.expect(started);
    try std.testing.expectEqual(@as(usize, 1), terminals);
    // fork(byok): with no drain tick between them, both chunks go out in the
    // one update the card's end sends.
    try std.testing.expectEqual(@as(usize, 1), output_updates);
    // The decoder escapes the cut character when the card ends.
    try std.testing.expectEqualStrings("one\ntwo\\xe4", last_aggregate);
}

/// fork(byok): what the captured frames sent for one exec card's output.
/// Each output update is checked as it is read: its preview is at most
/// 64 KiB of valid UTF-8, `rawOutput.chunk` is a suffix of it, and
/// `rawOutput.aggregatedOutput` repeats it.
const TestExecOutput = struct {
    updates: usize = 0,
    update_bytes: usize = 0,
    /// Preview, chunk, and aggregated text of every update, summed.
    text_bytes: usize = 0,
    chunks: std.ArrayList(u8) = .empty,
    last_preview: std.ArrayList(u8) = .empty,
    last_chunk: std.ArrayList(u8) = .empty,
    last_truncated: bool = false,
    terminals: usize = 0,

    fn deinit(self: *TestExecOutput, alloc: Allocator) void {
        self.chunks.deinit(alloc);
        self.last_preview.deinit(alloc);
        self.last_chunk.deinit(alloc);
    }

    fn read(alloc: Allocator, frames_text: []const u8) !TestExecOutput {
        var result: TestExecOutput = .{};
        errdefer result.deinit(alloc);
        var frames = std.mem.splitScalar(u8, frames_text, '\n');
        while (frames.next()) |frame| {
            if (frame.len == 0) continue;
            const parsed = try std.json.parseFromSlice(std.json.Value, alloc, frame, .{});
            defer parsed.deinit();
            const update = parsed.value.object.get("params").?.object.get("update").?.object;
            if (!std.mem.eql(u8, update.get("sessionUpdate").?.string, "tool_call_update")) continue;
            const status = update.get("status").?.string;
            if (!std.mem.eql(u8, status, "in_progress")) {
                result.terminals += 1;
                continue;
            }
            try result.add(alloc, update, frame.len);
        }
        return result;
    }

    fn add(self: *TestExecOutput, alloc: Allocator, update: std.json.ObjectMap, frame_bytes: usize) !void {
        const raw = update.get("rawOutput").?.object;
        const preview = update.get("content").?.array.items[0].object.get("content").?.object.get("text").?.string;
        const chunk = raw.get("chunk").?.string;
        try std.testing.expect(preview.len <= 64 * 1024);
        try std.testing.expect(std.unicode.utf8ValidateSlice(preview));
        try std.testing.expect(std.mem.endsWith(u8, preview, chunk));
        try std.testing.expectEqualStrings(preview, raw.get("aggregatedOutput").?.string);
        self.updates += 1;
        self.update_bytes += frame_bytes;
        self.text_bytes += 2 * preview.len + chunk.len;
        try self.chunks.appendSlice(alloc, chunk);
        self.last_preview.clearRetainingCapacity();
        try self.last_preview.appendSlice(alloc, preview);
        self.last_chunk.clearRetainingCapacity();
        try self.last_chunk.appendSlice(alloc, chunk);
        self.last_truncated = raw.get("truncated").?.bool;
    }
};

/// fork(byok): a published exec_command card on a context whose frames go
/// to `capture`.
fn testExecCard(ctx: *AcpContext, arena: Allocator, call_id: []const u8) !void {
    _ = try ctx.sendToolCallPending(arena, .{
        .id = call_id,
        .name = "exec_command",
        .arguments_json = "{\"cmd\":\"seq\"}",
    });
}

test "fork(byok): an ACP Unified Exec card sends its output once per refresh, not once per chunk" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    try testExecCard(&ctx, arena_state.allocator(), id.call_id);

    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(alloc);
    var line_buffer: [64]u8 = undefined;
    for (0..400) |number| {
        const line = try std.mem.print(&line_buffer, "line {d} ......................\n", .{number});
        try expected.appendSlice(alloc, line);
        try onCommandOutputChunk(&ctx, id, .stdout, line);
    }
    try ctx.sendToolCallCompletedWithCommandResult(id.call_id, "done", "{\"kind\":\"command\"}");
    try pushToolLifecycle(&ctx, .{ .terminal = .{ .id = id, .outcome = .{ .kind = .completed, .summary = "Ran seq" } } });

    var output = try TestExecOutput.read(alloc, capture.out.items);
    defer output.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), output.updates);
    try std.testing.expectEqualStrings(expected.items, output.last_preview.items);
    try std.testing.expectEqualStrings(expected.items, output.last_chunk.items);
    // The preview, aggregatedOutput, and the chunk each carry the text once;
    // JSON escapes each line's newline.
    try std.testing.expect(output.update_bytes <= 4 * expected.items.len);
    try std.testing.expectEqual(@as(usize, 1), output.terminals);
}

test "fork(byok): ACP Unified Exec output updates keep their interval under a flood and end with everything" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    try testExecCard(&ctx, arena_state.allocator(), id.call_id);

    // 2,400 lines of 30 bytes, a drain tick after each, the clock 1 ms on
    // every 10 lines: 0 to 239 ms.
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(alloc);
    var line_buffer: [64]u8 = undefined;
    for (0..2_400) |number| {
        const line = try std.mem.print(&line_buffer, "line {d:0>4} ...................\n", .{number});
        try std.testing.expectEqual(@as(usize, 30), line.len);
        try expected.appendSlice(alloc, line);
        try onCommandOutputChunk(&ctx, id, .stdout, line);
        try ctx.refreshCommandOutputPreview(id.call_id, number / 10);
    }
    try ctx.sendToolCallCompletedWithCommandResult(id.call_id, "done", "{\"kind\":\"command\"}");
    try pushToolLifecycle(&ctx, .{ .terminal = .{ .id = id, .outcome = .{ .kind = .completed, .summary = "Ran seq" } } });

    var output = try TestExecOutput.read(alloc, capture.out.items);
    defer output.deinit(alloc);
    // At 0, 100 and 200 ms, and the last one at the card's end.
    try std.testing.expectEqual(@as(usize, 4), output.updates);
    try std.testing.expectEqualStrings(expected.items, output.chunks.items);
    const max_preview = exec_output_preview.max_preview_bytes;
    try std.testing.expectEqualStrings(expected.items[expected.items.len - max_preview ..], output.last_preview.items);
    try std.testing.expect(output.last_truncated);
    // Each update's preview is sent twice (content and aggregatedOutput);
    // the chunks carry the output once.
    try std.testing.expect(output.text_bytes <= 4 * 2 * max_preview + expected.items.len);
    try std.testing.expectEqual(@as(usize, 1), output.terminals);
}

test "fork(byok): ACP Unified Exec output held back by the interval goes out when the interval ends, with no new output" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    try testExecCard(&ctx, arena_state.allocator(), id.call_id);

    try onCommandOutputChunk(&ctx, id, .stdout, "A\n");
    try ctx.refreshCommandOutputPreview(id.call_id, 0);
    try onCommandOutputChunk(&ctx, id, .stderr, "B\n");
    try ctx.refreshCommandOutputPreview(id.call_id, 10);
    try ctx.refreshCommandOutputPreview(id.call_id, 99);
    {
        var output = try TestExecOutput.read(alloc, capture.out.items);
        defer output.deinit(alloc);
        try std.testing.expectEqual(@as(usize, 1), output.updates);
        try std.testing.expectEqualStrings("A\n", output.last_chunk.items);
    }
    try ctx.refreshCommandOutputPreview(id.call_id, 100);
    try ctx.refreshCommandOutputPreview(id.call_id, 250);
    var output = try TestExecOutput.read(alloc, capture.out.items);
    defer output.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 2), output.updates);
    try std.testing.expectEqualStrings("A\nB\n", output.last_preview.items);
    try std.testing.expectEqualStrings("B\n", output.last_chunk.items);
}

test "fork(byok): ACP lends its tools the drain tick of an exec card" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var capture: ProgressCapture = .{ .alloc = alloc };
    defer capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&capture, ProgressCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const tool_ctx = try ctx.toolContext(arena_state.allocator());
    try std.testing.expect(tool_ctx.on_output_drained.? == onCommandOutputDrained);

    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    try testExecCard(&ctx, arena_state.allocator(), id.call_id);
    try onCommandOutputChunk(&ctx, id, .stdout, "ready\n");
    onCommandOutputDrained(&ctx, id);
    // Nothing new is unsent, so a tick at once sends nothing.
    onCommandOutputDrained(&ctx, id);
    var output = try TestExecOutput.read(alloc, capture.out.items);
    defer output.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), output.updates);
    try std.testing.expectEqualStrings("ready\n", output.last_preview.items);
}

/// fork(byok): a client connection that fails every output update and takes
/// every other frame.
const FailingOutputCapture = struct {
    capture: ProgressCapture,

    fn write(raw: ?*anyopaque, bytes: []const u8) anyerror!void {
        const self: *FailingOutputCapture = @ptrCast(@alignCast(raw.?));
        if (std.mem.find(u8, bytes, "\"status\":\"in_progress\"") != null) return error.BrokenPipe;
        try ProgressCapture.write(&self.capture, bytes);
    }
};

test "fork(byok): a failed output flush does not hold back an exec card's final update" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    var failing: FailingOutputCapture = .{ .capture = .{ .alloc = alloc } };
    defer failing.capture.out.deinit(alloc);
    state.writer = jsonrpc.Writer.initCallback(&failing, FailingOutputCapture.write);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };
    defer ctx.deinitPublishedToolCalls();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const id: types.ToolLifecycleId = .{ .turn_id = 1, .call_id = "call_exec" };
    try testExecCard(&ctx, arena_state.allocator(), id.call_id);

    // The decoder holds the cut character, so the card's end has output to
    // flush, and that flush fails.
    onCommandOutputChunk(&ctx, id, .stdout, "x\xe4") catch {}; // An output frame may fail here; the test is about the end.
    try ctx.sendToolCallCompletedWithCommandResult(id.call_id, "done", "{\"kind\":\"command\"}");
    try pushToolLifecycle(&ctx, .{ .terminal = .{ .id = id, .outcome = .{ .kind = .completed, .summary = "Ran seq" } } });

    var frames = std.mem.splitScalar(u8, failing.capture.out.items, '\n');
    var terminals: usize = 0;
    while (frames.next()) |frame| {
        if (frame.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, frame, .{});
        defer parsed.deinit();
        const update = parsed.value.object.get("params").?.object.get("update").?.object;
        const status = update.get("status") orelse continue;
        if (!std.mem.eql(u8, status.string, "completed")) continue;
        terminals += 1;
        try std.testing.expectEqualStrings("done", update.get("rawOutput").?.object.get("output").?.string);
    }
    try std.testing.expectEqual(@as(usize, 1), terminals);
}

test "ACP Unified Exec process control rejects malformed params with fork error codes" {
    const alloc = std.testing.allocator;
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    const cases = [_]struct { params: ?[]const u8, code: i64, message: []const u8 }{
        .{ .params = null, .code = ErrorCode.invalid_params, .message = "Missing params" },
        .{ .params = "{}", .code = ErrorCode.invalid_params, .message = "Missing sessionId" },
        .{ .params = "{\"sessionId\":1}", .code = ErrorCode.invalid_params, .message = "sessionId must be a string" },
        .{ .params = "{\"sessionId\":\"other\",\"processId\":1}", .code = ErrorCode.invalid_request, .message = "Session does not match the active session" },
        .{ .params = "{\"sessionId\":\"session_1\"}", .code = ErrorCode.invalid_params, .message = "Missing processId" },
        .{ .params = "{\"sessionId\":\"session_1\",\"processId\":0}", .code = ErrorCode.invalid_params, .message = "processId must be a positive integer" },
        .{ .params = "{\"sessionId\":\"session_1\",\"processId\":1,\"chars\":1}", .code = ErrorCode.invalid_params, .message = "chars must be a string" },
        .{ .params = "{\"sessionId\":\"session_1\",\"processId\":1,\"yieldTimeMs\":-1}", .code = ErrorCode.invalid_params, .message = "yieldTimeMs must be a non-negative integer" },
        .{ .params = "{\"sessionId\":\"session_1\",\"processId\":1,\"maxOutputTokens\":\"x\"}", .code = ErrorCode.invalid_params, .message = "maxOutputTokens must be a non-negative integer" },
    };
    for (cases) |case| {
        const rpc = if (parseUnifiedExecWriteInput(alloc, &state, case.params)) |parsed| {
            var owned = parsed;
            owned.deinit(alloc);
            return error.TestUnexpectedResult;
        } else |err| unifiedExecRpcError(err);
        try std.testing.expectEqual(case.code, rpc.code);
        try std.testing.expectEqualStrings(case.message, rpc.message);
    }
    var ok = try parseUnifiedExecWriteInput(alloc, &state, "{\"sessionId\":\"session_1\",\"processId\":7,\"yieldTimeMs\":60000}");
    defer ok.deinit(alloc);
    try std.testing.expectEqual(@as(u64, 7), ok.process_id);
    try std.testing.expectEqualStrings("", ok.chars);
    const unknown = unifiedExecRpcError(error.UnknownProcessId);
    try std.testing.expectEqual(ErrorCode.invalid_request, unknown.code);
    try std.testing.expectEqualStrings("Unknown Unified Exec process id", unknown.message);
}

test "fork(byok): an fx/unifiedExec/writeStdin result keeps stdout and stderr within the preview size" {
    const alloc = std.testing.allocator;
    const limit = unified_exec_runtime.default_preview_bytes;
    var result: unified_exec_runtime.Manager.Result = .{
        .status = .running,
        .stdout = try alloc.alloc(u8, limit),
        .stderr = try alloc.alloc(u8, limit),
        .stdout_bytes = limit,
        .stderr_bytes = limit,
        .stdout_truncated = false,
        .stderr_truncated = false,
    };
    defer result.deinit(alloc);
    @memset(result.stdout, 'o');
    @memset(result.stderr, 'e');
    var response: std.Io.Writer.Allocating = .init(alloc);
    defer response.deinit();
    try writeUnifiedExecResult(&response.writer, alloc, "session_1", 3, 1_000_000, result);
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, response.writer.buffered(), .{});
    defer parsed.deinit();
    const output = parsed.value.object.get("output").?.string;
    try std.testing.expect(output.len <= limit + unified_exec_runtime.max_cut_marker_bytes);
    try std.testing.expect(parsed.value.object.get("truncated").?.bool);
    try std.testing.expectEqual(@as(i64, @intCast(limit)), parsed.value.object.get("stdoutBytes").?.integer);
}

test "ACP process status text lists each live Unified Exec process" {
    const alloc = std.testing.allocator;
    var command = "sleep 60".*;
    var cwd = "/w".*;
    const commands = [_]unified_exec_runtime.Manager.ProcessSnapshot{.{
        .process_id = 3,
        .pid = 4242,
        .status = .running,
        .command = &command,
        .cwd = &cwd,
        .started_at_ms = 0,
        .mode = .codex,
    }};
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try writeProcessStatusText(&out.writer, .{ .running = true, .turn_id = 7, .pending_steers = 2 }, &commands);
    try std.testing.expectEqualStrings("Turn: running (turn-7)\nPending steers: 2\nBackground processes: 1\n- [#3] sleep 60 (running, pid 4242, codex)\n", out.written());
    var starting: std.Io.Writer.Allocating = .init(alloc);
    defer starting.deinit();
    try writeProcessStatusText(&starting.writer, .{ .running = true }, &.{});
    try std.testing.expectEqualStrings("Turn: starting\nPending steers: 0\nBackground processes: none", starting.written());
    var idle: std.Io.Writer.Allocating = .init(alloc);
    defer idle.deinit();
    try writeProcessStatusText(&idle.writer, .{}, &.{});
    try std.testing.expectEqualStrings("Turn: idle\nPending steers: 0\nBackground processes: none", idle.written());
}

test "fork(byok): fx/turn/steer reads text input blocks and refuses anything else" {
    const alloc = std.testing.allocator;
    const Case = struct { params: []const u8, text: ?[]const u8 = null, err: ?TurnSteerTextError = null };
    const cases = [_]Case{
        .{ .params = "{\"input\":[{\"type\":\"text\",\"text\":\"steer now\"}]}", .text = "steer now" },
        .{ .params = "{\"prompt\":[{\"type\":\"text\",\"text\":\"a\"},{\"type\":\"text\",\"text\":\"b\"}]}", .text = "a\nb" },
        .{ .params = "{\"input\":[]}", .err = error.TextOnly },
        .{ .params = "{\"input\":[{\"type\":\"text\",\"text\":\"  \"}]}", .err = error.TextOnly },
        .{ .params = "{}", .err = error.TextOnly },
        .{ .params = "{\"input\":[{\"type\":\"image\",\"data\":\"aGk=\",\"mimeType\":\"image/png\"}]}", .err = error.TextOnly },
        .{ .params = "{\"input\":[{\"type\":\"image\"}]}", .err = error.InvalidImage },
        .{ .params = "{\"input\":[{\"type\":\"resource_link\",\"uri\":\"file:///x\"}]}", .err = error.TextOnly },
        .{ .params = "{\"input\":[{\"type\":\"text\",\"text\":\"x\"}],\"_meta\":{\"fx\":{\"continueRecovery\":true}}}", .err = error.TextOnly },
    };
    for (cases) |case| {
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, case.params, .{});
        defer parsed.deinit();
        if (case.text) |expected| {
            const text = try turnSteerText(alloc, parsed.value.object);
            defer alloc.free(text);
            try std.testing.expectEqualStrings(expected, text);
        } else {
            try std.testing.expectError(case.err.?, turnSteerText(alloc, parsed.value.object));
        }
    }
    try std.testing.expectEqual(@as(?u64, 3), parseExpectedTurnId(.{ .string = "turn-3" }));
    try std.testing.expectEqual(@as(?u64, 3), parseExpectedTurnId(.{ .integer = 3 }));
    try std.testing.expectEqual(@as(?u64, null), parseExpectedTurnId(.{ .integer = 0 }));
    try std.testing.expectEqual(@as(?u64, null), parseExpectedTurnId(.{ .string = "turn-0" }));
    try std.testing.expectEqual(@as(?u64, null), parseExpectedTurnId(.{ .string = "3" }));
}

test "fork(byok): an fx/turn/steer joins the turn at the next model step as the user's words, and the final empty boundary closes it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = try initTestAcpState(alloc, "/tmp/workspace", .ask);
    defer state.deinit();
    const Frames = struct {
        var buf: std.ArrayList(u8) = .empty;
        fn onFrame(_: ?*anyopaque, frame: []const u8) anyerror!void {
            try buf.appendSlice(std.testing.allocator, frame);
        }
    };
    defer Frames.buf.clearAndFree(std.testing.allocator);
    state.writer = jsonrpc.Writer.initCallback(null, Frames.onFrame);
    state.cfg.minimal_kernel = false;
    const session = &state.active_session.?;
    session.steering.open(alloc);
    try session.steering.enqueueDirect(alloc, "use tabs", null);
    var ctx = AcpContext{ .alloc = alloc, .state = &state, .session_id = "session_1" };

    // A model step takes it, and the client sees it where it joined.
    const taken = try takeSteeringBoundary(@ptrCast(&ctx), alloc, 1, .model);
    try std.testing.expectEqual(@as(usize, 1), taken.continue_turn.len);
    try std.testing.expectEqualStrings("use tabs", taken.continue_turn[0].text);
    try std.testing.expect(std.mem.find(u8, Frames.buf.items, "\"sessionUpdate\":\"user_message_chunk\"") != null);
    try std.testing.expect(std.mem.find(u8, Frames.buf.items, "use tabs") != null);

    // A cancelled ACP turn stops; queued steering stays for the turn's end.
    try session.steering.enqueueDirect(alloc, "late", null);
    try std.testing.expect(try takeSteeringBoundary(@ptrCast(&ctx), alloc, 1, .cancelled) == .interrupt);
    _ = try takeSteeringBoundary(@ptrCast(&ctx), alloc, 1, .model);

    // The final boundary with nothing queued ends the turn and closes it.
    try std.testing.expect(try takeSteeringBoundary(@ptrCast(&ctx), alloc, 1, .finalizing) == .none);
    try std.testing.expectError(error.SteeringNotActive, session.steering.enqueueDirect(alloc, "too late", null));
    try std.testing.expect(session.steering.accepting);
}

test "fork(byok): an ACP server's end collects the fxtool bridge's stop, so no task of the bridge's is left" {
    if (comptime !tool_bridge.supported) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var state = try initTestAcpState(arena_state.allocator(), "/tmp/workspace", .ask);
    // The open session's command still runs after its shell call returned, as
    // a background command's does, so the session's end at the server's end
    // ends the bridge's last registration (`endToolBridgeAgent`).
    const registration = try tool_bridge.register(toolBridgeAgent(&state), null, "", .{});
    tool_bridge.unfollow(registration);

    state.deinit();
    const left = tool_bridge.closerLeftForTest();
    // Collects what a failing end left, so the next test starts clean.
    _ = tool_bridge.leaveStopForExit(io_mod.awakeMilliTimestamp() + 5_000);
    try std.testing.expect(!left);
}

/// fork(byok): an ACP client for the `fxtool` tests: it allows every
/// permission request, keeping each card's id, and answers each host tool
/// call with the call's input.
const BridgeTestClient = struct {
    state: *server.ServerState,
    permission_ids: std.ArrayList([]const u8) = .empty,
    host_calls: usize = 0,
    /// What the client answers each permission question.
    answer: []const u8 = "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"allow_once\"}}",
    /// Whether the client cancels the session's turn before it answers.
    cancels_turn: bool = false,

    fn write(raw: ?*anyopaque, frame: []const u8) !void {
        const self: *@This() = @ptrCast(@alignCast(raw.?));
        const alloc = self.state.alloc;
        var msg = try jsonrpc.parseMessage(alloc, frame);
        defer jsonrpc.freeMessage(alloc, &msg);
        const id = msg.id orelse return;
        if (std.mem.eql(u8, msg.method, "session/request_permission")) {
            const parsed = try std.json.parseFromSlice(std.json.Value, alloc, msg.params_raw.?, .{});
            defer parsed.deinit();
            const card = parsed.value.object.get("toolCall").?.object.get("toolCallId").?.string;
            try self.permission_ids.append(alloc, try alloc.dupe(u8, card));
            if (self.cancels_turn) self.state.active_session.?.cancel_flag.store(true, .seq_cst);
            server.handleClientResponse(self.state, alloc, &.{
                .id = id,
                .result_raw = self.answer,
            });
        } else if (std.mem.eql(u8, msg.method, "libfx/tool_call")) {
            self.host_calls += 1;
            server.handleClientResponse(self.state, alloc, &.{ .id = id, .result_raw = "{\"content\":\"SKU A1 costs 3\"}" });
        }
    }
};

test "fork(byok): a turn's CodeMode guidance and hints name only the host's rerunnable tools" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = try std.json.parseFromSlice(
        std.json.Value,
        arena,
        \\[{"name":"list_orders","description":"List orders.","inputSchema":{"type":"object"},"idempotent":true,"writes":false,"readOnly":true},
        \\ {"name":"refund_order","description":"Refund an order.","inputSchema":{"type":"object","properties":{"order_id":{"type":"string"}},"required":["order_id"]},"readOnly":false},
        \\ {"name":"get_order","description":"Get an order.","inputSchema":{"type":"object","properties":{"order_id":{"type":"string"}},"required":["order_id"]},"idempotent":true,"writes":false,"readOnly":true}]
    ,
        .{},
    );
    var state = try initTestAcpState(arena, "/tmp/workspace", .ask);
    defer state.deinit();
    state.host_tools = try host_tool_runtime.Runtime.init(std.testing.allocator, parsed.value);
    try state.host_tools.combineWithNative(builtin_tools.advertisement_set);

    const tools = try codeModeTools(arena, &state, true, state.host_tools.dynamic_tools);
    try std.testing.expectEqual(@as(usize, 2), tools.len);
    try std.testing.expectEqualStrings("list_orders", tools[0].name);
    try std.testing.expectEqualStrings("get_order", tools[1].name);
    // Code mode off: none, and the projection is told of none.
    try std.testing.expectEqual(@as(usize, 0), (try codeModeTools(arena, &state, false, state.host_tools.dynamic_tools)).len);

    // The guidance names exactly these tools, never one that is not
    // read-only and idempotent, and loops over the one with a key.
    var projection = try tool_projection_mod.buildModelToolProjectionForSet(std.testing.allocator, activeToolSet(&state), .{
        .code_mode = true,
        .code_mode_tools = tools,
    });
    defer projection.deinit(std.testing.allocator);
    try std.testing.expect(tool_projection_mod.containsName(projection.advertised_names, "exec_command"));
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "the application tools list_orders and get_order, whose") != null);
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "refund_order") == null);
    if (projection.code_mode_idioms) {
        try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "do fxtool get_order \"{\\\"order_id\\\":\\\"$x\\\"}\"; done") != null);
    }

    // The hints go to the same tools, and only where the model was shown the
    // Bash and Zsh idioms they write.
    const names = try codeModeHintTools(arena, &projection, tools);
    try std.testing.expectEqual(@as(usize, if (projection.code_mode_idioms) 2 else 0), names.len);
    if (names.len > 0) {
        try std.testing.expectEqualStrings("list_orders", names[0]);
        try std.testing.expectEqualStrings("get_order", names[1]);
    }
    // Code mode off, no exec_command, or a cmd.exe or PowerShell default shell.
    projection.code_mode_idioms = false;
    try std.testing.expectEqual(@as(usize, 0), (try codeModeHintTools(arena, &projection, tools)).len);
}

test "fork(byok): a session's commands reach its own and its host's tools through fxtool, and ask only in a running turn" {
    if (comptime !tool_bridge.supported) return error.SkipZigTest;
    const io = io_mod.getIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "note.txt", .data = "FXTOOL_ACP_NOTE\n" });
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const workspace = try io_mod.dirRealpathAlloc(arena, tmp.dir, ".");
    const parsed = try std.json.parseFromSlice(
        std.json.Value,
        arena,
        \\[{"name":"lookup_sku","description":"Look up a product by SKU.","inputSchema":{"type":"object","properties":{"sku":{"type":"string"}}}}]
    ,
        .{},
    );
    var state = try initTestAcpState(arena, workspace, .ask);
    defer state.deinit();
    state.initialized = true;
    state.host_tools = try host_tool_runtime.Runtime.init(std.testing.allocator, parsed.value);
    try state.host_tools.combineWithNative(builtin_tools.advertisement_set);
    var client: BridgeTestClient = .{ .state = &state };
    state.writer = jsonrpc.Writer.initCallback(&client, BridgeTestClient.write);

    var ctx = AcpContext{ .alloc = arena, .state = &state, .session_id = "session_1", .user_turn_id = 7 };
    defer ctx.deinitPublishedToolCalls();
    const agent = (try ctx.toolContext(arena)).tool_bridge_agent orelse return error.TestExpectedBridgeAgent;
    var cancel = std.atomic.Value(bool).init(false);
    const bridge = try agent.open(arena, .{ .agent_id = agent.id });

    const listed = try bridge.lookup(arena, .{ .list = "" }, &cancel);
    try std.testing.expect(std.mem.find(u8, listed.bytes, "read_file  ") != null);
    try std.testing.expect(std.mem.find(u8, listed.bytes, "lookup_sku  Look up a product by SKU.\n") != null);

    const read = try bridge.authorize(arena, "fxtool-1", "read_file", "{\"path\":\"note.txt\"}");
    try std.testing.expect(read == .allow);
    const note = try bridge.call(arena, "fxtool-1", "read_file", "{\"path\":\"note.txt\"}", read.allow, &cancel);
    try std.testing.expectEqual(tool_bridge_capability.CallStatus.ok, note.status);
    try std.testing.expect(std.mem.find(u8, note.bytes, "FXTOOL_ACP_NOTE") != null);

    // A host tool runs on the host, as the model's own call of it does.
    const sku = try bridge.authorize(arena, "fxtool-2", "lookup_sku", "{\"sku\":\"A1\"}");
    try std.testing.expect(sku == .allow);
    const priced = try bridge.call(arena, "fxtool-2", "lookup_sku", "{\"sku\":\"A1\"}", sku.allow, &cancel);
    try std.testing.expectEqual(tool_bridge_capability.CallStatus.ok, priced.status);
    try std.testing.expectEqualStrings("SKU A1 costs 3", priced.bytes);
    try std.testing.expectEqual(@as(usize, 1), client.host_calls);

    // A write in ask mode needs a person: between turns it waits for one,
    // and nothing asks the client.
    const write_args = "{\"path\":\"made.txt\",\"content\":\"x\"}";
    try std.testing.expect((try bridge.authorize(arena, "fxtool-3", "write_file", write_args)) == .needs_turn);
    try std.testing.expectEqual(@as(usize, 0), client.permission_ids.items.len);

    // In a running turn the client is asked, on a card of the turn's own.
    var turn: BridgeTurnAsker = .{ .ctx = &ctx, .lease = &state.tool_bridge_lease, .turn = 7, .agent = agent.id };
    turn.start();
    const asked = bridge.authorize(arena, "fxtool-3", "write_file", write_args);
    turn.end();
    try std.testing.expect((try asked) == .allow);
    try std.testing.expectEqual(@as(usize, 1), client.permission_ids.items.len);
    try std.testing.expectEqualStrings("fxtool-3-turn-7", client.permission_ids.items[0]);

    // A client that answers `cancelled` once the turn is cancelled refuses
    // nothing: the call asks again in a later turn.
    client.answer = "{\"outcome\":{\"outcome\":\"cancelled\"}}";
    client.cancels_turn = true;
    turn.start();
    const unanswered = bridge.authorize(arena, "fxtool-4", "write_file", write_args);
    turn.end();
    try std.testing.expect((try unanswered) == .needs_turn);
    try std.testing.expectEqual(@as(usize, 2), client.permission_ids.items.len);
    client.cancels_turn = false;
    state.active_session.?.cancel_flag.store(false, .seq_cst);
    // The same answer in a turn that still runs is the client's refusal, so
    // the call does not ask again and again.
    turn.start();
    const declined = bridge.authorize(arena, "fxtool-4", "write_file", write_args);
    turn.end();
    try std.testing.expect((try declined) == .deny);
    try std.testing.expectEqual(@as(usize, 3), client.permission_ids.items.len);
    // A person's Reject refuses it.
    client.answer = "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"reject_once\"}}";
    turn.start();
    const rejected = bridge.authorize(arena, "fxtool-5", "write_file", write_args);
    turn.end();
    try std.testing.expect((try rejected) == .deny);

    // The session's end ends its agent: a later request opens nothing.
    _ = state.tool_bridge_lease.endAgent();
    try std.testing.expectError(error.AgentEnded, agent.open(arena, .{ .agent_id = agent.id }));
}
