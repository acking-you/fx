const std = @import("std");
const observation = @import("observation.zig");
const types = @import("../../shared/types.zig");
const debug_trace = @import("../../shared/debug_trace.zig");
const io_mod = @import("../../shared/io.zig");
const diff = @import("../../output/diff.zig");
const tool_dispatch = @import("../../tooling/tool_dispatch.zig");
const tool_result_errors = @import("../../tooling/tool_result_errors.zig");
const result_store = @import("../../session/result_store.zig");

const code_mode_hint = @import("code_mode_hint.zig");
const runtime_config = @import("config.zig");
const runtime_execution_memory = @import("execution_memory.zig");
const runtime_deps = @import("deps.zig");
const runtime_interruption = @import("interruption.zig");
const runtime_parallel_execution = @import("parallel_execution.zig");
const runtime_telemetry = @import("telemetry.zig");
const runtime_tool_admission = @import("tool_admission.zig");
const runtime_tool_contracts = @import("tool_contracts.zig");
const runtime_tool_presentation = @import("tool_presentation.zig");

const Allocator = std.mem.Allocator;
const ChatMessage = types.ChatMessage;
const ToolCall = types.ToolCall;
const TraceContext = debug_trace.TraceContext;
const AgentRuntimeDeps = runtime_deps.AgentRuntimeDeps;
const ToolExecutionResult = runtime_tool_contracts.ToolExecutionResult;

pub const StepBatchState = struct {
    observer: ?*observation.Observer = null,
    step_error_count: usize = 0,
    step_total_count: usize = 0,
    /// Whether a write or edit in this step succeeded and changed a file.
    step_changed_files: bool = false,
    pending_user_suffix: std.ArrayList(ChatMessage) = .empty,
    /// What the step's tools told the model on their own, held until the step's
    /// results are in (`appendToolNotice`). Drained after `pending_user_suffix`.
    pending_notices: std.ArrayList(ChatMessage) = .empty,
    /// Turn-scoped identical-failure tracker owned by the orchestrator step
    /// loop. Null disables escalation (tests and non-turn callers).
    identical_failure_escalation: ?*runtime_tool_admission.IdenticalFailureEscalationState = null,
    /// fork(byok): the turn's CodeMode hint state, owned by the orchestrator
    /// step loop. Null means no result of the turn carries a hint.
    code_mode_hints: ?*code_mode_hint.TurnHints = null,

    pub fn allToolResultsFailed(self: StepBatchState) bool {
        return self.step_total_count > 0 and self.step_error_count == self.step_total_count;
    }
};

pub const ToolResultAccounting = struct {
    increment_total: bool = true,
    increment_error: bool = false,
    record_completion: bool = false,
    status: ?types.PersistedToolStatus = null,
};

pub fn appendAssistantToolCallStep(
    arena: Allocator,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    content: ?[]const u8,
    tool_calls: []const ToolCall,
    provider_replay: ?types.ProviderReplay,
) !void {
    try within_turn_suffix.append(arena, .{
        .role = .assistant,
        .content = content,
        .tool_calls = tool_calls,
        .provider_replay = provider_replay,
    });
}

pub fn appendToolResultContent(
    arena: Allocator,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    completed_tool_names: *std.ArrayList([]u8),
    batch: *StepBatchState,
    tool_call: ToolCall,
    model_output: []const u8,
    memory: ?types.ToolResultMemory,
    accounting: ToolResultAccounting,
) !void {
    if (accounting.increment_total) batch.step_total_count += 1;
    if (accounting.increment_error) batch.step_error_count += 1;
    var content = model_output;
    const result_memory = memory;
    const result_status: types.PersistedToolStatus = accounting.status orelse
        if (accounting.increment_error) .failure else .success;
    // Only well-formed calls escalate: malformed-argument rejections never
    // execute and already have their own hard-stop path.
    if (tool_call.argument_integrity == .valid) {
        if (batch.identical_failure_escalation) |escalation| {
            const failure_count = try escalation.observe(arena, tool_call, accounting.increment_error);
            if (failure_count >= 2) {
                content = try runtime_tool_admission.appendIdenticalFailureEscalation(
                    arena,
                    content,
                    failure_count,
                );
            }
        }
    }
    if (batch.code_mode_hints) |hints| {
        content = try withCodeModeHint(arena, hints, tool_call, model_output, result_memory, result_status, content);
    }
    try within_turn_suffix.append(arena, .{
        .role = .tool,
        .content = content,
        .tool_call_id = tool_call.id,
        .tool_name = tool_call.calledName(),
        .tool_result_status = result_status,
        .tool_result_memory = result_memory,
        .tool_result_created_at_ms = io_mod.milliTimestamp(),
        // `tool_call` is the call that ran, which a toolbox run carries.
        .user_answer = try types.isUserAnswer(arena, tool_call.name, result_status, content),
        .stored_user_answer = types.isStoredUserAnswer(tool_call.name, result_status, result_memory),
    });
    if (accounting.record_completion) {
        try runtime_interruption.recordCompletedToolName(arena, completed_tool_names, tool_call.name);
    }
    if (batch.observer) |observer| observer.emit(.{ .tool_result = .{
        .call = tool_call,
        .output = content,
        .status = result_status,
    } });
}

/// fork(byok): `content` with CodeMode's hint after it when this result earns
/// one this turn (`code_mode_hint.zig`), and `content` itself otherwise. The
/// facts come from the result as the model gets it: `model_output` before any
/// escalation line, and the status it is saved with. Guidance only, as the
/// escalation is: the tool already ran, and the rows the user sees were
/// given its plain output before this.
fn withCodeModeHint(
    arena: Allocator,
    hints: *code_mode_hint.TurnHints,
    tool_call: ToolCall,
    model_output: []const u8,
    memory: ?types.ToolResultMemory,
    status: types.PersistedToolStatus,
    content: []const u8,
) Allocator.Error![]const u8 {
    const hint = hints.after(.{
        .tool = tool_call.name,
        .direct = tool_call.provider_result == null and tool_call.argument_integrity == .valid,
        .succeeded = status == .success,
        .partial = if (memory) |kept| kept.truncated else false,
        .over_limit = std.mem.eql(u8, model_output, tool_dispatch.host_result_over_limit_text),
        .image = if (memory) |kept| kept.tool_images.len > 0 or kept.tool_image_handle != null else false,
    }) orelse return content;
    return code_mode_hint.append(arena, content, hint);
}

pub fn appendPermissionFeedback(
    arena: Allocator,
    batch: *StepBatchState,
    source_tool_call_id: []const u8,
    feedback: []const []const u8,
) !void {
    for (feedback) |text| {
        if (text.len == 0) continue;
        const owned = try arena.dupe(u8, text);
        try batch.pending_user_suffix.append(arena, .{
            .role = .user,
            .content = owned,
            .tool_call_id = source_tool_call_id,
            .permission_feedback = true,
        });
    }
}

/// Holds a notice a tool handed the model, such as Vision's when it could not
/// read an image, until every result of the step is in. It joins the turn as
/// fx's own message, `recovery_prompt`, so the saved turn keeps it. A saved turn
/// counts steering only at a step's boundary, after the step's results and
/// their permission feedback, so the notice waits for that boundary. Appended
/// right after its own result it would sit between two results, the save would
/// end the step there and drop the later results, and the next request would
/// put the notice after both. The notes the step's calls queue join before it
/// at the next step (`insertBoundaryNotes` in the orchestrator), as they do
/// before any steering. An empty notice says nothing, so none is held.
pub fn appendToolNotice(
    arena: Allocator,
    batch: *StepBatchState,
    notice: []const u8,
) !void {
    if (notice.len == 0) return;
    try batch.pending_notices.append(arena, .{
        .role = .user,
        // The tool's own text may be freed with its result before the step ends.
        .content = try arena.dupe(u8, notice),
        .recovery_prompt = true,
    });
}

/// Adds what the step held to the turn: the permission feedback of its calls,
/// then its tools' notices, the order a saved turn restores them in.
pub fn drainPendingUserSuffix(
    arena: Allocator,
    batch: *StepBatchState,
    within_turn_suffix: *std.ArrayList(ChatMessage),
) !void {
    try within_turn_suffix.appendSlice(arena, batch.pending_user_suffix.items);
    batch.pending_user_suffix.clearRetainingCapacity();
    try within_turn_suffix.appendSlice(arena, batch.pending_notices.items);
    batch.pending_notices.clearRetainingCapacity();
}

pub fn reserveCommittedFileBookkeeping(
    arena: Allocator,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    completed_tool_names: *std.ArrayList([]u8),
    tool_name: []const u8,
) ![]u8 {
    try within_turn_suffix.ensureUnusedCapacity(arena, 1);
    try completed_tool_names.ensureUnusedCapacity(arena, 1);
    return try arena.dupe(u8, tool_name);
}

/// Prepares one batch result: the model text, the plain display text, and the
/// retained memory. The caller owns no extra state; every slice lives in `arena`.
/// A sequential permission denial prepares its output here too, so it is bounded
/// and sanitized as a parallel one is.
pub fn prepareParallelResult(
    arena: Allocator,
    config: runtime_config.Config,
    max_tool_result_bytes: usize,
    call: ToolCall,
    execution: ToolExecutionResult,
) !result_store.PreparedResult {
    var prepared = try runtime_execution_memory.prepareToolExecutionOutput(arena, config, max_tool_result_bytes, call, execution, null);
    runtime_execution_memory.applyToolResultMemory(
        &prepared.memory,
        execution.tool_result_memory,
    );
    // The parallel run's attempts are deinitialized when this scope exits,
    // but history keeps prepared.memory. ArenaAllocator.free genuinely
    // reclaims most-recent and dedicated-chunk allocations, so the
    // attempt-owned slices must be transferred into the history arena
    // before that deinit runs.
    prepared.memory = try types.dupeToolResultMemory(arena, prepared.memory);
    try runtime_execution_memory.retainToolImages(arena, config, max_tool_result_bytes, call, &prepared);
    return prepared;
}

/// Prepares each precomputed result once, before the batch sends any live
/// update for it, so the update and the history show the same bounded text.
/// Entries stay null where the result comes from a run attempt, which
/// `assembleParallelToolResults` prepares later.
pub fn prepareParallelPrecomputed(
    arena: Allocator,
    config: runtime_config.Config,
    max_tool_result_bytes: usize,
    parallel_calls: []const ToolCall,
    precomputed_results: []const ?ToolExecutionResult,
) ![]?result_store.PreparedResult {
    const prepared = try arena.alloc(?result_store.PreparedResult, parallel_calls.len);
    for (parallel_calls, precomputed_results, prepared) |call, precomputed, *slot| {
        slot.* = if (precomputed) |execution| try prepareParallelResult(arena, config, max_tool_result_bytes, call, execution) else null;
    }
    return prepared;
}

pub fn assembleParallelToolResults(
    arena: Allocator,
    hooks: *const AgentRuntimeDeps,
    config: runtime_config.Config,
    max_tool_result_bytes: usize,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    completed_tool_names: *std.ArrayList([]u8),
    batch: *StepBatchState,
    provisional_statuses: *runtime_tool_presentation.ProvisionalToolStatuses,
    provisional_alloc: Allocator,
    parallel_calls: []const ToolCall,
    precomputed_results: []const ?ToolExecutionResult,
    precomputed_prepared: []const ?result_store.PreparedResult,
    parallel_attempts: []const runtime_parallel_execution.ParallelToolAttempt,
    parallel_status_started: []const bool,
    parallel_status_terminalized: []const bool,
    turn_id: u64,
    advertised_dynamic_tool_names: []const []const u8,
    step_ctx: TraceContext,
) !?ToolCall {
    var parallel_result_index: usize = 0;
    var cancelled_call: ?ToolCall = null;
    for (parallel_calls, precomputed_results, 0..) |original_call, precomputed, original_index| {
        const execution = precomputed orelse blk: {
            const attempt = parallel_attempts[parallel_result_index];
            parallel_result_index += 1;
            switch (attempt) {
                .completed => |result| break :blk result.execution,
                .cancelled => {
                    if (cancelled_call == null) cancelled_call = original_call;
                    _ = try provisional_statuses.finishDeniedCall(
                        hooks,
                        provisional_alloc,
                        arena,
                        turn_id,
                        original_call,
                        parallel_status_started[original_index],
                        null,
                        "Cancelled",
                        advertised_dynamic_tool_names,
                    );
                    continue;
                },
            }
        };
        const prepared = if (precomputed_prepared[original_index]) |ready|
            ready
        else
            try prepareParallelResult(arena, config, max_tool_result_bytes, original_call, execution);
        const safe_tool_output = prepared.model_output;
        if (precomputed == null) {
            runtime_parallel_execution.reportInnerToolUsage(hooks, original_call.name, execution);
            _ = try provisional_statuses.finishExecutedCall(
                hooks,
                provisional_alloc,
                arena,
                turn_id,
                original_call,
                parallel_status_started[original_index],
                null,
                execution,
                safe_tool_output,
                prepared.memory,
                null,
                advertised_dynamic_tool_names,
            );
            debug_trace.eventf("tool", "after_tool_execution", step_ctx, "call_id={s} name={s} result_kind={s} model_output_bytes={d}", .{ original_call.id, original_call.name, runtime_telemetry.toolExecutionResultKind(execution), safe_tool_output.len });
            if (hooks.tool_activity_recorder) |recorder| {
                const phase: runtime_deps.ToolActivityPhase = if (execution.status == .success)
                    .succeeded
                else
                    .failed;
                recorder.record(original_call.id, original_call.name, phase) catch |err| {
                    debug_trace.eventf(
                        "subagent",
                        "tool_activity_projection_lag",
                        step_ctx,
                        "call_id={s} tool_name={s} phase={s} outcome={s}",
                        .{
                            original_call.id,
                            original_call.name,
                            @tagName(phase),
                            @errorName(err),
                        },
                    );
                };
            }
        } else if (original_call.argument_integrity != .valid) {
            _ = try provisional_statuses.finishExecutedCall(
                hooks,
                provisional_alloc,
                arena,
                turn_id,
                original_call,
                parallel_status_started[original_index],
                null,
                execution,
                safe_tool_output,
                prepared.memory,
                null,
                advertised_dynamic_tool_names,
            );
            debug_trace.eventf(
                "tool",
                "argument_integrity_rejected",
                step_ctx,
                "call_id={s} name={s} failure={s} provenance=fx_local",
                .{ original_call.id, original_call.name, @tagName(original_call.argument_integrity) },
            );
            try runtime_tool_admission.recordRejectedToolCall(
                hooks,
                arena,
                original_call,
                safe_tool_output,
                null,
                null,
            );
        } else if (!parallel_status_terminalized[original_index]) {
            _ = try provisional_statuses.finishExecutedCall(
                hooks,
                provisional_alloc,
                arena,
                turn_id,
                original_call,
                parallel_status_started[original_index],
                null,
                execution,
                safe_tool_output,
                prepared.memory,
                null,
                advertised_dynamic_tool_names,
            );
        }
        for (execution.context_notices) |notice| {
            try hooks.pushContextNotice(notice);
        }
        debug_trace.eventf("tool", "execution_result", step_ctx, "call_id={s} name={s} result_kind={s} model_output_bytes={d}", .{ original_call.id, original_call.name, runtime_telemetry.toolExecutionResultKind(execution), safe_tool_output.len });
        try appendToolResultContent(
            arena,
            within_turn_suffix,
            completed_tool_names,
            batch,
            original_call,
            safe_tool_output,
            prepared.memory,
            .{
                .increment_error = execution.status == .failure or tool_result_errors.isToolOutputError(safe_tool_output),
                .record_completion = execution.status == .success,
                .status = runtime_execution_memory.persistedStatusForCurrentFxLocalResult(
                    execution.status,
                    safe_tool_output,
                ),
            },
        );
    }
    return cancelled_call;
}

pub fn processCommittedFileResult(
    hooks: *const AgentRuntimeDeps,
    presentation_allocator: Allocator,
    history_allocator: Allocator,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    completed_tool_names: *std.ArrayList([]u8),
    batch: *StepBatchState,
    tool_call: ToolCall,
    execution_call: ToolCall,
    execution: ToolExecutionResult,
    model_output: []const u8,
    result_memory: types.ToolResultMemory,
    committed_file_tool_name: []u8,
    status_started: bool,
    display_target: ?[]const u8,
    is_file_mutation: bool,
    turn_id: u64,
    advertised_dynamic_tool_names: []const []const u8,
    step_ctx: TraceContext,
) !void {
    if (!is_file_mutation) {
        return error.InvalidCommittedFileExecutionResult;
    }
    const handoff = execution.committed_file_handoff orelse unreachable;
    const committed_contract_degraded =
        execution.status != .success or
        !execution.tool_result_memory_prepared or
        execution.tool_result_memory == null or
        execution.diff_entry != null or
        execution.finish_turn;
    if (committed_contract_degraded) {
        debug_trace.eventf(
            "tool",
            "committed_result_contract_degraded",
            step_ctx,
            "call_id={s} name={s} status={s} memory={s} diff={s} finish_turn={s}",
            .{
                tool_call.id,
                tool_call.name,
                @tagName(execution.status),
                if (execution.tool_result_memory_prepared and
                    execution.tool_result_memory != null) "true" else "false",
                if (execution.diff_entry != null) "true" else "false",
                if (execution.finish_turn) "true" else "false",
            },
        );
        if (execution.diff_entry) |payload| {
            diff.freeDiffEntryPayload(std.heap.c_allocator, payload);
        }
    }

    var prepared_memory = result_memory;
    prepared_memory.committed_file_presentation = runtime_execution_memory.captureCommittedFilePresentation(
        history_allocator,
        handoff,
    ) catch |err| blk: {
        debug_trace.logf(
            "session",
            "committed file resume presentation unavailable call_id={s} err={s}",
            .{ tool_call.id, @errorName(err) },
        );
        break :blk null;
    };
    const result_status = runtime_execution_memory.persistedStatusForCurrentFxLocalResult(
        execution.status,
        model_output,
    );
    const content = model_output;
    const message_memory: ?types.ToolResultMemory = prepared_memory;
    within_turn_suffix.appendAssumeCapacity(.{
        .role = .tool,
        .content = content,
        .tool_call_id = tool_call.id,
        .tool_name = tool_call.calledName(),
        .tool_result_status = result_status,
        .tool_result_memory = message_memory,
        .tool_result_created_at_ms = io_mod.milliTimestamp(),
    });
    if (batch.observer) |observer| observer.emit(.{ .tool_result = .{
        .call = tool_call,
        .output = content,
        .status = result_status,
    } });
    debug_trace.eventf(
        "tool",
        "committed_result_appended",
        step_ctx,
        "call_id={s} name={s} model_output_bytes={d}",
        .{ tool_call.id, tool_call.name, model_output.len },
    );

    const publication = hooks.publish_committed_file_handoff(
        hooks.ctx,
        handoff,
    );
    debug_trace.eventf(
        "tool",
        "committed_secondary_publication",
        step_ctx,
        "call_id={s} name={s} diff={s} tracker={s}",
        .{
            tool_call.id,
            tool_call.name,
            @tagName(publication.diff),
            @tagName(publication.tracker),
        },
    );
    var reporting_degraded =
        publication.degraded() or committed_contract_degraded;
    runtime_tool_presentation.finishCommittedFileStatus(
        hooks,
        presentation_allocator,
        turn_id,
        execution_call,
        status_started,
        display_target,
        handoff.preview,
        handoff.tracker.raw_path,
        advertised_dynamic_tool_names,
    ) catch |err| {
        reporting_degraded = true;
        debug_trace.eventf(
            "tool",
            "committed_status_publication_failed",
            step_ctx,
            "call_id={s} name={s} err={s}",
            .{ tool_call.id, tool_call.name, @errorName(err) },
        );
    };
    if (execution.deferred_tool_completion) |deferred_completion| {
        if (hooks.publish_deferred_tool_completion) |publish_deferred| {
            const outcome = publish_deferred(
                hooks.ctx,
                deferred_completion,
            );
            if (outcome == .failed) reporting_degraded = true;
            debug_trace.eventf(
                "tool",
                "deferred_tool_completion_publication",
                step_ctx,
                "call_id={s} name={s} outcome={s}",
                .{ tool_call.id, tool_call.name, @tagName(outcome) },
            );
        } else {
            reporting_degraded = true;
            debug_trace.eventf(
                "tool",
                "deferred_tool_completion_publication",
                step_ctx,
                "call_id={s} name={s} outcome=missing_publisher",
                .{ tool_call.id, tool_call.name },
            );
        }
    }
    if (reporting_degraded) {
        hooks.pushWarningNotice("fx saved the file change, but could not report all of it.") catch |err| {
            debug_trace.eventf(
                "tool",
                "committed_reporting_warning_failed",
                step_ctx,
                "call_id={s} name={s} err={s}",
                .{ tool_call.id, tool_call.name, @errorName(err) },
            );
        };
    }

    debug_trace.eventf(
        "tool",
        "after_tool_execution",
        step_ctx,
        "call_id={s} name={s} result_kind=committed_file model_output_bytes={d}",
        .{ tool_call.id, tool_call.name, model_output.len },
    );
    debug_trace.eventf(
        "tool",
        "execution_result",
        step_ctx,
        "call_id={s} name={s} result_kind=committed_file model_output_bytes={d}",
        .{ tool_call.id, tool_call.name, model_output.len },
    );
    batch.step_total_count += 1;
    batch.step_changed_files = true;
    completed_tool_names.appendAssumeCapacity(committed_file_tool_name);
}

pub fn appendOrdinaryExecutedResult(
    tool_registry: tool_dispatch.Registry,
    arena: Allocator,
    within_turn_suffix: *std.ArrayList(ChatMessage),
    completed_tool_names: *std.ArrayList([]u8),
    batch: *StepBatchState,
    tool_call: ToolCall,
    model_output: []const u8,
    memory: types.ToolResultMemory,
    execution: ToolExecutionResult,
) !void {
    const activity = runtime_tool_presentation.activityKindForCall(tool_registry, tool_call);
    const is_write = activity == .write or activity == .edit;
    const failed = execution.status == .failure or tool_result_errors.isToolOutputError(model_output);
    if (is_write and !failed) batch.step_changed_files = true;
    try appendToolResultContent(
        arena,
        within_turn_suffix,
        completed_tool_names,
        batch,
        tool_call,
        model_output,
        memory,
        .{
            .increment_error = failed,
            .record_completion = true,
            .status = runtime_execution_memory.persistedStatusForCurrentFxLocalResult(
                execution.status,
                model_output,
            ),
        },
    );
}

test "appendPermissionFeedback marks typed approval feedback" {
    const alloc = std.testing.allocator;
    var batch = StepBatchState{};
    defer {
        for (batch.pending_user_suffix.items) |message| {
            if (message.content) |text| alloc.free(@constCast(text));
        }
        batch.pending_user_suffix.deinit(alloc);
    }
    try appendPermissionFeedback(
        alloc,
        &batch,
        "call_permission",
        &.{ "", "read it after writing" },
    );

    try std.testing.expectEqual(@as(usize, 1), batch.pending_user_suffix.items.len);
    try std.testing.expect(batch.pending_user_suffix.items[0].permission_feedback);
    try std.testing.expectEqualStrings(
        "call_permission",
        batch.pending_user_suffix.items[0].tool_call_id.?,
    );
}

test "a tool's notice waits for every result of its step and follows the permission feedback" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var batch = StepBatchState{};
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const calls = [_]ToolCall{
        .{ .id = "call_first", .name = "vision", .arguments_json = "{}" },
        .{ .id = "call_second", .name = "vision", .arguments_json = "{}" },
    };
    try appendAssistantToolCallStep(arena, &suffix, null, &calls, null);

    // The first call raises the notice and the second gets feedback; neither
    // reaches the turn until both results are in.
    const freed_with_its_result = try arena.dupe(u8, "notice from the first call");
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, calls[0], "first result", null, .{});
    try appendToolNotice(arena, &batch, freed_with_its_result);
    @memset(freed_with_its_result[0..], 'x');
    try appendToolNotice(arena, &batch, "");
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, calls[1], "second result", null, .{});
    try appendPermissionFeedback(arena, &batch, calls[1].id, &.{"feedback for the second call"});
    try std.testing.expectEqual(@as(usize, 3), suffix.items.len);

    try drainPendingUserSuffix(arena, &batch, &suffix);
    try std.testing.expectEqual(@as(usize, 5), suffix.items.len);
    try std.testing.expectEqualStrings("second result", suffix.items[2].content.?);
    try std.testing.expect(suffix.items[3].permission_feedback and !suffix.items[3].recovery_prompt);
    try std.testing.expectEqualStrings("feedback for the second call", suffix.items[3].content.?);
    // fx's own message, whose text the tool no longer owns.
    try std.testing.expectEqual(types.ChatRole.user, suffix.items[4].role);
    try std.testing.expect(suffix.items[4].recovery_prompt and !suffix.items[4].permission_feedback);
    try std.testing.expectEqualStrings("notice from the first call", suffix.items[4].content.?);

    // A step drains once.
    try drainPendingUserSuffix(arena, &batch, &suffix);
    try std.testing.expectEqual(@as(usize, 5), suffix.items.len);
}

test "drained batch feedback follows all tool results and keeps its source call" {
    const alloc = std.testing.allocator;
    var batch = StepBatchState{};
    var suffix: std.ArrayList(ChatMessage) = .empty;
    defer {
        for (suffix.items) |message| {
            if (message.role == .user) {
                if (message.content) |text| alloc.free(@constCast(text));
            }
        }
        suffix.deinit(alloc);
        batch.pending_user_suffix.deinit(alloc);
    }
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    defer completed_tool_names.deinit(alloc);
    const calls = [_]ToolCall{
        .{ .id = "call_first", .name = "run_command", .arguments_json = "{}" },
        .{ .id = "call_second", .name = "run_command", .arguments_json = "{}" },
    };

    try appendAssistantToolCallStep(alloc, &suffix, null, &calls, null);
    try appendToolResultContent(
        alloc,
        &suffix,
        &completed_tool_names,
        &batch,
        calls[0],
        "first command completed",
        null,
        .{},
    );
    try appendPermissionFeedback(
        alloc,
        &batch,
        calls[0].id,
        &.{"first command feedback marker"},
    );
    try appendToolResultContent(
        alloc,
        &suffix,
        &completed_tool_names,
        &batch,
        calls[1],
        "second command completed",
        null,
        .{},
    );
    try drainPendingUserSuffix(alloc, &batch, &suffix);

    try std.testing.expectEqual(@as(usize, 4), suffix.items.len);
    try std.testing.expectEqual(.assistant, suffix.items[0].role);
    try std.testing.expectEqual(.tool, suffix.items[1].role);
    try std.testing.expectEqual(.tool, suffix.items[2].role);
    try std.testing.expectEqual(.user, suffix.items[3].role);
    try std.testing.expectEqualStrings("call_first", suffix.items[3].tool_call_id.?);
    try std.testing.expect(suffix.items[3].permission_feedback);
}

test "repeated identical failures escalate from the second failure on" {
    const backing = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(backing);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const call: ToolCall = .{
        .id = "edit-1",
        .name = "edit_file",
        .arguments_json = "{\"path\":\"strategy.ts\",\"old_string\":\"  trajectory?: Trajectory;\\n}\",\"new_string\":\"}\"}",
    };
    const failure_output = "edit_file failed: old_string not found in file";

    var escalation: runtime_tool_admission.IdenticalFailureEscalationState = .{};

    var step: usize = 0;
    while (step < 3) : (step += 1) {
        var batch: StepBatchState = .{
            .identical_failure_escalation = &escalation,
        };
        try appendToolResultContent(
            alloc,
            &suffix,
            &completed_tool_names,
            &batch,
            call,
            failure_output,
            null,
            .{ .increment_error = true },
        );
    }

    try std.testing.expectEqual(@as(usize, 3), suffix.items.len);
    // The first failure is delivered plain; the second and third carry the
    // running count, and every delivery preserves the original failure text.
    try std.testing.expectEqualStrings(failure_output, suffix.items[0].content.?);
    try std.testing.expect(std.mem.find(u8, suffix.items[1].content.?, "already failed 2 times this turn") != null);
    try std.testing.expect(std.mem.find(u8, suffix.items[2].content.?, "already failed 3 times this turn") != null);
    for (suffix.items) |message| {
        try std.testing.expect(std.mem.find(u8, message.content.?, failure_output) != null);
    }
}

test "identical failures stay plain when no escalation tracker is attached" {
    const backing = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(backing);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const call: ToolCall = .{
        .id = "edit-1",
        .name = "edit_file",
        .arguments_json = "{\"path\":\"strategy.ts\"}",
    };

    var step: usize = 0;
    while (step < 2) : (step += 1) {
        var batch: StepBatchState = .{};
        try appendToolResultContent(
            alloc,
            &suffix,
            &completed_tool_names,
            &batch,
            call,
            "edit_file failed: old_string not found in file",
            null,
            .{ .increment_error = true },
        );
    }

    for (suffix.items) |message| {
        try std.testing.expectEqualStrings(
            "edit_file failed: old_string not found in file",
            message.content.?,
        );
    }
}

test "malformed argument rejections never escalate through the identical failure tracker" {
    const backing = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(backing);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const malformed: ToolCall = .{
        .id = "call-1",
        .name = "read_file",
        .arguments_json = "{}",
        .argument_integrity = .malformed_json,
    };
    const rejected_output = "Tool execution failed: malformed arguments";

    var escalation: runtime_tool_admission.IdenticalFailureEscalationState = .{};

    var step: usize = 0;
    while (step < 2) : (step += 1) {
        var batch: StepBatchState = .{
            .identical_failure_escalation = &escalation,
        };
        try appendToolResultContent(
            alloc,
            &suffix,
            &completed_tool_names,
            &batch,
            malformed,
            rejected_output,
            null,
            .{ .increment_error = true },
        );
    }

    for (suffix.items) |message| {
        try std.testing.expectEqualStrings(rejected_output, message.content.?);
    }
    try std.testing.expectEqual(@as(usize, 0), escalation.counts.items.len);
}

/// The text of `kind`'s hint for `tool`, as `code_mode_hint.write` words it.
fn testHintText(buffer: []u8, kind: code_mode_hint.Kind, tool: []const u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    try code_mode_hint.write(&writer, .{ .kind = kind, .tool = tool });
    return writer.buffered();
}

/// `content` is `model_output`, a blank line, and `hint`, which names the tool's `fxtool` call.
fn expectHinted(model_output: []const u8, hint: []const u8, content: []const u8) !void {
    try std.testing.expect(std.mem.find(u8, hint, "exec_command") != null);
    try std.testing.expectEqual(model_output.len + "\n\n".len + hint.len, content.len);
    try std.testing.expectEqualStrings(model_output, content[0..model_output.len]);
    try std.testing.expectEqualStrings("\n\n", content[model_output.len..][0..2]);
    try std.testing.expectEqualStrings(hint, content[model_output.len + 2 ..]);
}

const test_stored_preview = "<tool_result_preview handle=\"h\" stored_bytes=\"20000\">\nrows\n</tool_result_preview>\n<tool_result_handle>h</tool_result_handle>\nFull result is stored.";

test "fork(byok): a cut result and an over-limit refusal of a hintable tool end with the whole-result hint" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const tools = [_][]const u8{ "list_orders", "get_order" };
    var hints: code_mode_hint.TurnHints = .{ .tools = &tools };
    var escalation: runtime_tool_admission.IdenticalFailureEscalationState = .{};
    var buffer: [code_mode_hint.hint_max_bytes]u8 = undefined;
    const whole = try testHintText(&buffer, .whole_result, "list_orders");
    try std.testing.expect(std.mem.find(u8, whole, "fxtool list_orders '") != null);
    const call: ToolCall = .{ .id = "call-1", .name = "list_orders", .arguments_json = "{}" };
    const cut: types.ToolResultMemory = .{ .truncated = true };
    const over_limit = tool_dispatch.host_result_over_limit_text;

    hints.beginStep();
    var batch: StepBatchState = .{ .identical_failure_escalation = &escalation, .code_mode_hints = &hints };
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, test_stored_preview, cut, .{ .record_completion = true });
    try expectHinted(test_stored_preview, whole, suffix.items[0].content.?);

    // The host's result was over the limit: the tool ran, and a command can take what the turn could not.
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, over_limit, null, .{ .increment_error = true, .status = .failure });
    try expectHinted(over_limit, whole, suffix.items[1].content.?);
    // The same refusal again: the escalation line, then the hint.
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, over_limit, null, .{ .increment_error = true, .status = .failure });
    const repeated = suffix.items[2].content.?;
    const escalated = std.mem.find(u8, repeated, "already failed 2 times this turn") orelse return error.TestExpectedEscalation;
    try std.testing.expect(std.mem.startsWith(u8, repeated, over_limit));
    try std.testing.expect(std.mem.endsWith(u8, repeated, whole));
    try std.testing.expect(escalated < repeated.len - whole.len);

    // No hint: a stored failure's preview is an error to read, an image has
    // no text for a command, and the provider's own result was not fx's call.
    const other_arguments: ToolCall = .{ .id = "call-2", .name = "list_orders", .arguments_json = "{\"month\":\"2026-09\"}" };
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, other_arguments, test_stored_preview, cut, .{ .increment_error = true, .status = .failure });
    const image: types.ToolResultMemory = .{ .truncated = true, .tool_image_handle = "image-handle" };
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, test_stored_preview, image, .{});
    var provider_ran = call;
    provider_ran.provider_result = "rows";
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, provider_ran, test_stored_preview, cut, .{});
    // Nor for a tool the surface did not list.
    const unlisted: ToolCall = .{ .id = "call-3", .name = "refund_order", .arguments_json = "{}" };
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, unlisted, test_stored_preview, cut, .{});
    for (suffix.items[3..]) |message| try std.testing.expectEqualStrings(test_stored_preview, message.content.?);
    try std.testing.expectEqual(@as(usize, 7), suffix.items.len);
}

test "fork(byok): the third step of direct calls to one tool carries the loop hint, once" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const tools = [_][]const u8{ "list_orders", "get_order" };
    var hints: code_mode_hint.TurnHints = .{ .tools = &tools };
    var buffer: [code_mode_hint.hint_max_bytes]u8 = undefined;
    const many = try testHintText(&buffer, .many_steps, "get_order");
    try std.testing.expect(std.mem.find(u8, many, "do fxtool get_order \"") != null);
    const call: ToolCall = .{ .id = "call-1", .name = "get_order", .arguments_json = "{\"id\":1}" };

    // A refused call is a failure by its status, whatever the step counts as
    // an error, and never a step toward the hint.
    for (0..3) |_| {
        hints.beginStep();
        var batch: StepBatchState = .{ .code_mode_hints = &hints };
        try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, "Permission denied", null, .{ .increment_total = false, .status = .failure });
    }
    for (0..4) |_| {
        hints.beginStep();
        var batch: StepBatchState = .{ .code_mode_hints = &hints };
        try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, "order 1", null, .{ .record_completion = true });
    }

    try std.testing.expectEqual(@as(usize, 7), suffix.items.len);
    for (suffix.items[0..3]) |message| try std.testing.expectEqualStrings("Permission denied", message.content.?);
    try std.testing.expectEqualStrings("order 1", suffix.items[3].content.?);
    try std.testing.expectEqualStrings("order 1", suffix.items[4].content.?);
    try expectHinted("order 1", many, suffix.items[5].content.?);
    try std.testing.expectEqualStrings("order 1", suffix.items[6].content.?);
}

test "fork(byok): without hint state a cut result and an over-limit refusal stay as they are" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var suffix: std.ArrayList(ChatMessage) = .empty;
    var completed_tool_names: std.ArrayList([]u8) = .empty;
    const call: ToolCall = .{ .id = "call-1", .name = "list_orders", .arguments_json = "{}" };
    var batch: StepBatchState = .{};
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, test_stored_preview, .{ .truncated = true }, .{});
    try appendToolResultContent(arena, &suffix, &completed_tool_names, &batch, call, tool_dispatch.host_result_over_limit_text, null, .{ .increment_error = true, .status = .failure });
    try std.testing.expectEqualStrings(test_stored_preview, suffix.items[0].content.?);
    try std.testing.expectEqualStrings(tool_dispatch.host_result_over_limit_text, suffix.items[1].content.?);
}
