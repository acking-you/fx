# Port spec: turn control, Codex compaction, MCP and user-hooks removal

Base: `vercel/main` @ 511ac2ffa. Fork: `origin/byok` @ 0dccefca6. infx: `~/work/infx` @ ac2cabd
(vendors byok at baa53168 through `vendor/fx`, builds `src/c_api_main.zig`, which is byok-only:
upstream has no `c_api_main.zig`, only `napi_core_main.zig`. The C ABI is a separate port item.)

Paths below are upstream paths unless prefixed `byok:`.

---

## A. Turn control

### A1. What byok has

**Runtime (same-turn steering).**
- `byok:src/core/agent/runtime/deps.zig` `AgentRuntimeDeps.take_pending_steer: ?*const fn(ctx, alloc, turn_id, finish_if_empty) !?QueuedPrompt`.
- `byok:src/core/agent/runtime/orchestrator.zig`: `takePendingSteer`, `appendPendingSteer` (appends `{role=.user, is_turn_input=true}`
  to `within_turn_suffix`), `drainPendingSteers` (max 32 per step). Called (a) at the top of every model step
  (`finish_if_empty=false`), resetting the no-progress counter and suppressing the post-tool decision prompt; (b) when a
  completion has no tool calls (`finish_if_empty=true`): the assistant reply is appended and the turn continues with the
  steer. `finish_if_empty=true` atomically closes admission when empty, so a steer is either consumed or refused, never lost.
  Steering never interrupts a streaming reply.
- TUI: `byok:src/core/agent/worker_runtime.zig` `QueuedPrompt.steer_target_turn_id`, `admitPrompt(..., steer_if_active)`,
  `takePendingSteer`, `PromptDraftKind.steering`; race loser becomes a next-turn prompt.

**ACP methods** (`byok:src/acp/server.zig` `AcpMethod.fx_turn_steer/fx_turn_status`, handlers in `byok:src/acp/prompt.zig`
`handleTurnSteer`, `handleTurnStatus`; state in `server.ActivePrompt` fields `steer_mutex, turn_id, accepting_steers,
pending_steers` with `setTurnId/admitSteer/takeSteer/snapshot/finish`). Both are `waitsForActivePrompt() == false`;
`fx/turn/status` is also allowed during a provider job and on wasm. The prompt path calls
`active_prompt.setTurnId(turn_id)` before dispatch (`turn_id = recovery_checkpoint.turn_id orelse debug_trace.nextTurnId()`),
and `ActivePrompt.finish()` closes admission when the worker ends.

`fx/turn/steer`
- params: `{sessionId: string, expectedTurnId: "turn-<n>" | <n>, input: [ {type:"text", text} ... ]}` (`parsePromptInput`
  reads `prompt` or `input`; text blocks are joined).
- result: `{"turnId":"turn-<n>"}`. Accepted text is queued and consumed at the next model-step boundary.
- errors (code / message): no active prompt -32600 "No active turn"; missing params -32602 "Missing params"; bad JSON -32602
  "Invalid params"; session mismatch -32600 "Session does not own the active turn"; -32602 "Missing expectedTurnId",
  "Invalid expectedTurnId", "Invalid image steer block", "Steer input must contain text only" (also for empty or
  `_meta.fx.continueRecovery`); admission: -32600 "Active turn is not ready for steering" (turn id 0),
  "expectedTurnId does not match the active turn", "Active turn no longer accepts steering".

`fx/turn/status`
- params `{sessionId}`; errors: no session -32602 "No active session"; mismatch -32600 "Session does not match the active session".
- result: `{"sessionId":..., "state":"running"|"idle", "activeTurnId":"turn-<n>"|null, "acceptingSteers":bool,
  "pendingSteers":n, "cancelRequested":bool}` (idle: null/false/0).

No notifications are emitted for steering on byok. A text `/ps`-style prompt (`handleProcessStatusPrompt`) also prints
`Turn: running (turn-N)` and `Pending steers: N`.

**infx consumption** (`crates/infx/src/session.rs:226-233`): `Session::steer(expected_turn_id, text)` sends exactly
`{"sessionId","expectedTurnId","input":[{"type":"text","text"}]}`; `Session::status()` sends `{"sessionId"}`.
Tests (`crates/infx/tests/acp.rs`) assert `result.sessionId == id`, `result.state == "idle"` after a turn, that status
works concurrently from two peers (same request id) and while another peer runs a prompt, and that it never leaks
requests. README row "Turn observation, steering, cancellation | Session::status/steer/cancel". infx passes
`"mcpServers":[]` to `session/new` (relevant to part C) and compacts via a `/compact` prompt (part B).

### A2. What upstream has

**Core** (`src/core/agent/worker_runtime.zig`): `SteeringBoundaryKind {model, cancelled, finalizing}`,
`SteeringBoundaryResult {none, continue_turn: []SteeringMessage, handoff, interrupt}`, `PromptDelivery.active_turn`,
`admitInteractivePrompt` (= `admitPrompt(steer_if_active=true)`), `admitActiveSteering`, `takeSteeringBoundaryInto`,
`popQueuedSteerForEdit`, `snapshotSteeringPresentation`. Deps hook `take_steering_boundary` (orchestrator `take_steering_boundary`
at model, finalizing and cancelled boundaries). Semantics differ from byok: a TUI steer **interrupts the streaming reply**
(sets `worker_cancel_requested`, `steering_cancel_turn_id`) unless a tool or compaction wait boundary is active (then it
asks the running tool to yield); an image or `$skill` steer hands off (turn ends, prompt runs next); steers persist to the
session log (`AcceptedInputHooks`). TUI: `src/core/app/input_submit_runtime.zig` submits through `admitInteractivePrompt`;
footer banner `src/ui/footer/render_input.zig steeringBannerRows`, `src/ui/footer/input_presentation.zig
composeSteeringMessageRows`, `src/core/app/app_render_runtime.zig buildSteeringProjection`; Up-arrow edit
`input_completion_runtime.restoreQueuedSteerToComposer`.

**ACP** (`src/acp/server.zig`, `src/acp/libfx_steering.zig`, `src/acp/prompt.zig`):
- Queue lives per session: `ActiveSessionState.steering: libfx_steering.Runtime` (limits 64 KiB/msg, 64 msgs, 1 MiB).
  `startPrompt` calls `session.steering.open()` unless the prompt is manual `/compact` (`ActivePrompt.accepts_steering`).
- Standard ACP steering: a `session/prompt` arriving during a turn goes to `handleSteeringPrompt`; it must carry
  `_meta.fx.steer:true` and text-only blocks, else -32600 "Prompt already in progress". It is enqueued with its request id;
  **the response is deferred** until the turn ends (`publishSteeringOutcomes`: absorbed -> turn's stop reason with
  `_meta.fx.steering`; dropped -> cancelled, or -32600 "...turn ended first; send it as a new prompt"). If steering is no
  longer active it reaps the turn and starts the prompt as the next turn. `/compact` cannot steer.
  `$/cancel_request` withdraws a queued steer.
- Boundary drain: `prompt.zig takeSteeringBoundary` -> `server.takeSteering(state, arena, close_if_empty and kernel)`;
  each delivered steer is replayed as a `session/update` `user_message_chunk` with
  `_meta.fx.steering.requestId` (`acp_types.writeSteeringUserMessageChunk`). In non-kernel ACP a steer never interrupts the
  reply and admission stays open until `steering.finishTurn` at prompt end.
- libfx kernel (`cfg.minimalKernel()` only): `libfx/steer|withdraw|handoff|yield|follow_up` with host input ids,
  interrupting the streaming reply (`claimInterrupt`, `noteSteeringPhase`). Not used by infx.
- `initialize` advertises `_meta.fx.steering` (`AgentCapabilities.steering`, set at server.zig:4569).
- No turn id is exposed: ACP jobs start with `turn_id = 0` and `orchestrator.processAgentPrompt` assigns
  `debug_trace.nextTurnId()`. There is no status method.

### A3. Mapping

| byok | upstream | action |
| --- | --- | --- |
| TUI same-turn steering, race fallback, presentation on UI thread | worker_runtime steering + footer banner | **Superseded.** Upstream semantics (interrupt-at-stream, tool yield, image/skill handoff) replace byok's step-boundary-only model. Drop byok orchestrator `drainPendingSteers`/`take_pending_steer`; do not port. Update AGENTS.md inventory wording. |
| ACP `fx/turn/steer` | `session/prompt` + `_meta.fx.steer` (deferred response) | **Port** as a thin adapter onto `ActiveSessionState.steering` (immediate response). |
| ACP `fx/turn/status` | none | **Port.** |
| no steer notifications | `user_message_chunk` replay | Keep upstream replay (`requestId:null` for fx/turn/steer). infx ignores it. |

### A4. Implementation plan on upstream

1. `src/acp/libfx_steering.zig`
   - `Entry`: add `direct: bool = false` (fx/turn/steer origin).
   - `Runtime`: add `direct_accepting: bool = false`; `open()` sets it true; `finishTurn()`/`close()`/`clear()` set it false.
   - `pub fn enqueueDirect(self, alloc, text) EnqueueError!void`: under mutex, if `!self.accepting or !self.direct_accepting`
     return `error.SteeringNotActive`; otherwise the same checks as `enqueueRequest` (empty, 64 KiB, queue full) and append
     `.{ .text, .direct = true }`.
   - `takeAll(..., close_if_empty)`: add param `close_direct_if_empty: bool`; when the queue is empty and it is true set
     `direct_accepting = false` (leave `accepting` to upstream's rule). This restores byok's no-loss contract for
     fx/turn/steer: once the final boundary found nothing, direct steers are refused (client resends as a prompt), while
     `_meta.fx.steer` prompts keep upstream behavior.
   - `pub const Snapshot = struct { accepting: bool, pending: usize }` and `pub fn snapshot(self) Snapshot`
     (`accepting = self.accepting and self.direct_accepting and !self.user_cancelled`, `pending = messages.items.len`).
   - `finishTurn`: `debug_trace.logf` the count of dropped `direct` entries (byok also dropped them silently on cancel/error).
   - Tests: direct enqueue refused after `takeAll(close_direct_if_empty=true)` on an empty queue; accepted and drained otherwise;
     snapshot counts.
2. `src/acp/server.zig`
   - `AcpMethod`: add `fx_turn_steer`, `fx_turn_status`; `parse` "fx/turn/steer", "fx/turn/status"; both in the
     `waitsForActivePrompt() == false` list; not `isLibfx`. Dispatch before the `session_prompt` steering branch in both the
     native and wasm switch (wasm: status only, steer -> method_not_found as on byok).
   - `ActivePrompt`: add `turn_id: std.atomic.Value(u64) = .init(0)`; `pub fn noteActiveTurn(state, turn_id)` stores it.
   - `takeSteering`: pass `close_direct_if_empty = close_if_empty` (the caller's `kind == .finalizing`).
   - `AgentCapabilities`/`writeInitializeResponse` (`src/acp/types.zig`): add `_meta.fx.turnControl:true` (optional, harmless).
3. `src/acp/prompt.zig`
   - Before `processAgentPrompt` at ~2661: `job.turn_id = if (recovery_checkpoint) |c| c.turn_id else debug_trace.nextTurnId();`
     then `server.noteActiveTurn(state, job.turn_id)`. Same for the report turn at ~5054 (it currently resets `job.turn_id = 0`;
     assign a fresh id instead and note it). `processAgentPrompt` keeps ids that are already non-zero.
   - `takeSteeringBoundary`: pass `close_if_empty` through unchanged (kernel rule) plus the new direct flag.
   - Port `handleTurnSteer` and `handleTurnStatus` from byok `src/acp/prompt.zig:1121-1300` with these substitutions:
     `state.active_prompt` -> existence check of `state.active_prompt`; session match via upstream
     `requireParsedActiveSessionTarget` is NOT used (its error texts differ); keep byok's messages verbatim (listed in A1);
     `active_prompt.admitSteer` -> compare `expected_turn_id` with `active.turn_id.load()` (0 -> "not ready"; mismatch ->
     "does not match") then `session.steering.enqueueDirect(state.alloc, text)` under `session.session_write_mutex`
     (same lock order as `queueLibfxSteering`); `SteeringNotActive` -> "Active turn no longer accepts steering";
     `EmptySteeringMessage` -> -32602 "Steer input must contain text only"; too large / queue full -> reuse
     `writeSteeringEnqueueError` texts. Text extraction: reuse upstream `steeringPromptText` but read `input` (fall back to
     `prompt`); non-text block -> "Steer input must contain text only".
   - Optional: record the steer in the v2 session log like `handleSteeringPrompt` does (`session.sink.inputAccepted(text,
     null, .steer)`), storing the id via `enqueueRequestWithV2Id`-style field so resume shows it. Recommended for parity with
     TUI persistence.
   - `handleTurnStatus` JSON identical to byok; `activeTurnId` from `ActivePrompt.turn_id`, `acceptingSteers/pendingSteers`
     from `session.steering.snapshot()`, `cancelRequested` from `session.cancel_intent` (not `cancel_flag`, which kernel
     steers also set).
4. Tests: port byok `AcpMethod.parse` cases (byok server.zig:3119), `parsePromptInput accepts fx steer input blocks`
   (byok prompt.zig:3310) adapted to `steeringPromptText`, plus a prompt-worker test: steer accepted mid-turn appears as a
   user message in the next model request and as a `user_message_chunk`; steer after final empty boundary gets
   "no longer accepts steering". Run infx `cargo test -p infx --test acp` against the rebuilt fx.

---

## B. Compaction and Codex route

### B1. byok behaviors and verdicts

| # | byok behavior (files) | upstream | verdict |
| --- | --- | --- | --- |
| 1 | Codex Responses is the default ChatGPT-login route; account-bound `https://chatgpt.com/backend-api/codex/responses` (`byok:src/core/gateway/provider_route.zig` `codex_responses_oauth`) | `src/gateway/openai_codex.zig` (`endpoint`, `extraHeaders`), `src/core/auth/chatgpt_oauth.zig`, `openai_codex_models.zig` | **On upstream.** |
| 2 | Headers: `ChatGPT-Account-ID`, `originator: fx`, `OpenAI-Beta: responses=experimental`, `session-id`, `x-client-request-id` | `openai_codex.extraHeaders` sends all of these | **On upstream.** |
| 3 | Extra headers `thread-id`, `X-OpenAI-Fedramp: true` (when the token's account is FedRAMP), `x-codex-beta-features`; body `prompt_cache_key=session_id`; `FX_CODEX_BASE_URL` override | absent | **Port (small).** `openai_codex.zig`: raise `max_extra_headers` to 9, add `thread-id`, `fedramp: bool` (read the claim the way `byok:src/core/auth/provider_oauth.zig`/`gateway/client.zig appendDirectProviderIdentityHeaders` does), `beta_features: ?[]const u8`; write `"prompt_cache_key"` in `buildRequest` when `session_id` is set; read `FX_CODEX_BASE_URL` next to `e2e_endpoint_env`. |
| 4 | Encrypted reasoning replay (`include:["reasoning.encrypted_content"]`, `store:false`, replay of `reasoning` items with `encrypted_content`; byok `ChatMessage.reasoning_encrypted_content/reasoning_items/responses_provider_output_items`) | `openai_codex.buildRequest` (include + store:false), stream keeps items in `completion.provider_state_json`, replay through `types.ProviderReplay.parts_json` + `responses_protocol.selectReplayParts`; `binds_reasoning_fn` (GPT-6+) | **Superseded.** Use upstream's `ProviderReplay`. Do not port byok's ChatMessage fields. Verify with a test that a gpt-5.x Codex turn replays its reasoning item on the next request (byok always replayed). |
| 5 | Remote compaction V2: normal streamed `/responses` request with `{"type":"compaction_trigger"}` appended last, header `x-codex-beta-features: remote_compaction_v2`; output item `type:"compaction"` with `encrypted_content` installed as an opaque checkpoint and replayed in later input (`byok:src/core/gateway/responses_compaction.zig`, `responses_compaction_provider.zig`, `byok:src/gateway/openai_responses.zig fetchCompaction`, `client.streamResponsesCompactionBounded`). V1 `/responses/compact` (non-stream) exists for routes without V2. | Provider-native compaction exists only for the AI Gateway route: `ModelCaller.compact_with_provider` (`src/core/compactor/model.zig`), implemented in `src/core/agent/runtime/text_completion.zig CompactorCaller.compactWithProvider` and gated `if (self.provider == .gateway)`; `stream_provider.Provider.provider_compaction_fn` set only in `src/builtins/gateway.zig`. Test `openai_codex.zig:487` asserts "Codex writes no compaction block". | **Port needed** (plan B2). V1 `/responses/compact` is not needed: both byok routes were V2. |
| 6 | Route binding of the checkpoint (origin + account id, or API-key SHA-256 + org/project) so an opaque checkpoint is only replayed to the identity that minted it (`responses_compaction_binding.zig`) | `compactor.ProviderBlock {provider, model, parts_json, kept_turns}`; replay filtered by provider id + model; configured connections filter replay by endpoint (`configured_responses.Options.provider`) | **Port recommended (hardening)**: see B2 step 5. |
| 7 | Single strategy owner `byok:src/core/agent/runtime/compaction.zig compact`: remote -> local model full-replacement summary (3 attempts, >=500 bytes, cleaned, anchors) -> bounded deterministic projection; ACP/inline overflow/manual/auto/turn-window all delegate | `src/core/compactor/compactor.zig compact` is the one owner; sole caller `orchestrator.zig compactContext` -> `compactWithProgress` (manual `/compact`, automatic, overflow recovery, ACP `/compact`); provider block first when `caller.compactsWithProvider()`, else fx ledger summary (model + fallback model), records M/T/L | **Superseded** for ownership and the local summary (upstream's ledger summary replaces byok's prompt `compaction_prompt.md`). |
| 8 | Final deterministic availability fallback (`buildDeterministicSummaryAlloc`, notice "Context compacted with a bounded local fallback...") | none: `summarize.compact` errors (`ModelFailed`, `SummaryIncomplete`, `SummaryTooLong`) fail the compaction; `summarize.Request.notes = false` already produces a model-free text (exact user messages, final replies, tool lines) but is only used for the provider-block path (compactor.zig:427) | **Port (small)**: B2 step 6. |
| 9 | TUI compaction async at the UI boundary, lifecycle/checkpoint persisted, ordinary input queued for next turn | `worker_runtime.enqueueContextCompaction`, `compaction_presentation`, compaction progress (`compactor/progress.zig`), session checkpoint persistence | **On upstream.** |
| 10 | ACP compaction via `/compact` prompt (infx `Session::compact`) | `prompt.zig isManualCompactParams` + `compactContext` | **On upstream.** Note upstream runs user PreCompact hooks there (prompt.zig:2145); removed in part C. |
| 11 | Custom Gateway binding (URL + key) used for remote compaction and persistent child turns | upstream configured providers (`src/core/config/configured_provider.zig`, `src/gateway/configured_responses.zig`, `configured_transport.zig`) | Covered by the provider/BYOK spec; compaction for those connections = B2 step 4 (opt-in). |

### B2. Port plan for Codex provider compaction

1. `src/core/config/model_capabilities.zig`: `ProviderCompaction = enum { anthropic, openai, responses_trigger }`.
   `vercel_protocol.zig` compares with `== .openai`/`.anthropic`, so it is unaffected; fix any exhaustive switch the compiler reports.
2. `src/gateway/openai_codex.zig`
   - `agent_stream_provider.provider_compaction_fn = codexProviderCompaction` returning `.responses_trigger` for every
     model the Codex catalog serves (byok enabled V2 for all Codex models).
   - `buildRequest`: when `request.provider_options.compaction == .responses_trigger`, after `writeResponsesInput` append
     `,{"type":"compaction_trigger"}` as the last input item (exactly once; port byok `validateV2Input` as a debug assert),
     keep `stream:true`, `include:["reasoning.encrypted_content"]`, tools as sent (byok kept `tool_choice:auto`,
     `parallel_tool_calls:true`, no `max_output_tokens`).
   - Headers: `x-codex-beta-features: remote_compaction_v2` only on that request (thread the flag from
     `RequestData.provider_options.compaction` into `extraHeaders`).
   - SSE: treat `response.output_item.done` with `item.type == "compaction"` as a provider-state item: keep the raw item
     (`{"type":"compaction","encrypted_content":...}`, plus `id` if present) in `provider_state_json` /
     `completion.provider_replay.parts_json` so `text_completion.sendProviderCompaction` gets a block with empty `text`
     (as upstream documents for "OpenAI's sealed item"). Reject a reply with zero or more than one compaction item as
     `.failed` (`FailureReason.provider`), mirroring byok `responses_compaction.zig` validation.
   - Replay: `responses_protocol.selectReplayParts` / `writeResponsesInput` must emit a stored `compaction` part verbatim as
     an input item ahead of the kept turns. Port byok's tests from `responses_compaction.zig` (trigger placement, duplicate
     trigger, output item parse) and invert `openai_codex.zig:487`.
3. `src/core/agent/runtime/text_completion.zig CompactorCaller`
   - `caller()`: `.provider_compaction = self.stream_provider.providerCompaction(self.model)` for every provider (drop the
     `self.provider == .gateway` guard; keep `fallback_model` gated to `.gateway`).
   - `compactWithProvider`: same guard removal. Its prefix check and 401-renewal path already fit Codex; the
     `updates_refused` branch is gateway-specific and stays inert.
   - Consequence to accept: `ModelCaller.bindsReasoning()` is `provider_compaction != null`, so on Codex fx's own fallback
     summary keeps no raw turns (`window.chooseEverything`). This matches byok, whose remote checkpoint replaced the whole
     history.
4. Optional, gated: configured `openai-responses` connections (`configured_responses.zig`, `configured_transport.zig`) get
   the same trigger only when the connection's settings opt in (new boolean, e.g. `"remote_compaction": true` in
   `configured_provider.zig`), since third-party Responses servers reject unknown input items. byok's
   `openai_responses_byok` route (api.openai.com) used V2; enable it by default only for that host.
5. Binding hardening: when writing a Codex compaction block, add an fx-only field `"fx_binding":"<sha256 hex of account_id>"`
   to the stored part (strip it in `writeResponsesInput`); `selectReplayParts` drops the block (fx summary text is used, as for
   a model switch) when the current `account_id` digest differs. For configured connections use the API-key digest +
   endpoint as byok did. Port byok's `responses_compaction_binding.zig` tests as the acceptance cases.
6. Deterministic fallback in `src/core/compactor/compactor.zig compact`: wrap the `summarize.compact(work, .{...},
   summarizer.model(), request.records)` call; on `error.ModelFailed`, `error.SummaryIncomplete` or `error.SummaryTooLong`
   (never `Cancelled`/`OutOfMemory`) re-run it with `.notes = false` (no model call) and mark the result
   `fallback_used = "deterministic"`; emit `trace.failure(.., "summary_fallback", ...)`. The orchestrator surfaces a notice
   with byok's text "Context compacted with a bounded local fallback after the active model failed (<reason>). Recent
   conversation evidence was kept." `scripts/check-compactor-boundary.sh` must still pass (no new imports).
7. Do not port: `byok:src/core/agent/runtime/compaction.zig`, `compaction_prompt.md`, `responses_compaction_provider.zig`,
   `provider_route.zig` (route table; upstream's provider ids replace it), byok `docs/compaction.md` (rewrite as a short fork
   note describing steps 2-6).

---

### B3. As built (stage 3c)

- Codex (`src/gateway/openai_codex.zig`, and the host transport in `host_openai_codex.zig`) names
  `.responses_trigger` for every model. A compaction request is the conversation's own streamed request
  with `{"type":"compaction_trigger"}` as the last input item and `x-codex-beta-features:
  remote_compaction_v2`. The reply's kept items (`provider_state_json`) must hold exactly one
  `compaction` item, last, with non-empty `encrypted_content`, and no trigger (`validateCompactionReply`);
  anything else is a failed block and fx writes its own summary.
- `responses_protocol` keeps a `compaction` output item like a hosted search item (output order, beside
  reasoning), keeps it under any replay selection, and writes it back verbatim; a stored trigger is refused,
  so a request holds one trigger.
- `CompactorCaller` asks any route whose stream names a compaction (no AI Gateway guard; the fallback
  summary model stays the Gateway's). Consequence: on Codex, fx's own summary keeps no raw turns. The
  TUI `/compact` defers to the next message for Codex too, so it gets the remote block; ACP `/compact`
  has no conversation and writes fx's summary.
- Checkpoint binding to the account (step 5) is not built: the ChatGPT account id is read from the
  token in the transport, not known where the request body is built, and host-managed credentials carry
  none. Replay stays filtered by provider and model.
- Last resort (step 6): when the summary model fails (`ModelFailed`, `SummaryIncomplete`,
  `SummaryTooLong`; never after a cancel), `compactor.compact` writes `summarize.compact(.notes = false)`,
  traces `summary_fallback`, sets `Result.fallback_reason`, and the orchestrator pushes the session notice
  "Context compacted with a bounded local fallback after the active model failed (<reason>). Recent
  conversation evidence was kept."

## C. Remove MCP and user hooks from vercel/main

### C1. Scope and what to keep

Remove (about 95k lines of Zig):
- MCP: `src/mcp/` (33 files, engine/protocol/io/auth), `src/core/mcp/` (27), `src/core/mcp_host/` (29: host, shared-server
  owner process `fx --fx-internal-mcp-owner`, logins, `/mcp` menu model, Slack MCP preset), `src/core/tool_bridge/` (6:
  the `fx mcp call` socket bridge), `src/builtins/mcp.zig`, `src/core/tooling/tool_mcp_registry.zig`,
  `tool_mcp_runtime.zig`, `src/core/agents/mcp_call_agent.zig`, `src/acp/mcp_servers.zig`, `src/acp/mcp_call_lease.zig`,
  `src/core/app/app_mcp_runtime.zig`, `app_mcp_reload_job.zig`, `src/ui/footer/mcp_host_menu_presentation.zig`,
  `src/core/mods/mcp_config.zig`.
- User hooks: `src/hooks/` (10, engine), `src/core/hooks_host/` (11, loader, trust file `~/.fx/hooks-trust.json`,
  process runner), `src/core/agent/runtime/user_hooks.zig` (4114 lines, reduce to a stub then delete),
  `src/core/cli/hook_verbs.zig`, `src/core/app/app_hook_gate_runtime.zig`, `app_hook_job_runtime.zig`,
  `app_folder_trust_runtime.zig` (`/trust` exists only for hooks and `.mcp.json`).

**Keep** (internal event hooks, not user hooks): `src/core/hooks/` (`definitions.zig`: `pre_tool_use`, `stop`,
`post_turn_end`, `attention_required` handler registry), `src/builtins/hooks.zig` + `src/builtins/hooks/herdr.zig`,
`notifications.zig`, `src/acp/libfx_hooks.zig` (semantic observer), `src/core/shell_command/safe_git.zig`'s use of
`core/hooks`, and build.zig's `hooks` build option (fault/trace test hooks of the session manager, unrelated).
Keep the `toolbox` tool (skills, custom tools, built-in tools) minus its MCP rows and MCP `run` path.

### C2. Shared utilities that live under MCP dirs (move first)

| file | used by | move to |
| --- | --- | --- |
| `src/core/mcp/atomic_value.zig` | `core/agent/worker_runtime.zig`, `core/session/session_adapter.zig`, `gateway/client.zig` | `src/core/shared/atomic_value.zig` |
| `src/core/mcp/json_number.zig` | `core/tool_repair/tool_repair.zig` | `src/core/tool_repair/json_number.zig` |
| `src/core/mcp/tool_names.zig` (`olderFxAliasOf`, permission names) | `permissions/permissions.zig`, `session/session_commands.zig`, `output_contracts.zig`, `cli_surface.zig`, `user_hooks.zig` | delete the MCP alias branches in `permissions.zig` (~1310-1380) and session commands; nothing else needs it |
| `src/core/mcp/tool_call_identities.zig` | `session/session_persistence.zig` (`tool_identities` field), `session_sink.restoreToolIdentities`, acp server/sessions; `session_manager/schema.zig` documents the field | keep decode-tolerant: delete the module, keep the JSON key ignored on read so old sessions load; drop the replay identity decoration |
| `src/mcp/io/http.zig` | `core/shared/tls_roots.zig` test only (line ~525) | delete that test |
| `src/core/mcp/tool_words.zig` | presentation in `tool_presentation.zig` (agent + tooling), `ui/transcript/*`, `acp/tool_call_presentation.zig`, `tool_dispatch.zig` | delete the MCP branches (calls named `mcp__server__tool`) |
| `src/core/mcp/tool_result.zig` | `agent/runtime/tool_presentation.zig`, `trace_report.zig` | delete MCP branches |
| `src/core/mcp/access_policy.zig` | subagent `domain.zig`, `authority.zig`, `tool_host.zig`, `agent_adapter.zig`, acp server, `app_session_runtime.zig`, `tool_runtime.zig` | delete `mcp_view` fields and the `authority.zig ~604-727` MCP lookup |
| `src/core/mcp/elicitation*.zig`, `mrtr.zig` | `runner/setup_host.zig` (wire constants), `cli_ask.zig`, `app_agent_runtime.zig`, `tool_mcp_runtime.zig` | delete; inline the two constants `setup_host.zig` needs or drop its MCP elicitation path |
| `src/core/mcp/http_config.zig` | `napi_core_main.zig` (libfx) | delete libfx MCP config entrypoint |

### C3. Ordered removal (each step compiles and `zig build test` passes)

1. **Move shared utilities** (C2 table rows 1-2) and update imports. No behavior change.
2. **Compile-time switch.** Add `src/core/shared/features.zig` with `pub const user_hooks = false; pub const mcp = false;`.
   Upstream already compiles without both on wasm/libfx (`host_target.is_wasm` guards in `user_hooks.zig` 110-456,
   `lifecycle.zig: UserHooksRuntime = if (is_wasm) opaque {} else hooks_host.Runtime`, `acp/server.zig: UserHooksSlot`,
   `build_options.libfx` guards around mods/MCP). Change those guards to `!features.user_hooks` / `!features.mcp` so the
   native build takes the stub path. Zig imports are lazy, so dead modules stop being analyzed.
3. **User hooks call sites** (delete, keep signatures neutral where the orchestrator needs them):
   - `src/core/agent/runtime/user_hooks.zig`: reduce to the wasm stub surface (`TurnHooks` with no-op `preModelRequest`,
     `postModelRequest`, `stopPending`, `InstructionFilterState`, `preCompact` returning `{.instructions=null,
     .blocked_notice=null}`); drop `hooks_host`/`hooks`/`tool_names` imports. Later inline and delete (step 8).
   - `src/core/agent/runtime/lifecycle.zig`: remove `UserHooksRuntime` and `LifecycleContext.user_hooks`; fix callers:
     `orchestrator.processAgentPrompt` (`hooks_runtime.refresh()`), `acp/prompt.zig` (`.user_hooks = state.hooksRuntime()`
     at 2661, 5054, and `preCompact` at 2145), `subagent/agent_adapter.zig` (`user_hooks` field ~75, 492),
     `app_agent_runtime.zig`, `app_callbacks.zig`, `app_session_runtime.zig`, `session_commands.zig`, `cli_ask.zig`,
     `tool_batch.zig`, `acp/workspace_binding.zig`.
   - Orchestrator PreCompact block path: `orchestrator.zig ~6729-6750` and `types.zig:739` error
     `CompactionBlockedByHook`: delete.
   - `src/acp/server.zig`: remove `hooks_host` import, `UserHooksSlot`, `hooksRuntime()`.
   - `src/core/permissions/permissions.zig:414` (`hooks_host.trust.path`): delete the trust-file reader.
   - `src/core/output/output_contracts.zig`, `child_env/child_env.zig`, `shared/close_latch.zig`, `app_bootstrap_runtime.zig`:
     drop hook runtime start/stop and hook status output.
   - Config: `experimental_hooks` in `config/settings_store.zig` (125, 1474-1482), `config_runtime.zig` (96, 204, 1562,
     2663), `startup_state.zig`, `cli/cli_config.zig`, `worker_runtime.zig`: delete; keep reading `experimental.hooks`
     as an ignored unknown key so existing settings files still load.
4. **User-hooks surfaces**: `fx hook` (`cli/hook_verbs.zig`, `cli_surface.zig` parse/dispatch + tests at ~4291/4301,
   `builtins/commands.zig` top-level `.hook` entry ~484/708, `hook_option_docs` ~244/907/942, `cli/completion.zig` trust
   entry ~469), slash `/hook` `/hooks` `/trust` (`builtins/commands.zig` 1016, 1034, tests 1149/1167/1185;
   `slash_commands/command_router.zig` 176-209, 278-280, tests ~398-402; handlers in `app_commands.zig`),
   `app_hook_gate_runtime.zig` (permission-mode/model changes no longer wait on hooks: apply them directly in
   `app_commands.collectHookGateFacts` callers), `app_hook_job_runtime.zig`, `app_folder_trust_runtime.zig`,
   `app_render_runtime.zig` trust rows, `doctor_runtime.zig:1123` hooks probe.
5. **MCP call sites** (largest; do in this order):
   a. Tool layer: `tooling/tool_runtime.zig` (594 refs: MCP dispatch, `mcp_call_client`, bridge `AgentBridge` ~1090,
      tests ~10272), `tool_dispatch.zig` (`mcp_call_capability` ~37/371), `tooling/toolbox.zig` (drop server rows and
      `mcp_call_hint` ~591), `tools/capabilities/toolbox.zig` (drop `run` of MCP tools and the fake capability in tests
      ~935-1141), `tools/shell/shell.zig` (bridge registration of each command, ~13, ~1130), delete
      `tool_mcp_registry.zig`, `tool_mcp_runtime.zig`.
   b. Agents/subagents: `core/agents/agents.zig` (`McpCallBuild`, `setMcpCallWake`), `agents/agent.zig:19`, delete
      `mcp_call_agent.zig`; `subagent/agent_adapter.zig` (bridge + capability), `authority.zig`/`domain.zig`/`tool_host.zig`
      `mcp_view`.
   c. Session/persistence: C2 `tool_call_identities` handling; `session_adapter.zig`, `app_session_runtime.zig`
      (`operation_control`, `access_policy`).
   d. ACP: `acp/sessions.zig` (`appendMcpConfigs`, project/workspace config, fake server): **still accept** `mcpServers`
      in `session/new|load|resume` (ACP requires the field; infx sends `[]`); ignore an empty array, and reply -32602
      "MCP servers are not supported" for a non-empty one. `acp/server.zig`: remove `mcp_message` method (`mcp/message`),
      `ActiveSessionState.mcp_host`, `tool_identities`, `mcp_call_bridge`; `acp/types.zig AgentCapabilities`: set
      `mcpCapabilities` to `{http:false,sse:false,acp:false}` and drop the fields. `acp/prompt.zig` (235 refs: dynamic
      toolbox MCP servers ~2650, elicitation, MRTR, fake server). `acp/tool_call_presentation.zig`. Delete
      `mcp_servers.zig`, `mcp_call_lease.zig`.
   e. App/TUI: `app_mcp_runtime.zig`, `app_mcp_reload_job.zig` (delete); `app_input_runtime.zig` (`/mcp` menu),
      `app_entry_runtime.zig`, `app_lifecycle.zig`, `app_bootstrap_runtime.zig`, `app_commands.zig`, `input_submit_runtime.zig`
      (`mcp_reload_skipped_notice` ~908), `input_completion_runtime.zig`, `app_agents_runtime.zig`, `app_control_runtime.zig`,
      `app_render_runtime.zig`, `app_callbacks.zig`, `app_worker_runtime.zig`, `app_mods_runtime.zig`, `trace_report.zig`,
      `ui/footer/mcp_host_menu_presentation.zig` (delete), `ui/transcript/runtime.zig`, `tool_group_projection.zig`.
      Slash `/mcp` (`builtins/commands.zig:1015`, router `.mcp`).
   f. CLI: `fx mcp` (`mcp_host/verbs.zig` via `cli_surface.zig`, `builtins/commands.zig` `.mcp` ~476/707, approve docs
      ~264-285), `fx doctor mcp` (`doctor_areas.Area.mcp`, `doctor_runtime.zig`, `doctor_probes.zig:579`),
      `fx status` MCP health (`output_contracts.zig`), `cli_ask.zig` (elicitation, bridge), `auth/auth_runtime.zig`
      (`kept_sign_outs`), `runner/setup_host.zig`.
   g. Config: `config_runtime.zig`/`settings_store.zig` `project_mcp` patch + `ProjectMcpChoices` (~2067-2102, 2453),
      `profile_paths.mcpConfigPath` (`~/.fx/mcp.json`), `.mcp.json` discovery. Leave old files untouched on disk.
   h. Mods: `mods/manifest.zig` keep `"mcp"` in `known_fields` but ignore it (so installed mods still load), delete
      `mods/mcp_config.zig` and its users in `mods/registry.zig`, `pins.zig`, `verbs.zig`, `builtins/mcp.zig`.
   i. Entry: `src/main.zig` (304 refs: `mcp_owner.isModeRaw/run` ~5193-5204, module re-exports for tests), `napi_core_main.zig`.
6. **Delete directories**: `src/mcp/`, `src/core/mcp/`, `src/core/mcp_host/`, `src/core/tool_bridge/`, `src/hooks/`,
   `src/core/hooks_host/`, and the files named in C1; remove their entries from `src/unit_test_files.zig` and
   `src/fuzz_targets.zig` (hooks decoder tests, MCP wire/config fuzzers).
7. **Tests, TLA, CI, scripts, docs**:
   - `tests/e2e`: delete `hooks-*.test.ts`, `hooks-helpers.ts`, `tui-hooks.test.ts`, `mcp-*.ts`, `tui-mcp-*.test.ts`,
     MCP fixtures in `tests/e2e/fixtures/` (`mcp-modern-http.ts` etc.); grep remaining e2e for `mcp`/`/trust`.
   - `tests/tla/hooks`, `tests/tla/mcp`, `tests/tla/mcp_call`, `tests/tla/mcp_host`, `tests/tla/drivers/{mcp,mcp_call,mcp_host}`;
     check `tests/tla/toolbox` (RunNeedsAdmission covers MCP run) and `tests/tla/subagent` for MCP actions and trim them.
   - `.github/workflows/ci.yml`: jobs `tla-mcp` (~1283), `tla-mcp-host-models` (~1335), `tla-mcp-host` (~1384), the
     `tests/tla/hooks/check.sh` step (~364), the `needs:` list (~471), `ci-need` output `mcp` (~537), SDK MCP adapter steps
     (~801, 851, 956-957), benchmark `mcp_tools_ready_test` (~269); delete `.github/workflows/tla-mcp-call.yml`.
   - `scripts/check-hooks-boundary.sh`, `scripts/check-tool-bridge-boundary.sh`, their entries in `scripts/check_boundaries.py`,
     MCP reasons in `scripts/detect-ci-need.sh` (lines 16-43, 112-118), `scripts/check_cli_shape.py`, `unit_test_shards.py`,
     `zig_facts.py`, `child_process.py`, `sdk-model-check.sh`.
   - `sdk/`: `sdk/types/mcp.d.ts`, `sdk/tests/test-mcp-adapter.mjs`, MCP exports in `sdk/types/{browser,wasm}.d.ts`.
   - `benchmarks/mcp_tools_ready*`.
   - `src/protocol/spec/acp/v1/*.json`, `meta.unstable.json`, `sh-fx.md`: drop MCP and user-hook sections.
   - README/AGENTS.md: restore byok's line "MCP is intentionally unsupported in this fork; do not reintroduce its
     configuration, transports, tools, menus, or authentication" and add the same for user hooks.
8. **Final cleanup**: inline the `user_hooks.zig` stub into its callers and delete it; delete `features.zig` flags once no
   guard remains. Grep gates: `rg -n "mcp|hooks_host|user_hooks|hook_verbs|tool_bridge|/trust" src` returns only
   `core/hooks`, `builtins/hooks`, `libfx_hooks`, and intentional "unsupported" messages.

### C4. Dependencies to flag

- **Toolbox** (`tooling/toolbox.zig`, `tools/capabilities/toolbox.zig`, `tests/tla/toolbox`): lists MCP servers and
  runs MCP tools through the bridge. Keep for skills/custom/builtins; delete MCP parts.
- **Subagents**: inherit an MCP view (`authority.zig mcp_view`) and user hooks (`agent_adapter.zig user_hooks`); both go.
- **Mods**: manifest `mcp` servers (`mods/mcp_config.zig`); tolerate the key, ignore the servers. Mods' own JS hooks
  (core/hosts) are not user hooks and stay.
- **Permissions**: MCP alias matching and the hooks trust path in `permissions.zig`; permission rules naming `mcp__*`
  become inert.
- **Compaction**: PreCompact hooks feed `compactor.Request.instructions` and can block compaction
  (`CompactionBlockedByHook`); after removal `instructions` stays null. The compactor's checkpoint still lists "MCP tools
  it used" (`checkpoint.zig`, `ledger.zig`); harmless, leave it (old checkpoints decode).
- **Session format**: `tool_identities` in v2 logs and session_manager schema; keep tolerant decode.
- **Model change / permission-mode change gate** (`app_hook_gate_runtime.zig`): changes must apply directly once removed.
- **Remote runner** (`core/runner/setup_host.zig`, `runner/vercel/*`) uses MCP elicitation constants; drop that path
  (the Vercel runner is itself a removal candidate in the BYOK spec).
- **libfx/napi** (`napi_core_main.zig` MCP http config) and the JS SDK MCP adapter.
- infx: unaffected as long as `session/new` still accepts `"mcpServers":[]` (C3 step 5d).
