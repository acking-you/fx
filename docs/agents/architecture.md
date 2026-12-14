# Architecture: module ownership and boundaries

<!-- Moved out of AGENTS.md on 2026-12-14 to keep it short; the text is upstream's, unchanged. -->

Each bullet is a module that owns its state, with the front door outside code uses and the script that enforces it (`RULES.md` R1.1, R1.7). CI runs every `scripts/check-*-boundary.sh` in the Format and source checks job.

Key rules:

* `src/main.zig` is the composition root. Do not add leaf feature logic here.

* `src/core/` owns contracts, runtimes, config, sessions, permissions, skills.

* `src/core/compactor/` owns context compaction. Outside code imports only its front door, `compactor.zig`, and the compactor imports only shared basics and model configuration; its caller hands in the model caller, the record store, and the session's projection of saved turns into chat messages. `scripts/check-compactor-boundary.sh` enforces this in CI.

* `src/core/indexer/` is the native workspace indexer. It reads git's ignore rules, repository layout, and git config as data and never starts a process, so a repository's configuration cannot make it run a program. Outside code imports only its front door, `indexer.zig`, and the indexer imports only the standard library, its own files, `io.zig`, and `debug_trace.zig`. `@`-completion, `glob_files`, and `grep_files` list files only through it and never start a process. `scripts/check-indexer-boundary.sh` enforces this in CI.

* `src/core/recovery/` decides how one model request recovers: when to retry, how long to wait, when to try another way, what the status line says, and what to save so the request survives a closed window or a crash. fx reports events to `step` and carries out the plan it returns. The module performs no I/O, reads no clock, and never allocates. Outside code imports only its front door, `recovery.zig`, and the module imports only the standard library. `tests/tla/recovery/Recovery.tla` models it, and `scripts/check-recovery-boundary.sh` enforces the boundary in CI.

* `src/core/quiesce/` decides when a running turn stops for its host: only at the save right before a model request, after the prompt's first request, and never in a compaction or a paused retry. The libfx journal asks it at its host's deadline, and the agent loop asks it when the TUI restarts for an upgrade (Ctrl+G). Like `src/core/recovery/`, it performs no I/O, reads no clock, never allocates, and imports only the standard library. `tests/tla/recovery/Resume.tla` models the restart.

* `src/core/continuation/` decides how a turn that fx stopped goes on: how each tool call it left running is answered (its recorded result, or a note that it may have partly run) and whether the model reads the notice that the session was interrupted, once per turn. The CLI's session replay and resume and the libfx journal all call it. Like `src/core/recovery/`, it performs no I/O, reads no clock, never allocates, and imports only the standard library. `scripts/check-continuation-boundary.sh` enforces the boundary in CI.

* `src/core/child_env/` owns the variables fx gives a program that its agent starts: every name, such as `AI_AGENT`, and the value each program gets. Captured and direct commands and interactive terminals all take the list from it, and none writes such a name itself. Outside code imports only its front door, `child_env.zig`, and the module imports only the standard library. `scripts/check-child-env-boundary.sh` enforces this in CI.

* `src/core/agents/` owns `Agent`, one conversation's own state: its session, worker, stream, prompts, submission, title, totals, attachments, diffs, and undo stack. `App.main_agent` holds the main conversation's. Outside code imports only its front door, `agents.zig`, and the folder never imports `src/ui/`, the terminal runtime, or `main.zig`, nor a file that imports `src/ui/` or `main.zig` itself, because the app that shows an agent owns the screen. Generic helpers probe these fields with `agents.hasAgentField`, not `@hasField`, and test apps nest them under `main_agent` the same way. `scripts/check-agents-boundary.sh` enforces the imports in CI.

* `src/core/agent/worker_runtime.zig` owns a worker's next turns' settings, `WorkerRuntime.agent_turn_settings`. The worker thread reads and changes them while a turn runs, so only that file touches them, under `worker_mutex`. Hosts read them with `fastMode`, `ultrafastMode`, `turnSettingsCopy`, or `childTurnSettings`, and change them with `adoptTurnSettings` or a `syncQueuedPrompt` setter. Tests may set them directly. `scripts/check-turn-settings-boundary.sh` enforces this in CI, for the field named in code or by a string in `@field`. Every wait on the worker's condition goes through its wait methods, `waitForChange`, `waitForChangeTimeout`, and `waitForChangeUntil`: a threaded host waits on the condition, and a one-thread host, the browser terminal, runs the pulse the app installed on the worker instead, since no other thread can wake it. `scripts/check-worker-wait-boundary.sh` enforces this in CI for production code.

* `CapabilityResolver` in `src/core/gateway/gateway_provider.zig` owns the model catalog's state. Every check that depends on the catalog asks it `answered()`, the one rule for whether the catalog can name the models it lists and what each supports, or reads `catalogEntries()`. `scripts/check-capability-resolver-boundary.sh` enforces in CI that no other code reads a resolver's `state`; it reads names, not types, so a review still checks a read through another name.

* `src/core/shortcuts/` owns personal keyboard shortcuts: the chord grammar and its reserved keys (`chord.zig`), the profile's `shortcuts` map (`shortcut_map.zig`), and the preset check (`check.zig`). Outside code imports only its front door, `shortcuts.zig`, and the folder imports only the standard library, shared basics, and model configuration. The profile file reader stays in `src/core/config/profile_shortcuts.zig`, and the app glue stays in `src/core/app/personal_shortcut_runtime.zig`. The command rule that refuses a bound command comes from the caller: `builtins/commands.zig` `shortcutMayBind`, the same rule the key press applies, passed in as a `CommandRule`. Both stay outside because the settings store imports the front door, and the glue reaches the session and app runtimes, which would close a cycle. `app_input_runtime.zig`, `app_worker_runtime.zig`, and `main.zig` import that glue directly.

* `src/core/shell_command/safe_git.zig` runs git for the `fx pr` and `fx issue` snapshot and for the agent's direct read-only `git status`, `git diff`, and `git log` when the command does not use the user's own shell environment. It turns off every program a repository's own config can name and refuses to run when git would use a different repository than the one fx read. In `auto` mode a git command it refuses is returned to the agent without running. Commands that run in a shell use git with the repository's full config: git in the shell tool's default `user` environment, and the routine commands `auto` mode runs without review, such as `git status` with other flags, `git fetch`, or `npm test`.



* `src/core/regex/` owns fx's linear-time regular expression compiler and matcher (`regex.zig`). Its front door imports only `std`, allocates nothing per match, performs no I/O, and keeps no global state.

* `src/core/images/image_fit/` makes a copy of a PNG that a model takes: it decodes the PNG one row at a time through a box filter and writes a baseline JPEG within a pixel and byte limit. Image capture calls it when an attached PNG is larger than a model takes. Outside code imports only its front door, `image_fit.zig`, and the module imports only `std` and its own files. `scripts/check-image-fit-boundary.sh` enforces this in CI.


* `src/tools/` owns built-in tool implementations. Generic tool contracts and dispatch live in `src/core/tooling/`. Default tool specs are centralized in `src/core/tooling/tool_specs.zig` or `src/builtins/tools.zig`, not in individual tool files.

* `src/ui/` owns terminal rendering, event loop, input, transcript. It must not own product state.

* A transcript notebook's entries, tool details, and command output blocks change only in `src/ui/transcript/store.zig`, `src/ui/transcript/command_output_runtime.zig`, and the detail door of `src/ui/transcript/runtime.zig`, its named setters and list functions, and in the fixtures that build a notebook before its first preparation, `src/ui/transcript/runtime_tests.zig` and `benchmarks/approval_review.zig`; other code reads a tool detail with `toolDetailForEntry`. `scripts/check-transcript-write-boundary.sh` enforces this in CI for `src/` and `benchmarks/`, also for a write through a local name for a list. It reads names and lines, not types. It does not follow a local name for the notebook itself, a write split over two lines, a bulk builtin such as `@memcpy` or `std.mem.reverse`, or a pointer or slice to the notebook or its lists that a function hands to another, so a review still checks those.

* `src/ui/transcript/derived/` keeps what a notebook's preparations derive from its content, the tool-group projection, and the first entry a write changed since; every write path notes that entry there, and a write that changes nothing notes nothing. Outside code imports only its front door, `derived.zig`, and `scripts/check-transcript-derived-boundary.sh` enforces this in CI.

* Every tmux command fx runs goes through `src/ui/tmux_command.zig`. In a test build it reaches only a server of the test's own, by a socket in the test's tmp folder, and never the default server or the one `TMUX` names, so a test never touches the developer's tmux. `scripts/check-tmux-door-boundary.sh` enforces in CI that no other file under `src/`, tests included, names tmux as a command.

* `src/gateway/` owns provider transport. It must not absorb product-state logic.

* `GatewayRouting` in `src/core/config/model_capabilities.zig` decides the AI Gateway routing every request sends: `GatewayRouting.on` takes the session's `provider_order` and `provider_strict` for the request's own provider, a subagent's for the child's, and `GatewayRouting.apply` gives them to the request by its purpose. Turn settings and tool contexts carry the settings whatever the provider. `scripts/check-gateway-routing-boundary.sh` enforces in CI that no other code sets a request's routing by hand; it reads names, not types, so a review still checks a copy under another name.

* Every request fx sends opens through `net_proxy.open` in `src/core/shared/net_proxy.zig`: each model request of every agent and provider, the safety reviewer's, and the requests around them. web_fetch resolves and connects on its own in `src/tools/web/http_fetch.zig`, so that it can pin the addresses it checked. Once a close saved the turns, both hold every request until the closer ends fx (`tests/tla/recovery/HeadlessClose.tla` `NoStepAfterClose`). `scripts/check-request-door-boundary.sh` enforces in CI, with calls read by Zig's own parser, that no other production code opens a request or a connection with `std.http.Client`, opens a raw socket or calls `connect(2)`, or looks up a host name. It reads each call's name and arguments, not their types, so a review still checks a call it cannot tell apart, such as `client.request(method, target, .{})`.

* Every child fx starts goes through the process door in `src/core/shared/process_group.zig` (`spawn`, `run`, and `runChild`), which lists each child with its owner and how it stops. A close, and the window's hang-up while no turn runs, stop every entry in one pass, each by how it stops: a child that leads its own group by its group, a command's supervisor by its force request, and a terminal by its own stop, never by a signal to its launcher (`process_group.stopEvery`, `tests/tla/recovery/HeadlessClose.tla` `StopsByKind`, `CancelScope`). A start takes its place in one step with the check that fx's end began, and from a close's save on it holds, so no child starts after it (`NoStepAfterClose`, `ChildrenStopped`). `scripts/check-process-door-boundary.sh` enforces in CI, with calls read by Zig's own parser, that no other production code spawns, runs, execs, or forks a process; the few exceptions are named with their reasons in its rule.

* Every line of a session's log is written by `Session.writeHeld` in `src/core/session/session_adapter.zig`, in batches that `Session.admit` let through: it decides each write once, before any line or blob of it lands. Once the close began to mark the sessions (`close_latch.beginMarks`, `Session.markClosing`), `admit` refuses every end of a turn that did not complete, but the closer's own, until fx exits, so the turn stays open for the next launch (`tests/tla/recovery/HeadlessClose.tla` `CloseResumes`). An end that took the session's lock before the mark stands. `scripts/check-session-log-writer-boundary.sh` enforces in CI that no other production code appends to a session's log through a value named `handle`; a review still checks an append through another name.

* `src/acp/` reaches a session's store only through its sink, `src/core/session/session_sink.zig`: every fact a session keeps, and what only one store keeps, such as the turn a stop left in a libfx journal, goes through one sink call. The sink's journal and snapshot store cases are opaque handles that only `session_sink.zig` opens, so code in `src/acp/` that takes one can do nothing with it, and no file in `src/acp/` imports the libfx journal, the snapshot store, `session_persistence.zig`, whose `JsHostSessionStore` also reaches the snapshot store, or `js_host_journal.zig`, the wasm host's wait for its journal. `scripts/check-session-store-boundary.sh` enforces the imports in CI with Zig's own parser, and refuses a switch over the sink there, whose `inline else` would take the native session log, an `@field` that names its `v2` case, and any `extern` or `@extern` declared there, since a host import would reach a store with no import at all. The build target picks the store once, in the sink: the session log's case is `noreturn` on a host with no session logs, the session log store opens only through the sink (`openLogStore`), and fx-core.wasm's entry gives the snapshot store's door and the journal's wait for its host (`acp_runner.Config.snapshot_door`, `journal_flush`), so no code in `src/acp/` picks a store by target. A test in `session_sink.zig` refuses a pick of the build target beside store work there, by `is_wasm`, a name given one, or a wasm architecture check, in any function or member but the `session/*` dispatch, whose handler sets differ in far more than the store.

* `src/acp/` owns the ACP (Agent Client Protocol) JSON-RPC 2.0 server.

* `src/wasm_core_main.zig`, `src/wasm_term_main.zig`, and `src/napi_core_main.zig` are the libfx SDK entry points. Read `sdk/AGENTS.md` before changing them or anything under `sdk/`.

* fx-core.wasm and the Node addon, built from `src/wasm_core_main.zig` and `src/napi_core_main.zig`, never import `src/ui/` or `src/core/app/`, even through other files, because libfx has no terminal and its host draws its own screen. Code that libfx and the terminal app share lives under `src/core/`, outside `src/core/app/`. fx-term.wasm, built from `src/wasm_term_main.zig`, is the terminal app and imports both. `scripts/check-libfx-boundary.sh` enforces this in CI.

#### Adding a Feature

Before implementing, answer in order:

1. Which module owns the behavior?
2. What is the typed contract?
3. Does it need persistence?
4. Does it need both text and JSON output?
5. What docs and tests land with it?
6. How is its deterministic E2E owner classified in the macOS arm64 PGSO corpus?

If unclear, define the contract first.

Every root `tests/e2e/*.test.ts` file must have exactly one classification in
`scripts/pgso/corpus.json`:

* **Training:** common or performance-sensitive product behavior that should
  influence LLVM's hot and cold decisions

* **Verification-only:** important correctness, recovery, security, or rare
  behavior that the final candidate must pass without making it hot

* **Intentional exclusion:** nondeterministic, live-network, credentialed,
  sound-related, or harness-only coverage, with a concrete reason

New tests inside an already classified file inherit that file's classification,
but feature work must reconsider whether the existing classification still
matches the file's product role. When removing a feature or E2E owner, remove
its stale corpus entry. Normal PR CI loads the corpus and rejects missing,
duplicate, stale, or unclassified files without running the expensive PGSO
qualification. It also runs `scripts/pgso/tests/test_corpus.py`, whose
training, verification, and exclusion lists must name the same files in the
same order as the corpus.

Every root E2E file also needs a weight in `tests/e2e/ci-shard-weights.json`
and a macOS weight in `tests/e2e/macos-shard-weights.json`. CI fails on a
missing or stale entry. Each training and verification scenario in the corpus
also needs a weight in `scripts/pgso/shard-weights.json`.

#### Adding a Command

1. Add the command kind in `src/core/slash_commands/command_specs.zig` and its spec, including usage, summary, and options, in `src/builtins/commands.zig`
2. Add dispatch wiring in `src/core/cli/cli_surface.zig`
3. Add a snapshot type if it has structured output
4. Render text and JSON from the same snapshot via `src/core/output/output_contracts.zig`

Do not scatter help text or argument parsing across multiple files.

Use the `fx-cli-shape` skill (`.fx/skills/fx-cli-shape/SKILL.md`) when you add, rename, remove, or review a user-facing control: a command, argument, flag, setting, env var, slash command, JSON output field, or exit code. It covers which mechanism to use, the name on every surface, and the controls that need a maintainer's approval.
