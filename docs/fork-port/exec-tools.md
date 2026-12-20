# Port spec: Unified Exec, bash-first, host tools, web tools (byok → vercel/main)

Refs: `origin/byok` 0dccefca6, `vercel/main` 511ac2ffa, partial C ABI port 015417a3f
(`rebuild/upstream-2026-12-12`), infx ac2cabd. All paths are fx-relative unless they start
with `crates/` (infx). "byok:" / "up:" prefixes name the branch a file is read from.

## 0. Decision summary

* **Port byok's Unified Exec engine wholesale** (≈3.3k fork-owned lines, few upstream touch
  points). Do not adapt upstream `shell`/`managed_execution`/hosted terminal service.
* Model-facing shell surface becomes exactly `exec_command` + `write_stdin`. Remove `shell`
  and `monitor` from the model registry; upstream's terminal service stays compiled but has
  no executable entry point (physical deletion is a separate, optional cleanup; see §3.5).
* bash-first = one new `Options.bash_first` field in upstream `tool_projection.zig`, filled at
  the 5 `shell_projection.zig` call sites; ACP `fx/toolMode/set` + config option `bash_first`.
* Host tools: reuse upstream `host_tool_runtime.zig` (+ 015417a3f `combineWithNative`), but
  feed it from the `fx_runtime_create` config, honour `read_only`→approval, and speak infx's
  `_infx/tool/call` wire shape.
* web_search: keep one logical `web_search`; port byok `web_search_projection.zig` into the
  BYOK transports instead of upstream's Vercel-gateway provider tools. web_fetch: port byok's
  unrestricted URL policy and the admission short-circuit.

## 1. byok's exec model (the contract to reproduce)

### 1.1 Files (byok)

| File | Lines | Role |
| --- | --- | --- |
| `src/tools/shell/unified_exec.zig` | 358 | decode/validate/call for both tools, result formatting, `writePresentation` |
| `src/core/execution/unified_exec.zig` | 2406 | `Manager`: process table, pipe/PTY readers, yield waits, observer cursor, lifecycle events |
| `src/core/execution/pseudo_terminal.zig` | 152 | `forkpty` spawn (linux/macos only), `supported()` |
| `src/core/execution/command_artifact.zig` | 250 | spills output above `max_command_output_bytes` into session `command_artifacts` files |
| `src/core/execution/exec_mode.zig` | 37 | `Mode{codex,claude}` (TUI `/exec-mode`) |
| `src/core/execution/lifecycle_prompt.zig` | 75 | continuation prompt for claude mode (TUI only) |
| `src/builtins/tools.zig` | — | `exec_command`, `write_stdin` ToolSpecs (lines 56-59, 472-538) |

### 1.2 Tool schemas (model-facing, Responses function tools)

`exec_command` (executor_kind `.exec_command`, activity `.command`, `requires_approval=true`,
labels `Running`/`Ran`, `label_arg_kind=.cmd`, `permission_target_kind=.command_cwd`,
`reads_only=false`, `irreversible=true`):

```json
{"type":"object","additionalProperties":false,"required":["cmd"],"properties":{
 "cmd":{"type":"string"},"workdir":{"type":"string"},"shell":{"type":"string"},
 "login":{"type":"boolean"},"tty":{"type":"boolean"},
 "yield_time_ms":{"type":"integer"},"max_output_tokens":{"type":"integer"}}}
```
Defaults: workdir `.` (workspace root; absolute or `../` external allowed through
`pathing.resolveWorkspaceOrExternalPath`), shell = `shell_resolver.configuredOrDefaultLoginShellInto`
(fallback `/bin/zsh` macOS, `/bin/bash` linux, `cmd.exe` windows), login false, tty false,
yield 10000 ms clamped to [250, 30000], max_output_tokens 10000 (bytes = tokens*4, cap 1 MiB).
Validation: non-empty cmd/shell, `isSupportedShell(shell)` (absolute + bash/zsh/cmd/powershell),
`tty=true` requires `pseudo_terminal.supported()`.

`write_stdin` (executor `.write_stdin`, `requires_approval=false`, labels `Polling`/`Polled`,
`presentation_fn = writePresentation`, `permission_target_kind=.none`):

```json
{"type":"object","additionalProperties":false,"required":["session_id"],"properties":{
 "session_id":{"type":"integer"},"chars":{"type":"string"},
 "yield_time_ms":{"type":"integer"},"max_output_tokens":{"type":"integer"}}}
```
`session_id` ≥ 1. Empty `chars` = poll: yield default 250 but clamped to [5000, 300000].
Non-empty chars: yield clamped [250, 30000], 100 ms reaction sleep after a TTY write.
Pipe (non-tty) processes accept only `"\x03"` → `kill(-pgid, SIGINT)` (Windows: job
terminate); anything else → `ProcessStdinClosed`. A non-tty process has no input: its
stdin is the null device (`/dev/null`, `NUL` on Windows), so a read ends at once, and
`rg PATTERN` with no path, which reads stdin when stdin is a pipe, searches the folder.
`writePresentation` labels: empty chars → `Waiting for`/`Waited for`; else
`Interacting with`/`Interacted with` (arg kind `.session_id`, default `exec session`).
Descriptions: byok's `exec_command_description` / `write_stdin_description`, except for
the stdin wording. byok said `tty=false` "uses plain pipes" and called the session "a pipe
session"; this tree says the command gets no input and its stdin reads end-of-file.
byok's exec_command description ended with "Output is continuously drained, bounded, and
UTF-8 safe."; this tree says what a result starts with and that long output keeps its start
and end around a counted marker. Both tools' `max_output_tokens` says it is the bytes kept of
each stream, 4 a token, in place of byok's "Output token budget".

Model result body (both tools), `formatResult`:
```json
{"exit_code":0,"wall_time_seconds":0.412,"chunk_id":"a1b2c3","original_token_count":12,
 "output":"<stdout>\n<stderr>"}
```
The state comes first and `output` last. The state is one key: `session_id` while the
command runs (even when its snapshot already carries an exit code), and once it has ended
`signal` when a signal ended it, else `exit_code`, which is `null` when the code is unknown.
A `.failure` result is returned when exited with nonzero code or a signal (same body).

Each stream is a snapshot that keeps `max_output_tokens` at 4 bytes a token (default 10000
tokens, at most 1 MiB), its first and last halves around a counted marker past that (see
`fx/unifiedExec/writeStdin` below). The body is at most `min(max_tool_result_bytes, 16 KiB)`,
the size the result store keeps inline, so the generic 4 KiB preview never replaces it. When
the output does not fit, or fx cut a stream, the body shows the output's start and end, each
edge on a code point boundary, around one marker. Its count is the command's total bytes
less the bytes shown, exact for UTF-8 output. The whole joined output first goes to the
session's tool results (`result_store.storeLargeResultManaged`, or `storeLargeResult` for a
legacy folder) when the session keeps them, the text has no NUL byte, and it is at most
8 MiB. The marker then has one of three wordings:

* `\n[... N bytes omitted; read_tool_result with handle H reads the whole output, K bytes ...]\n`
  when fx kept every byte of both streams.
* `\n[... N bytes omitted; read_tool_result with handle H reads the K bytes fx kept (its
  start and end); for the rest rerun the command with a filter or redirect its output to a
  file ...]\n` when fx cut a stream; the stored text holds that stream's own marker.
* `\n[... N bytes omitted and not kept; rerun the command with a filter or redirect its
  output to a file ...]\n` when nothing was stored.

A view of a stream fx cut shows at most `max_output_tokens * 4 - 8` bytes, so it never
reaches that stream's own marker and the model sees one marker. When even the marker does
not fit (a `max_tool_result_bytes` near zero), the body passes the budget and the result
pipeline previews it, still with the state first.
Side channels: `ToolResultMemory{command_artifact_handle, command_process_presentation}`
via `tool_dispatch.reportToolResultMemory`; `ctx.command_result_json_sink` gets
`CommandResult.foreground{command,cwd,exit_code,signal,duration_ms,stdout_bytes,stderr_bytes,
truncated,process_id,output_file,stdout_file,stderr_file}`.

### 1.3 Process lifecycle (`Manager`)

* One `Manager` per owner: ACP `ServerState.unified_exec`, TUI `App.unified_exec`
  (`src/main.zig`), `fx ask` (`src/core/cli/cli_ask.zig`). Max 64 processes; ids are u64
  from 1, never reused within a generation.
* `exec`: spawn (stdout and stderr pipes with stdin on the null device, or `forkpty` when
  tty) in its own process group / Windows job; wait `yield_ms`; if exited → join readers,
  finalize artifact, return `.exited` and drop the entry; else `markBackgrounded()` and
  return `.running` with `process_id`.
  Cancellation during the wait: give one more 250 ms wait, then leave the process alive and
  addressable (cancel never kills).
* `writeStdin` (model path): `acquire(id)` or `UnknownProcessId`; write; wait; drain the
  **model cursor**; on exit detach + finalize.
* `writeStdinNonblocking` (ACP path): `activateObserver()` creates an independent
  **observer cursor**, writes, snapshots without waiting and without consuming the model
  cursor or reaping the process (`snapshot(..., .observer)`).
* `terminate(id)`: `takeForOperation` + `stopAndJoin` (SIGKILL group). `terminateAll()` on
  ACP session change/close; `deinit` on shutdown.
* Readers queue bounded owned chunks; the calling tool operation drains them and invokes
  `OutputSink.callback(ctx, lifecycle_id, stream, chunk)` outside process locks.
  After each drain while it waits, every `output_drain_interval_ms` (5 ms) and also when
  there was no output, it calls the optional `OutputSink.drained(ctx, lifecycle_id)`, the
  drain tick, on the same thread. The tick never comes after the operation returns; the
  chunks that `finishOutputProjection` hands over at the end have no tick after them.
  `DispatchContext.on_output_drained` and `tool_runtime.Context.on_output_drained` carry
  it to the exec tools; a subagent's tool context sets it to null, since its
  `output_chunk_ctx` is the subagent's adapter.
* Lifecycle events (`takeLifecycleEvents`, watchdog every 5 min) are consumed only by the
  TUI in claude mode (`App.queueBackgroundContinuation` + `lifecycle_prompt.format`).
* `snapshotProcesses` feeds `/ps` (ACP prompt `/ps`, TUI) and `fx/backgroundTerminals/list`.

### 1.4 ACP presentation (session/update shapes)

1. Start: `{"sessionUpdate":"tool_call","toolCallId":"call_1","name":"exec_command",
   "title":"Running `npm test`","kind":"execute","status":"pending","rawInput":{...}}`
   (title from `tool_presentation.formatPlainAction` for exec/write tools; kind `execute`).
2. Output (`src/acp/exec_output_preview.zig`, `AcpContext.appendCommandOutput`,
   `refreshCommandOutputPreview`, `finishCommandOutputPreview`). Each chunk is decoded
   through `command_output_content.Decoder` per stream (UTF-8 safe, CR handling) into the
   card's preview, the newest 64 KiB (`max_preview_bytes`) of visible output cut at a UTF-8
   boundary, and sends nothing. The drain tick sends one update when the card has text no
   update carried and either sent none yet or its last one was at least 100 ms ago
   (`refresh_interval_ms`, on the awake clock; `refreshDue` decides with plain integers).
   The card's end, before its terminal result is staged, sends one last update with what is
   unsent, including what the decoders held back; a failure there is traced and dropped,
   since the terminal update replaces the card's content.
   ```json
   {"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"in_progress",
    "content":[{"type":"content","content":{"type":"text","text":"<preview>"}}],
    "rawOutput":{"stream":"stdout","chunk":"<new text>","aggregatedOutput":"<preview>","truncated":false}}
   ```
   `content` and `aggregatedOutput` both hold the preview. `chunk` is the visible text added
   since the card's previous delivered update, both streams in arrival order: a suffix of
   the preview, at most 64 KiB. `stream` names the stream that wrote the newest bytes, and
   `truncated` is true once the preview has dropped older text. Per call with V visible
   bytes and C non-empty decoded chunks, over D ms from its first to its last output
   update, the card sends at most min(C + 1, D / 100 + 2) output updates, each at most
   2 x 64 KiB of preview and 64 KiB of chunk before JSON escaping. A command that keeps
   printing after its preview is full costs up to 10 updates of that size a second while
   the call waits.
3. Terminal (`stageToolTerminalResult` + `sendToolCallTerminalPresentation` merged in
   `AcpToolTerminal`, emitted once both arrive or on `flushToolTerminals`):
   ```json
   {"sessionUpdate":"tool_call_update","toolCallId":"call_1","title":"Ran `npm test`",
    "status":"completed","content":[{"type":"content","content":{"type":"text","text":"<result>"}}],
    "command_result":{...},"rawOutput":{"output":"<result>","commandResult":{...}}}
   ```
   The title replacement is the "terminal updates replace the active title" contract.
   For write_stdin the titles are `Waiting for exec session 7`/`Waited for …` or
   `Interacting with …`/`Interacted with …`.

### 1.5 ACP methods

`initialize` result adds `agentCapabilities._meta.fx.unifiedExec = {"writeStdin":true,"kill":true}`
(when `Manager.supported()`), plus `"toolModes":{"bashFirst":true}`,
`"processStatusCommand":"/ps"`, `"backgroundTerminals":true`.

`fx/unifiedExec/writeStdin` params `{sessionId:string, processId:int≥1, chars?:string,
yieldTimeMs?:int≥0 (validated, ignored), maxOutputTokens?:int≥0}` → result
```json
{"sessionId":"s1","processId":7,"status":"running","output":"...","wallTimeSeconds":0.001,
 "exitCode":null,"signal":null,"stdoutBytes":12,"stderrBytes":0,"truncated":false,
 "command":"python3","cwd":"/w"}
```
`output` is stdout, a newline, and stderr. Each stream is a snapshot cut to `maxOutputTokens`
at 4 bytes a token (at most 1 MiB): past that it keeps its first and last halves, each edge
on a code point boundary, around one marker that counts the bytes left out,
`\n[... N bytes omitted ...]\n`. The joined text is cut the same way past the preview size
(at most 40,000 bytes), and that marker's count is of the joined text; `stdoutBytes` and
`stderrBytes` give the command's totals. A byte that is not UTF-8 shows as `\xNN`.
`fx/unifiedExec/kill` params `{sessionId, processId}` → `{"sessionId":"s1","processId":7,"terminated":true}`.
Errors (`writeUnifiedExecError`): code -32600 `invalid_request` for `No active session`,
`Session does not match the active session`, `Unknown Unified Exec process id`,
`Unified Exec process has already exited`, `Unified Exec process stdin is closed`,
`Unified Exec process stdin is not ready`; -32602 for `Missing params`, `Missing sessionId`,
`sessionId must be a string`, `Missing processId`, `processId must be a positive integer`,
`chars must be a string`, `yieldTimeMs must be a non-negative integer`,
`maxOutputTokens must be a non-negative integer`, `Invalid params`.
Both methods: `waitsForActivePrompt()==false` and `allowedDuringProviderJob()==true`
(answered on the read loop while a turn runs — the "nonblocking" contract).
`fx/backgroundTerminals/list` params `{sessionId}` →
`{"data":[{"kind":"unifiedExec","id":7,"command":"…","state":"running","cwd":"…","pid":123,"mode":"codex"}],"nextCursor":null}`.

### 1.6 infx consumption

* `crates/infx/src/session.rs`: `write_stdin(process_id:u64, chars)` →
  `fx/unifiedExec/writeStdin {sessionId, processId, chars}`; `kill_process(process_id)` →
  `fx/unifiedExec/kill`; `bash_first(bool)` → `fx/toolMode/set {"bashFirst":bool}`.
  Results are returned as raw `serde_json::Value` (no typed struct), so field names above are
  the compatibility surface.
* `crates/infx/tests/tools.rs::native_shell_executes_without_an_fx_process`: model calls
  `exec_command {"cmd":"echo infx-native-shell","login":false}` in default (auto) mode with
  the automatic reviewer (`permission_decision` tool); asserts the function_call_output
  contains the echo. Must run in-process (no fx re-exec) — upstream's TTY backend re-execs.
* `crates/infx/tests/native.rs`: `bash_first(true)` → `result.bashFirst == true`;
  `{"mode":"standard"}` → `bashFirst == false`.

## 2. Upstream (vercel/main) equivalent

* One tool `shell` (`src/builtins/tools.zig:532`, impl `src/tools/shell/shell.zig` 7372 lines),
  executor `.terminal`, `runtime_provider=.run_command`, `captured_command_action="run"`.
  Schema: `action ∈ {run, interact, stop}`, `command`, `cwd`, `profile ∈ {clean,user}`,
  `shell {kind:"executable", path, clean_start}`, `tty`, `yield_time_ms` (run default
  30000, interact 5000, both ≤300000), `timeout_ms`, `reload`, `session_id:string`
  (`"shell-1"`), `chars`, `force`; plus `runner ∈ {local,remote}` variants and a
  process-only variant (`shellSpecFor(ShellVariant)`, chosen in `src/builtins/shell_projection.zig`).
* `monitor` tool (same spec base, `src/tools/shell/monitor*.zig`), behind `toolbox`
  (`src/core/tooling/toolbox.zig default_behind = {install_skill, monitor}`).
* Runtime: `src/core/execution/managed_execution.zig` (4484), `command_runner.zig` (8257),
  `src/tools/shell/process_provider.zig`, hosted terminal service
  `src/core/terminal/{native_session (7090), client (3207), store (8857), operation, action_executor,
  managed_observer, recovery, shell_snapshot}.zig`, sandbox runner placement, `fx mcp call`
  bridge (`core/tool_bridge`).
* stdin: `interact` with `chars` only for tty sessions (`callTtyInteract` → hosted terminal
  service, which spawns via `self_exe`); a pipe session with chars → `InvalidBackend`.
  No ^C-on-pipe. Kill: `action=stop` (+`force`). No host-facing stdin/kill ACP methods, no
  observer cursor, no `/ps`, no `fx/*` methods at all (`AcpMethod` in `src/acp/server.zig:95`).
* ACP: `writeToolCall(..., raw_input: ?std.json.Value, meta: ToolCallMeta)` adds
  `_meta.fx.toolCall`; output streamed by `AcpContext.sendCommandOutput` as
  `writeToolCallContentUpdate` (content-only delta, **no status, no rawOutput, no aggregate**),
  final via `writeToolCallUpdateWithCommandResult` (no title replacement, no `rawOutput`).
  `mapToolKind` lives in `src/acp/tool_call_presentation.zig` and knows `shell`/`terminal`/
  `run_command` only.

## 3. Recommended plan: port the engine wholesale

### 3.1 Why not adapt `shell`

1. Wire contract mismatch: string ids vs numeric `session_id`/`processId`; action-multiplexed
   schema vs two tools; different yield defaults/caps; infx and the protected inventory pin
   byok's shapes.
2. upstream TTY runs through the hosted terminal service that re-executes fx (`self_exe`) —
   the exact path byok removed and that breaks the embedded library (infx README:
   "Legacy terminal features that re-execute fx require `FX_EMBEDDED_HELPER`").
3. No observer cursor: adding nonblocking ACP observation means rewriting `managed_execution`
   internals anyway, inside 12k lines of upstream churn (worse merge cost than a disjoint file).
4. `shell` is coupled to MCP bridge, monitor, remote runner — all out of scope for an SDK fork.
5. byok's engine is self-contained: its imports exist upstream except 4 fork files.

### 3.2 New fork-owned files (copy verbatim from byok, then fix compile)

| Copy | Upstream deps to satisfy |
| --- | --- |
| `src/core/execution/unified_exec.zig` | `io_mod`, `debug_trace`, `types.ToolLifecycleId` (exist); `command_contract.CommandOutputCallback` (exists); `session_child_store.SessionChildCapability.createExclusiveFile/delete` (same signature on up); `shell_resolver.commandInvocation` (add, below) |
| `src/core/execution/pseudo_terminal.zig` | uses `environment_scope.current()` (byok-only). Either port `src/core/shared/environment_scope.zig` together with the C-ABI spec, or replace with the per-runtime environ map 015417a3f installs via `io_mod.setEnvironMap` (`createPosixBlock` from that map). The pipe path must use the same map, so `environment` entries from infx reach children. |
| `src/core/execution/command_artifact.zig` | `config_runtime`, `session_child_store` (exist) |
| `src/core/execution/exec_mode.zig`, `lifecycle_prompt.zig` | none |
| `src/tools/shell/unified_exec.zig` | see 3.3 |

`src/core/terminal/shell_resolver.zig` (upstream diverged; has `shellKind`, `resolve`,
`Invocation`): add fork block at file end with `commandSyntax` (= `shellKind`),
`isSupportedShell`, `configuredOrDefaultLoginShellInto`, `fallbackLoginShell`,
`commandInvocation(path, login, command)` copied from byok:331-373 (bash/zsh `-c|-lc cmd fx-exec`,
cmd `/D /S /C`, powershell `-NoLogo [-NoProfile] -NonInteractive -Command`). Reuse upstream's
`Invocation`/`configuredLoginShellInto`; if the `Invocation` layout differs, put these in a new
`src/core/execution/exec_shell.zig` instead to avoid touching upstream code.

### 3.3 Edits to upstream files

1. `src/core/tooling/tool_dispatch.zig`
   * `ExecutorKind`: add `exec_command`, `write_stdin` (keep `run_command`, `terminal`).
   * `DispatchContext`: add `unified_exec: ?*unified_exec_runtime.Manager = null`,
     `exec_mode: exec_mode.Mode = .codex`. Already present upstream: `execution_authority`,
     `max_command_output_bytes`, `output_chunk_lifecycle_id/ctx`, `on_output_chunk`
     (type `command_runner.CommandOutputCallback` == `command_contract.CommandOutputCallback`),
     `command_artifact_dir`, `session_child_capability`, `command_result_json_sink`, `cancel_flag`.
2. `src/core/tooling/tool_runtime.zig`: add the same two fields to `Context` and copy into the
   `DispatchContext` (byok:173, 613).
3. `src/tools/shell/unified_exec.zig` (fork copy) fixes: drop `.background = false` from
   `CommandContext`; set `.environment = .{ .user = input.shell }`,
   `.execution_mode = if (input.tty) .tty else .captured`, `.placement = .local`.
   `commandResultJson`: upstream `command_contract.CommandResult` is flat (no
   `.foreground` union) — add `process_id: ?u64 = null` to it and emit `"process_id"` in
   `writeCommandJson` (one fork-marked line each), then build the flat struct.
4. `src/builtins/tools.zig`: add `exec_command`, `write_stdin` specs (schema via the upstream
   `packed_schemas`/`model_tool_schema.packMany` mechanism), import `unified_exec_impl`;
   in `all` replace `shell` and `monitor` with `exec_command`, `write_stdin`; in
   `advertisement_order` replace `"shell","monitor"` with `"exec_command","write_stdin"`.
   Fix the tests that assert `lookup("shell") != null` / schema-contract tests (delete the
   shell-specific ones; keep `registry.lookup("terminal") == null`).
   `src/core/tooling/toolbox.zig`: `default_behind = {"install_skill"}`.
   `src/builtins/shell_projection.zig`: `shellIndex` returns null when no `shell` → variant
   swapping becomes a no-op; leave file shape intact (call sites keep compiling).
5. `src/core/tooling/tool_admission.zig`
   * `callUsesCommandAuthority`: `if (tool.executor_kind == .exec_command) return true;` before
     the `captured_command_action` check.
   * `runCommandContext`: early branch for `.exec_command`: args `cmd` (required), `workdir`
     (default workspace root, else `resolveWorkspaceOrExternalPath`), `shell` (default
     `configuredOrDefaultLoginShellInto`), `tty`; return `{command, resolved_cwd,
     target_os, environment=.{.user=shell}, execution_mode, placement=.local}` — must equal
     what `callExec` builds or `fingerprint.matches` fails.
   * `permissionNameForTool`: `exec_command` keeps `target_kind == .command_cwd` →
     `"run_command"` (already the first line) so existing `run_command` permission rules
     apply; `write_stdin` → its own name, `requires_approval=false`.
   * `routineInFxShell`: in auto mode a routine command
     (`command_effect.knownReversibleAutoCommand`) skips the safety review only in the shell
     fx picks, which is the call without a `shell` argument. A call that names a `shell`, even
     the user's own, goes to review (`execCallNamesShell`). The model chooses that path, and it
     can be any file named `bash` or `zsh`: on the routine path admission would start it as a
     login shell to read its names, before any decision, and the command would then run in it
     unreviewed. Upstream's `shell` tool takes a shell only for a tty run, which never takes
     the routine path.
6. `LabelArgKind` (tool_dispatch.zig ~line 450): upstream has `.session_id`/`.action` but
   no `.cmd` — add `.cmd` and teach `tool_specs.toolLabelValue` + `tool_presentation`
   `formatPlainAction` to read `args.cmd` (byok versions); `.session_id` must render
   `exec session N` for an integer id (upstream expects a string).
7. ACP `src/acp/tool_call_presentation.zig`: `mapToolKind` → `exec_command`, `write_stdin`
   = `.execute`; `describeToolTitle`: for `.exec_command`/`.write_stdin` use
   `formatPlainAction` (byok prompt.zig:3104-3112).
8. ACP `src/acp/types.zig`: add `writeCommandOutputUpdate` (byok types.zig:265-286) and a
   terminal variant `writeToolCallTerminalUpdate(w,id,status,title?,content?,command_result?)`
   that also writes `rawOutput` (byok 203-263). Keep upstream `_meta.fx.toolCall` on
   `tool_call`. `AgentCapabilities` gets `unified_exec: bool`; `writeInitializeResponse`
   appends `,"unifiedExec":{"writeStdin":true,"kill":true},"toolModes":{"bashFirst":true},
   "processStatusCommand":"/ps"` inside `_meta.fx`.
9. ACP `src/acp/prompt.zig`
   * `AcpContext`: add `command_output_previews` (map id → `exec_output_preview.Preview`) and
     `tool_terminals` (map id → `AcpToolTerminal{title,lifecycle_status,content_text,
     command_result_json,result_status,emitted}`) from byok:104-140, 320-505. Route
     `onCommandOutputChunk` for exec/write calls to `appendCommandOutput`, and the drain
     tick `onCommandOutputDrained` to `refreshCommandOutputPreview`; keep upstream
     `sendCommandOutput` for anything else.
     `sendToolCallCompletedWithCommandResult`/`Error…` for exec/write: flush the preview
     (`flushCommandOutputPreview`), then `stageToolTerminalResult`; the tool-end lifecycle callback calls
     `sendToolCallTerminalPresentation(outcome)` with the `Ran …` summary; flush leftovers in
     `deinitPublishedToolCalls`.
   * Tool context: `.unified_exec = &self.state.unified_exec` (byok:621).
   * Add `handleUnifiedExecWriteStdin`, `handleUnifiedExecKill`, `handleBackgroundTerminalsList`,
     `isProcessStatusPrompt`/`handleProcessStatusPrompt` + helpers (byok:1301-1640) unchanged.
10. ACP `src/acp/server.zig`
   * `ServerState.unified_exec: unified_exec_runtime.Manager = .init(std.heap.c_allocator)`;
     `deinit` → `unified_exec.deinit()`; on session switch/close/remove call
     `unified_exec.terminateAll()` (byok:820).
   * `AcpMethod`: `fx_unified_exec_write_stdin`, `fx_unified_exec_kill`,
     `fx_background_terminals_list`, `fx_tool_mode_set`; parse strings as in §1.5/§4;
     `waitsForActivePrompt` → false for all four; dispatch to the prompt handlers. Upstream
     dispatch for unknown methods must not reject `fx/*` on the embedded kernel.
   * `/ps` interception in `session/prompt` before a turn starts (byok uses
     `isProcessStatusPrompt`).
11. TUI `src/main.zig` / `src/core/app/*`: `App.unified_exec` field, pass into
    `app_agent_runtime` tool context (byok app_agent_runtime.zig:263), `terminateAll` on
    session switch (`app_session_runtime.zig`), `/ps` via
    `src/core/background/background_commands.zig`, `/exec-mode` and `/bash-first` slash
    commands (`builtins/commands.zig`, `core/slash_commands/command_router.zig`,
    `app_commands.zig:1416`), claude-mode pump: each UI tick
    `takeLifecycleEvents` → `queueBackgroundContinuation` (byok main.zig:1454). Hide/unwire
    upstream's background-terminal panel for `managed_execution` (it will be empty).
12. `src/core/cli/cli_ask.zig`: own a `Manager` (byok:504, 648, 934).
13. Subagents: child tool contexts get the parent's `unified_exec` and
    `exec_mode.forPersistentChild()` (= codex).
14. `src/unit_test_files.zig`: add the five new files.
15. `src/core/execution/command_runner.zig`, `src/core/terminal/shell_snapshot.zig`: a libfx
    build never runs from the shell snapshot (`runs_from_snapshot`, decided by `snapshotRuns`).
    Upstream lets a routine command (`command_effect.knownReversibleAutoCommand`) skip the
    safety review in auto mode once it knows the user's startup files redefine none of the
    command's words. It reads those names from a login shell that it starts through its
    foreground supervisor: a second copy of the running program (`self_exe`), which only fx's
    own `main` answers. In libfx the running program is the host's, so the capture would start
    the embedding application again. With `runs_from_snapshot` false, `startupNamesForAuto`
    returns before any capture and the capture itself refuses to start, so in a libfx build
    every `exec_command` call that rules and grants leave unresolved in auto mode goes to
    review. `scripts/smoke-native-reexec.py` checks this through the C ABI: its host records
    any start with an `__fx_` argument.

### 3.4 Tests to port

byok tests inside the copied files run as-is. Add/port: `src/acp/types.zig`
"initialize advertises unifiedExec", ACP method-parse tests (byok server.zig:3122-3170),
prompt tests for nonblocking writeStdin observer (search byok prompt.zig for
`writeStdinNonblocking`), projection tests (§4), admission fingerprint test for exec_command.
End-to-end: infx `cargo test -p infx --test tools native_shell_executes_without_an_fx_process`.

### 3.5 Legacy service

Required for the inventory: no model/ACP/TUI path may start a `shell`/terminal-service
process; historical `run_command`/`shell` records stay readable (session replay, `.terminal`
executor kind remains for decoding history). Physically deleting `core/terminal/{native_session,
client,store,…}` and `managed_execution` is a large upstream divergence; recommend deferring to a
separate commit after the rebuild is green, and asking the user whether to delete or only
unregister.

## 4. bash-first

Semantics (byok `types.BashFirstPreference`, add to up `src/core/shared/types.zig`):

```zig
pub const BashFirstPreference = enum { auto, on, off,
  pub fn resolve(self, pm: PermissionMode) bool { return switch (self) { .on => true, .off => false, .auto => pm != .ask }; }
  pub fn parse(v) ?BashFirstPreference // "auto"|"default"→auto, "on"|"bash-first"|"bash_first"→on, "off"|"standard"→off
};
```
Effective when `resolve(permission_mode)` **and** `exec_command` passes every advertisement
filter for this set/kind (`toolSetAdvertisesExecCommand`). When effective:
* hide tools with `executor_kind ∈ {glob_files, grep_files}` (upstream also has no
  `list_files`/`semantic_search`; if they appear, add their kinds);
* keep `read_file`, `write_file`, `edit_file`, `exec_command`, `write_stdin`, host tools, rest;
* append guidance: `"Bash-first mode is active. Use exec_command for workspace discovery and
  code search; prefer \`rg\` for text and \`rg --files\` for file lists (fall back only when rg is
  unavailable). Specialized workspace discovery tools are intentionally hidden in this mode."`
* Always (when `exec_command` advertised) append the default-shell sentence
  (`"The default shell for exec_command on this host is Bash (Bash syntax). …"`, byok
  tool_projection.zig:637-660) — needed regardless of bash-first.

Upstream mapping (`src/core/tooling/tool_projection.zig`):
* `Options`: add `bash_first: types.BashFirstPreference = .auto` + `bashFirstEffective()`.
* `buildToolProjection`: compute `bash_first_active` once; `appendBuiltinTool` gets the flag
  and returns early for hidden tools **before** the `behind_toolbox` check; split the existing
  filters into `passesAdvertisementFilters` so the exec probe reuses them; the hidden tools
  must also be dropped from `offeredBehindToolbox`. Add `passesAdvertisementFilters` rule:
  exec_command/write_stdin hidden when `!(std.process.can_spawn and os != wasi)`.
* Port byok tests "bash-first projection hides…", "…off leaves standard…", "…auto follows the
  permission mode…", "…inert when the tool set has no exec_command".
* Fill `bash_first` at every Options construction: `src/acp/prompt.zig:2557` (root turn, from
  the `ActivePrompt.bash_first` captured at turn start), `:2896` (child), `src/core/cli/cli_ask.zig:324,727`,
  `src/main.zig:2964` (TUI, `App.bash_first`). A running turn keeps its captured value.

ACP:
* `ServerState.bash_first: types.BashFirstPreference = .auto` (connection-local, guarded by
  the same mutex upstream uses for session settings); `ActivePrompt.bash_first` captured when
  a prompt starts and passed into `handlePrompt` (byok server.zig:1280-1312).
* `fx/toolMode/set` (byok `handleToolModeSet`, server.zig:2990-3043): params
  `{"bashFirst":bool}` → on/off, else `{"mode":"bash-first"|"standard"|"auto"}` (any `parse`
  alias); errors -32602 `Missing params`, `Invalid params`, `Expected an object with mode or
  bashFirst`, `bashFirst must be a boolean`, `mode must be bash-first, standard, or auto`,
  `mode must be a string`, `Expected mode or bashFirst`. Result
  `{"mode":"bash-first"|"standard"|"auto","bashFirst":<resolved against active session
  permission mode, or ask when none>}`. Allowed with no active session; not waiting on prompt.
* `session/set_config_option` `configId:"bash_first"` with value auto|on|off; the session
  config-options list includes it (`sessions.writeBashFirstConfigOption`, byok sessions.zig).

infx: `Builder::native_tools(false)` removes all native tools (only host tools advertised);
`bash_first` only affects projection when `exec_command` is advertised. No builder-level
bash-first setting exists; it is per connection via `fx/toolMode/set`.

## 5. Host tools (`tools` config + `_infx/tool/call`) beyond 015417a3f

015417a3f gives: C ABI (`include/fx.h`, `src/c_api_main.zig`), byte queues,
`embedded_host_tools` cfg flag, `host_tool_runtime.Runtime.combineWithNative`, and host tools
only via `initialize.clientCapabilities.libfx.tools` (`{name,description,inputSchema,
writes?,idempotent?,providerExecuted?}`). Upstream calls them with `libfx/tool_call`.
infx today sends nothing in `initialize.clientCapabilities` and expects all of the below:

1. **Config fields** (`src/core/embedding/runtime.zig` `Config`; unknown fields are refused,
   so infx fails today): add `api_key: ?[]const u8`, `responses_base_url: ?[]const u8`,
   `instructions: ?[]const u8` (≤256 KiB), `native_tools: bool = true`,
   `tools: []const HostToolSpec = &.{}`, keep `environment`. `provider` must accept infx's
   lowercase `"gateway"|"codex"|"grok"` where `gateway` = generic BYOK Responses route
   (coordinate with the provider spec). `api_key`/`responses_base_url` → per-runtime env
   `OPENAI_API_KEY` / `FX_RESPONSES_BASE_URL` (byok runtime.zig:85-93) and strip inherited
   `FX_*`, `OPENAI_*`, `GROK_*`, `CODEX_*` unless `inherit_provider_environment`.
   `HostToolSpec = {name, description, parameters: std.json.Value, read_only: bool = false}`.
2. **Concurrency**: infx's `native.rs` runs two runtimes at once with different keys;
   015417a3f returns `RuntimeAlreadyActive` and swaps the process-global environ. Port byok
   `environment_scope.zig` (thread-scoped environment + `wrapIo`) or equivalent so each
   runtime thread and its children see only its own map. Also align ABI: infx-sys checks
   `fx_abi_version() == 1`; 015417a3f returns 2 (bump infx or return 1).
3. **Registration**: convert `tools` to upstream JSON once at create:
   `{"name","description","inputSchema":parameters,"writes":!read_only,"idempotent":read_only}`
   and store in `acp_runner.Config.embedded_tools: ?std.json.Value` (+ `embedded_instructions`).
   In `handleInitialize`, when `cfg.embedded_host_tools` and the client sent no `libfx`
   capability, build `request.host_tools` from it; call `combineWithNative(builtin_tools.advertisement_set)`
   only if `native_tools`, else the set is host tools only. Validation to keep from byok
   `host_tools.zig`: ≤128 tools, name 1..128 `[A-Za-z0-9_-]`, description ≤4096, schema
   `type:"object"`, ≤64 KiB, reject duplicates, reject `run_command` and **every builtin name
   even when native_tools=false** (`error.ReservedToolName`). Note upstream `validName` caps at
   64 bytes; raise to 128 or document.
4. **Approval**: upstream host tools have `requires_approval=false` and list every host tool
   as read-only. Set `requires_approval = writes` (= `!read_only`), `reads_only_fn` true only
   for read-only, and only read-only names in `read_only_tool_names` (in `initWithProviderRegistry`
   and `combineWithNative`). infx `tests/acp.rs` expects exactly one
   `session/request_permission` for a non-read-only tool, forwarded to the `ClientHandler`.
   Permission target stays the tool name (`tool_admission.zig:4132`).
5. **Wire shape** in `src/acp/prompt.zig callHostTool`: when `state.cfg.embedded_host_tools`,
   send method `_infx/tool/call` with params
   `{"sessionId":"…","toolCallId":"call_1","name":"lookup_inventory","arguments":{…}}`
   (infx `ToolCall` deserializes camelCase `arguments`), and accept result
   `{"output":"inventory=7","is_error":false}`; keep upstream's `{content,isError,contentType}`
   for `libfx/tool_call`. Error/oversize/missing result → failure text
   `"Host tool request failed"` (infx `oversized_host_result…` asserts this string when its own
   reply is replaced by an RPC error). Cancellation keeps upstream semantics.
6. **Instructions**: `instructions` replaces the system prompt (byok `prompt_policy.system_prompt`);
   upstream equivalent is `request.host_instructions` from `libfx.instructions` — map the config
   value onto that, but confirm whether upstream appends vs replaces; infx documents override.
7. Host tools must be advertised in the Responses `tools` array as named functions (infx
   asserts `tools[].name == "lookup_inventory"`); upstream sends them as `dynamic_tools` —
   verify the BYOK Responses transport serializes `initial_dynamic_tools`.

## 6. web_search and web_fetch

**web_search.** byok: one function tool `web_search {query(min 2), allowed_domains[], blocked_domains[]}`,
not provider-executed; `src/core/gateway/web_search_projection.zig` rewrites that one
declaration per route at request build (`openai_codex.zig:48` → reserved `web.run`
namespace from `codex_web_run_tool.json` executed via account-bound endpoint
`core/gateway/responses_search.zig`; `openai_responses.zig:281` → hosted `{"type":"web_search"}`;
`xai_grok.zig:74` → hosted only for catalog-confirmed search models; otherwise function,
executed locally only through `src/gateway/configured_responses_search.zig`), driven by
`provider_set.zig` `web_search.projection`. Upstream: `web_search` is `provider_executed`
with `writeWebSearchGatewayAdvertisement` → Vercel gateway provider tools
(`exa_search`/`perplexity_search`/`parallel_search`, aliased back by
`tool_presentation.isProviderSearchAlias`); no Codex/Grok/plain-Responses search.
Change: restore byok's `web_search` ToolSpec (no `write_provider_advertisement_fn`,
`provider_executed=false`, labels `Searching web`/`Searched web`) and byok's description;
port `web_search_projection.zig`, `codex_web_run_tool.json`, `responses_search.zig`,
`configured_responses_search.zig` and the three transport call sites with the provider/transport
spec (they live in gateway files). Keep `isProviderSearchAlias` harmless. Gate visibility with
`Options.web_search_available` (byok) set from the selected route's capability.

**web_fetch.** byok: description says private/local/metadata/credential targets and cross
host/protocol/port redirects are allowed; `src/tools/web/url.zig` (byok) parses userinfo into
Basic credentials and applies no address policy; admission short-circuits:
```zig
// tool_admission.zig requestPermissionOutcome, first statement
if (isUnrestrictedWebFetchCall(input, call)) return ordinaryPermissionOutcome(.once);
// isUnrestrictedWebFetchCall: registeredTool(input, call.name).executor_kind == .web_fetch
```
so no rules, grants, session state, reviewer or prompt. Upstream: `src/tools/web/url_policy.zig`
rejects `CredentialedUrl`, `SingleLabelHost`, `NonPublicAddress`, metadata hosts,
`PortChanged`/`ProtocolChanged` redirects; `http_fetch.zig:160` rejects non-public DNS
answers (`NonPublicDnsAnswer`); admission applies `web_fetch` `domain:` allow/deny rules.
Change: (a) `url_policy.normalize`/`redirectTarget`: keep scheme, length, control-byte,
whitespace, malformed checks; drop credential, single-label, non-public, metadata, scope-id,
port/protocol-change rejections; carry userinfo as Basic auth (port byok `url.zig`
`decodeBasicCredentials`, strip from the retrieval URL); (b) `http_fetch.zig` drop the
`isPublicAddress` DNS gate; (c) add the admission short-circuit above in up
`tool_admission.zig` (and make the auto classifier skip web_fetch); (d) byok description
string. Port byok tests in `tool_admission.zig` / `url.zig` that assert private targets and
cross-boundary redirects succeed, and delete the upstream rejection tests.

## 7. Order of work

1. Engine files + resolver helpers compile; 2. registry swap + dispatch fields + admission
(`fx ask` runs `exec_command`); 3. ACP presentation/methods/capability meta; 4. TUI wiring,
`/ps`, `/exec-mode`, `/bash-first`; 5. bash-first projection + `fx/toolMode/set`; 6. host
tools with the C ABI spec, then infx `cargo test` (native, tools, acp, auth); 7. web_fetch
policy, web_search with the provider spec.
