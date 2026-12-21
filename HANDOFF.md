# Handoff: rebuild the fx fork on latest upstream (2026-12-12)

## Owner's decisions
- Keep every byok capability (see `git show origin/byok:AGENTS.md`, "protected" list).
- The fork serves as an SDK: drop MCP and user hooks entirely. Internal event hooks
  (`src/core/hooks`, `src/builtins/hooks`) stay.
- Port the other upstream sign-ins (Google/Gemini, Vercel AI Gateway, configured
  providers) and the important upstream features (multi-agent, mods, sandbox runner,
  session manager, ...). Upstream is the code skeleton.
- CI must actually pass on GitHub, not only locally.
- Keep doing code-review rounds and fixing until a round finds nothing.
- Never overwrite `byok`; push new branches only. Merging into `byok` waits for the owner.
- infx (acking-you/infx) moves to Zig 0.17.1 (the Zig this fx needs).

## Branches (all on acking-you/fx)
| Branch | Base | State |
|---|---|---|
| `sync/upstream-2026-12-12` | merge of byok 0dccefca + upstream 511ac2ffa | Backup, first version: byok code with upstream merged in, all byok behavior kept, upstream-only features (Gemini, multi-agent, mods, sandbox, session manager, MCP, hooks) NOT carried. Builds on all targets, 7608 tests pass (same 4 root-only failures as byok), infx 15/15. Details: `docs/fork-port/byok-merge-backup-DECISIONS.md`. |
| `wip/upstream-rebuild` | upstream 511ac2ffa + C ABI commit 015417a3f | This doc + the three porting plans in `docs/fork-port/`. Starting point of the new approach. |
| `wip/remove-mcp-hooks` | 015417a3f | MCP + user hooks removed (5 commits, ~229k lines deleted). Plan part C of `turn-compaction-removal.md`. The agent was in its final verification build when work stopped: re-run the build matrix below and compare `zig build test` with upstream. |
| `wip/provider-port` | 015417a3f | `provider.md` implemented (14 commits): fx/provider/* ACP methods, BYOK binding (`byok` configured connection, `~/.fx/gateway-auth.json`), device-code sign-in for Codex/Grok, Codex CLI / Grok Build import, usage JSON, per-runtime env scope, embedded config fields provider/model/api_key/responses_base_url, ABI version 1, `/provider gateway <url> <key>`, `/logout gateway`, session/remove. Its final verification report was lost; re-verify. |

## Progress log
- Stage 1 (done, 2026-12-12): `wip/upstream-rebuild` now merges `wip/remove-mcp-hooks` and
  `wip/provider-port`. Builds: native, libfx, wasm core/term, napi, macOS arm64/x86_64, Linux arm64,
  benchmarks all compile. Windows does NOT compile: upstream has no Windows support (byok had it), so
  Windows is its own stage below. Unit tests (`zig build test -Doptimize=ReleaseSafe`): only the
  failures upstream already has in a root container remain (permission/deadline tests). The macOS
  hash in `src/builtins/tools.zig` ("model-facing tool contract stays byte exact") still needs updating
  from a Mac or from macOS CI output.
- Stage 2a+2b (one commit, 2026-12-12): byok's Unified Exec engine ported wholesale
  (`core/execution/{unified_exec,pseudo_terminal,command_artifact,exec_mode,lifecycle_prompt,exec_shell}.zig`,
  `tools/shell/unified_exec.zig`). `exec_command`/`write_stdin` replace `shell`/`monitor` in the model
  registry, toolbox placement and advertisement order (the hosted terminal service stays compiled, no
  model entry). ACP: `fx/unifiedExec/{writeStdin,kill}`, `fx/backgroundTerminals/list`, `/ps`,
  `_meta.fx.unifiedExec`/`processStatusCommand`/`backgroundTerminals`/`toolModes`, exec cards stream
  `rawOutput.aggregatedOutput` and end with one merged terminal update (lifecycle title + result).
  TUI/`fx ask` own a Manager; resume/reset terminates it. Verified: native, libfx ReleaseFast, wasm
  core, napi core, macOS arm64 compile; filtered tests (unified, Unified Exec, ACP, admission, built-in,
  registry, toolbox, placement, replay, runWithDeps, initialize) pass except two failures that also
  fail on the parent commit or in a root container ("a toolbox open of a skill counts…",
  "FXC-2260: ProcessObserver.abort…"). Linux tool-contract hash updated; the macOS hash needs a Mac.
  Shell-only upstream tests were deleted or moved to exec_command. `fx/toolMode/set` answers
  method-not-found until 2c.
- Stage 2c (2026-12-12): bash-first tool mode as byok: `types.BashFirstPreference` auto|on|off
  (auto = on unless the permission mode is ask), `tool_projection.Options.bash_first` hides
  glob_files/grep_files (also behind toolbox) and adds the rg guidance when exec_command is
  advertised; the default-shell sentence is always added with exec_command. ACP `fx/toolMode/set`
  (`{bashFirst}` or `{mode}`), `bash_first` session config option, captured per prompt; TUI
  `/bash-first [on|off|auto]`. Not ported: byok listed `bash-first` in ACP available commands, but
  upstream only advertises commands ACP handles natively, so it is not listed. Three upstream
  resume-projection tests that replayed `shell` records were deleted (they fail since 2b).
- Stage 2d (2026-12-12): host tools for infx. `fx_runtime_create` config takes `instructions`
  (≤256 KiB, replaces fx's system prompt as byok did), `native_tools` (bool, default true) and
  `tools` (`{name,description,parameters,read_only}`; byok's limits: ≤128, names 1-128 bytes
  `[A-Za-z0-9_-]`, never a native tool name or `run_command` even with native tools off, description
  ≤4 KiB, object schema ≤64 KiB). At `initialize` (when the client sends no `libfx` capability) they
  become `host_tool_runtime` tools (new optional `readOnly`: false → `requires_approval`, left out of
  the read-only set; `max_name_bytes` 64 → 128), joined after the native tools unless `native_tools`
  is false (then only host tools; `activeToolSet` honours `embedded_native_tools`). Calls go out as
  `_infx/tool/call {sessionId,toolCallId,name,arguments}` and read `{output,is_error}`; an error
  reply or bad/missing result is `Host tool request failed`. The `libfx` capability path and
  `libfx/tool_call` are unchanged. Several runtimes per process and ABI 1 were already in place
  from the provider port (`environment_scope`).
- Stage 2e-1 (2026-12-12): `web_fetch` as byok. `url_policy` keeps only representability checks
  (scheme http/https kept as written — no https upgrade —, length, control bytes, whitespace, percent
  encoding, malformed host/port/IPv4); no credential, single-label, non-public, metadata-host or
  port/protocol/host-change rejection. User info becomes `basic_credentials` (`Authorization: Basic`),
  stays in `retrieval_url` (validate rewrites the input URL from it, so stripping it would drop the
  credentials) and is hidden wherever a URL is shown (`url_reader.displayAlloc`); a relative redirect
  keeps it. Redirects are followed across hosts/protocols/ports (`cross_host_redirect` result and
  failure removed); `http_fetch` dials every DNS answer (no `NonPublicDnsAnswer`). Admission:
  `requestPermissionOutcome` returns `.once` first for fx's `web_fetch` with a readable HTTP(S) URL,
  so no rules, grants, session state, auto reviewer or prompt (an unreadable URL still goes through
  admission and is refused). byok's description; Linux tool-contract hash updated. Kept: IPv6 zone
  ids are refused (`ScopeIdRejected`) — an HTTP request cannot carry one (byok refuses them too, as a
  malformed host). Not changed: `permissions.zig` `domain:` rule matching stays (unused by admission
  for web_fetch now), `tests/tla/web/FetchAdmission.tla` and e2e TS tests still describe the old
  policy.
- infx auth fix (2026-12-12): the two infx auth failures ("Codex subscription sent a model list fx
  could not read (HTTP 200)") were not an environment-scope problem — every ACP/auth/provider-job/catalog
  worker starts through `io_mod.spawn`, which carries `environment_scope`, and the request did reach the
  fixture. Upstream's `openai_codex_models.catalogFromBody` refused any catalog that does not list its
  permission reviewer `gpt-5.6-luna` as malformed (HTTP 200); infx's fixture lists byok's reviewer
  `gpt-5.4-mini` and `gpt-5.6-sol`. Now a catalog without the reviewer model loads (the reviewer still
  asks for `gpt-5.6-luna`; if the account cannot use it, that review is unavailable and holds only the
  action). Regression test "fork(byok): a Codex catalog without the reviewer model still loads".
- Stage 2e-2 (2026-12-12): one `web_search` function on the Codex, Responses (incl. built-in
  `byok`) and Grok routes, as byok. Ported byok's `core/gateway/web_search_projection.zig`
  (+ `codex_web_run_tool.json`), `core/gateway/responses_search.zig`, `gateway/openai_codex_search.zig`
  (`/backend-api/codex/alpha/search`, `chatgpt-account-id`, loopback-only override
  `FX_TEST_OPENAI_CODEX_SEARCH_URL`) and `gateway/configured_responses_search.zig`
  (`FX_WEB_SEARCH_API_KEY`/`_MODEL`/`_BASE_URL`); both POST through new `gateway/search_http.zig`
  (bounded `gateway_client` operation) instead of byok's `fetchOpenAIJsonBounded`. byok's
  `web_search_{contract,provider,runtime}` and `tools/web/search{,_args}` changes ported
  (`commands_json`, `request_id`, `account_id`, `available_fn`, `configureForProvider`).
  `provider_set.Bundle.web_search: WebSearchRoute{projection, executor, gateway_advertisement}`
  replaces `fx_search`: codex → `codex_namespace` + Codex search; grok → `hosted` + configured search
  (hosted only when the catalog's `supports_backend_search` says so, fallback caps say yes); configured
  `openai-responses` → configured search, hosted for `byok` (fallback caps) or catalog-confirmed models;
  chat-completions connections → no web_search. `responses_protocol.writeTools` projects per kind,
  replays web_search calls/outputs as `namespace web / run` on Codex, maps a `web`/`run` stream call to
  `web_search` (other namespaces fail), and keeps completed `web_search_call` items for replay beside
  reasoning. Vercel gateway kept upstream: `web_search` stays `provider_executed` with
  `writeWebSearchGatewayAdvertisement` there (`gateway_advertisement = true`); `tool_projection`
  `web_search_function` sends the function schema (new `model_schema.description`, byok's text) on the
  other routes, `web_search_available` hides it where the route has none. Hosts (ACP prompt/server,
  `fx ask`, app runtime + child agents, `main.zig` snapshot) configure the shared runtime per route.
  Linux tool-contract hash updated. Deviations: labels stay upstream `Searching`/`Searched` (upstream
  labels every tool that way); `input_json` not ported; hosted `web_search_call` items are replayed
  but not published as provider-tool start/complete events (upstream StreamCallbacks has none);
  napi/wasm hosts give Codex/Grok no web_search route (hidden there); Darwin contract hash not
  recomputed; byok's `docs/web-search.md` not ported (it describes byok's gateway handling).
- infx after 2e-2 (`/tmp/libfx-s2b`, ReleaseFast, same cargo command): auth 4/4, tools 3/3, native 2/2,
  cancellation 1/1 pass; acp 3/5 — only `sdk_and_two_acp_peers_share_session_and_disconnect_independently`
  and `private_host_tool_method_disconnects_only_the_requesting_peer` fail, on `fx/turn/status`
  "Method not found" (stage 3). Build matrix green (default, libfx ReleaseFast, wasm core ReleaseSmall,
  napi core, aarch64-macos). Next: stage 3.
- Stage 3a (2026-12-12): `fx/turn/steer` and `fx/turn/status` as a thin adapter on upstream's per-session
  steering queue (`ActiveSessionState.steering`), answered at once on the read loop (not `waitsForActivePrompt`;
  status also during a provider job and on wasm, steer method-not-found on wasm). byok's params, results and
  error texts. The prompt worker names the turn before it runs (`job.turn_id = nextTurnId()` or the recovery
  checkpoint's id, also for a report's turn) and stores it in `ActiveSessionState.active_turn_id`
  (`server.noteActiveTurn`; reset as each prompt starts, so no race with `state.active_prompt`). Steering
  runtime: `direct_accepting` admission for `fx/turn/steer` (`enqueueDirect`, `takeAllAt(...,
  close_direct_if_empty)`): the final boundary that finds the queue empty closes it, so an accepted steer always
  reaches a model request; `_meta.fx.steer` prompts keep upstream's rule. A user cancel closes it
  (`closeDirect`); a report's turn reopens it unless cancelled (`reopenDirect`). Accepted steers are recorded in the
  v2 session log like `_meta.fx.steer` prompts and replayed as `user_message_chunk` (`requestId:null`).
  `cancelRequested` reads `cancel_intent`. `/ps` prints `Turn: running (turn-N)`/`starting`/`idle` and
  `Pending steers: N` as byok. Initialize advertises `_meta.fx.turnSteer`/`turnStatus` (non-kernel; status
  also on wasm). Deviation: invalid image blocks are detected by shape only (`data`/`mimeType` strings), any
  image is "Steer input must contain text only"; resource blocks are refused (byok folded resource text in).
  Tests: method parser, steering runtime admission, steer text parsing, boundary drain + replay, handler
  end-to-end over all error texts. Build matrix green.
- Stage 3b (2026-12-12): Codex route details (`src/gateway/openai_codex.zig`). Headers as byok sent them:
  `thread-id` (= session id, beside `session-id`/`x-client-request-id`), `X-OpenAI-Fedramp: true` when the
  token's `https://api.openai.com/auth` claim has `chatgpt_account_is_fedramp: true`
  (`chatgpt_oauth.accountIsFedramp`; byok always sent false, so the claim name is unverified against a real
  FedRAMP token), and an `x-codex-beta-features` slot (`betaFeatures`, filled by 3c); `extraHeaders` takes a
  `HeaderOptions`. Body: `prompt_cache_key` = session id (`RequestData.session_id`, set by the orchestrator and
  copied by `ModelRequest.data()`). `FX_CODEX_BASE_URL`: Codex's root (a base naming `/responses`,
  `/responses/compact` or `/alpha/search` is cut back), https anywhere or http with a port on loopback, no
  userinfo/query/fragment; invalid fails the request (`InvalidCodexBaseUrl`); used for `/responses` (CLI and host
  transport) and `/alpha/search`; the loopback e2e env vars still win. Not ported: byok's per-route base URL
  table. Tests: headers, prompt cache key, base URL normalization/validation, search endpoint, FedRAMP claim.
  Build matrix green.
- Stage 3c (2026-12-12): Codex remote compaction V2 in upstream's provider-block slot
  (`ProviderCompaction.responses_trigger`; as built: `docs/fork-port/turn-compaction-removal.md` B3).
  `openai_codex` (CLI and host transport) names it for every model; the compaction request is the
  conversation's own request with one final `{"type":"compaction_trigger"}` and
  `x-codex-beta-features: remote_compaction_v2`; a reply counts as a block only with exactly one final
  `compaction` item with `encrypted_content` (`validateCompactionReply`). `responses_protocol` keeps the item
  from the stream, keeps it under any replay selection and replays it verbatim (a stored trigger is refused).
  `CompactorCaller` lost its AI Gateway guard (fallback model stays Gateway-only); TUI `/compact` defers to the
  next message for Codex too. All compaction still goes through `compactor.compact` from
  `orchestrator.compactContext`; `check-compactor-boundary.sh` passes. Last resort: on `ModelFailed`/
  `SummaryIncomplete`/`SummaryTooLong` (not after a cancel) `compactor.compact` writes
  `summarize.compact(.notes = false)`, traces `summary_fallback`, sets `Result.fallback_reason`, and the
  orchestrator pushes byok's notice via `push_session_notice`. Upstream tests changed: the Codex "writes no
  compaction block" test is inverted; two orchestrator compaction-activity tests no longer fail on a model
  failure (one now fails at publication, the other's Timeout case expects the fallback and its notice).
  Deviation: account binding of the checkpoint (B2 step 5) not built: the ChatGPT account id is only read from
  the token in the transport, not where the body is built, and host-managed credentials have none; replay
  stays filtered by provider + model. Consequences: on Codex fx's own summary keeps no raw turns; ACP
  `/compact` (no conversation) writes fx's summary. Smoke: `fx ask` on the Codex route against a loopback fake
  (`FX_CODEX_BASE_URL`) ran exec_command, sent `prompt_cache_key`/`thread-id`, auto-compacted with the
  trigger + beta header and replayed the `compaction` item after the developer item.
- infx after 2e-1 (`/tmp/libfx-s2` from this tree, `cargo test --offline --no-fail-fast --workspace
  --no-default-features --exclude 'infx-native-*'`): tools 3/3, native 2/2, cancellation 1/1 pass;
  acp 3/5 (`sdk_and_two_acp_peers_share_session_and_disconnect_independently` and
  `private_host_tool_method_disconnects_only_the_requesting_peer` fail on `fx/turn/status`
  method-not-found: stage 3); auth 2/4 (`codex_and_grok_oauth_complete_and_remain_observable`,
  `device_codes_are_the_default_and_sdk_acp_share_authorization` fail after login with "Codex
  subscription sent a model list fx could not read (HTTP 200)"). The fixture's `/codex/models` answer
  is readable (checked with curl), so the catalog request most likely did not reach the fixture: the
  runtime maps `FX_E2E_OPENAI_CODEX_MODELS_URL` to `FX_TEST_OPENAI_CODEX_MODELS_URL` only in its
  scoped environment, and a thread that does not carry `environment_scope` reads the process
  environment and asks chatgpt.com. Not investigated further (provider port, not stage 2); check the
  catalog fetch thread first.

- Stage 3 done (2026-12-12, 528c4dd82): 3a/3b/3c above committed; wasm host now names the Codex
  compaction functions directly (it pulled in the threaded stream). Build matrix (native, libfx ReleaseFast,
  wasm core, napi core, aarch64-macos) green; compaction/Codex/orchestrator/responses_protocol filtered tests
  pass. infx against this libfx: all 15 tests pass (acp 5, auth 4, cancellation 1, native 2, tools 3).
  Open issue for review: during infx's auth tests something still tried to reach the real
  auth.openai.com (blocked by the sandbox proxy; tests still pass). Find which env alias is missing
  (likely the OAuth token/refresh URL fixture name) so tests never touch real hosts.

- Stage 4 done (2026-12-12): fx d7d5ca93b restores byok's `-Dgit-revision` option (infx's source
  build passes it) and lets `build.zig` configure without `tests/fuzz/targets.json`, so a source archive
  of src/ + build files builds libfx (checked: bundle in /tmp, `zig build libfx` rc=0). infx branch
  `zig-0.17.1-fx-rebuild` (b47c443): Zig 0.17.1 checks and docs, `vendor/fx` -> d7d5ca93b,
  bundle-native.py also ships `build_test_env.zig` and `build_cold_blobs.zig`, new `scripts/pin-zig.py`.
  infx source build (`--features build-from-source`, ZIG=0.17.1): all 15 tests pass, clippy -D warnings
  clean, fmt clean. Not done yet: `zig-toolchains.json` has 0.17.1 URLs but empty checksums, because
  ziglang.org is blocked from the sandbox; run `scripts/pin-zig.py` where ziglang.org is reachable
  (CI needs it for the automatic source-build job). `native-release.json` still pins fx v0.0.11 prebuilt
  archives; it needs a new fx release (tag + archives) before the prebuilt path uses the rebuild.
  The Windows source-build CI job will fail until stage 3b.

- Stage 4b done (2026-12-13, 0297a3b2a, fast-forwarded from rb/windows / wip/windows-port): Windows is back.
  `zig build libfx -Doptimize=ReleaseFast -Dtarget=x86_64-windows-msvc`, `zig build -Doptimize=ReleaseSafe
  -Dtarget=x86_64-windows` and the Windows test binaries all compile (nothing could be run on Windows here).
  What runs how on Windows, every stub and every skipped test: `docs/fork-port/windows.md`. Linux, macOS,
  wasm and napi builds unchanged and green. Shell commands on Windows need Git Bash (upstream's shell layer
  writes POSIX scripts, so byok's cmd/PowerShell drivers were not carried over). No proxy CONNECT on Windows.
  Found while verifying, and present before the Windows work (at 9e763041e), so for stage 6: the full Linux
  ReleaseSafe run has 7 tests where a shell call's row reads "shell" instead of the command (acp.history_pages,
  2x acp.prompt, 2x tool_presentation, agent_adapter, tool_group_projection), one null panic in
  app_session_runtime ("a resumed cancelled command row..."), and the two acp.server "Token Pass wait ends as
  soon as..." tests hang (a thread spins). These are likely from the Unified Exec port (stage 2).

- Stage 4c / step 4 done (2026-12-13, branch rb/ci pushed as `wip/ci`, CI run 49082473239 all 28 jobs
  green at ec59eb866): the Linux test failures above are fixed (test fixtures moved to exec_command, the
  Token Pass fixture got its steering queue, the 1 MiB-stack crash came from upstream's zstd fuzz TLS);
  upstream's workflows are replaced by a byok-style set (`docs/fork-port/ci.md`: what runs, every dropped
  job and why). Windows fixes found by CI: session publish closes the staged folder's handles for its
  rename, no folder flush or folder chmod on Windows, byok's AFD abort for cancelling a silent stream.
  The full Linux ReleaseSafe run now fails only the root-container permission/deadline tests.

- byok pushed (2026-12-13): `byok` = 29f98ebc4, a merge of the old byok (0dccefca, first parent) and
  7896ed0dc with 7896ed0dc's tree. Release run 49089112295 tagged `v0.0.20` there with all 20 archives.

- Stage 5b (2026-12-13, infx branch `zig-0.17.1-fx-rebuild`): vendor/fx -> 29f98ebc4; Zig 0.17.1 pins
  taken from ziglang.org's index by `scripts/pin-zig.py` on a GitHub runner (each archive downloaded and
  checked there); `native-release.json` -> v0.0.20; notebook smoke looks in `.fx/sessions/v2/<id>/log.jsonl`.
  infx CI then failed only on Windows: `session/remove` answered "Failed to remove session".

- Stage 5c (2026-12-13, branch `wip/windows-sessions`, CI run 49096731319 all 28 jobs green at 86187e1fc):
  the v2 session store on Windows. Delete releases the lock before moving the folder to the trash; lock
  PIDs start at byte 1 (Windows locks byte 0); blobs are sealed read-only after publish/copy; hard links
  through NtSetInformationFile; the fault injector tracks files by path. Windows CI now runs
  `zig build test-session-manager` (585 of 621 pass, 36 skip; skips listed in docs/fork-port/windows.md)
  and two ACP session tests. Version 0.0.21 for the next byok release.

- byok 46c8d5562 released as `v0.0.21` (run 49099237769). infx branch `zig-0.17.1-fx-rebuild` pins it
  (afafea2, also redirects the ChatGPT revoke URL in its auth tests): infx CI run 49103387280 all green.

- Stage 6, review round 1 (2026-12-13, reviewer read 511ac2ffa..46c8d5562 and the infx branch; nothing
  confirmed by tests). Fixes go on branch `wip/review-1` (from c191e5f0b, same tree as byok):
  - done: exec_command refused while the sandbox policy is on (2f0490a8b); libfx output waits for the
    host instead of ending the runtime, oversize frames pass in pieces (ed39cccad, CI 49105669942 green);
    writeStdin result cut to the preview size (be7318f87, CI pending).
  - to do, in this order: release.yml tags only after the changelog check and the GitHub release, and
    runs ci.yml (workflow_call) first; explicit runtime api_key/base URL vs a saved gateway-auth.json
    binding (follow byok 0dccefca, else config wins); Windows cmd.exe fallback quoting (`/D /S /C "<cmd>"`)
    and the ExecRequest/decoder default shell mismatch; owner-only DACL for credential files on Windows;
    embedded runtime env isolation also strips AI_GATEWAY_*, VERCEL_OIDC_TOKEN, GEMINI_*, GOOGLE_*, XAI_*
    (keep proxy vars); pass secrets.FX_GOOGLE_OAUTH_CLIENT_SECRET in release/native-libraries and say
    clearly when a build has no Google sign-in; fx_last_error set/cleared on every non-zero return;
    environment_scope scopedAsync fails instead of running unscoped; drop `experimental.monitor`, warn
    once when a hooks config exists; Windows storage helpers check the UTF-16 length (256);
    device_oauth requires https verification_uri except loopback; SHA-pin actions in publishing
    workflows; then infx MAX_FRAME (1 MiB, crates/infx/src/runtime.rs:18) raised to what fx can emit.
  - done since (2026-12-14): release changes above (c41f1257a); device verification page https unless
    loopback; Windows storage UTF-16 length check; fx_last_error on every non-zero return (be9cbcad3);
    scopedAsync runs a task it can't wrap at once, inside the scope (300b48b22); a profile with
    `experimental.hooks: true` gets one warning note (`retired_hooks`) at startup and in `fx doctor`;
    embedded runtimes also drop AI_GATEWAY_*, VERCEL_*, GEMINI_*, GOOGLE_*, XAI_*, OPENROUTER_* (proxy
    variables stay); every action in ci.yml and native-libraries.yml pinned by SHA. infx (local commit
    abd6f59, pushed with the next pin): sends frames up to 8 MiB (fx's read limit), reads up to 64 MiB.
  - not changed, with reason: `experimental.monitor` stays, because the monitor tool is still in this
    build and the switch is how it is offered. Google sign-in secret: a build without it already says
    "This build has no Google client secret…"; a fork must not reuse fx's Google client, so the
    workflows pass no secret until the owner registers a client of their own.
  - deferred: owner-only DACL on Windows credential files (files under the user profile are already
    limited to the user, SYSTEM and Administrators; a custom infx `home` elsewhere is the host's choice);
    explicit runtime config vs a saved gateway-auth.json binding (both look up per profile base_url;
    settle precedence in round 2); Windows cmd.exe quoting (std's argv quoting would need a raw command
    line; documented that Windows needs Git Bash).
  - lower, document or decide later: Windows trashSession unlock-before-rename window; Windows terminal
    hang-up never detected; fx could derive the revoke URL from a loopback issuer override.
  - won't fix, owner's decision (2026-12-14, "保持 byok 原样"): web_fetch fetches any host (private,
    metadata) with no permission review, as byok did.
  Then a fresh reviewer for round 2.

- Round 1 closed at 4f2859d2c (version 0.0.22, CI run 49274358159 all 28 jobs green). The owner's
  instruction (2026-12-14): keep running review rounds and fixing without asking between them; once a
  round finds nothing, merge into byok (that releases), then move infx to it.

- Stage 7, review round 2 (2026-12-14, fresh reviewer on c191e5f0b..4f2859d2c, the fork code and the
  infx branch). Five findings:
  - fixed: release.yml called native-libraries.yml itself and through ci.yml, so the second call
    uploaded the same `fx-native-*` names and failed; the release now takes them from the CI call
    (749b08a36). scopedGroupAsync ran a task it couldn't wrap unscoped; it now runs it inline as
    scopedAsync does. exec_command/write_stdin are no longer offered while a sandbox policy is loaded
    (`Options.sandbox_execution`, set from the `runner` variant), so bash-first mode does not apply
    there either. The embedded input queue holds one 8 MiB frame plus its newline, and fx.h says to
    write again on FX_BACKPRESSURE; infx retries such a write (infx a634491, later 332d7df and the
    round-4 change below).
  - kept as byok designed it: a pair saved by `configure_provider` wins over the runtime config's
    api_key/base URL (byok_binding.zig's header, docs/fork-port/provider.md). infx's README and
    Builder docs now say so (infx 7df0b55). This was the round-1 open question.
- Stage 7, review round 3 (2026-12-14, fresh reviewer on 4f2859d2c..f3d35837f, infx abd6f59..a634491,
  and a second sweep of provider_control, libfx_steering, auth, unified exec, web tools, Windows
  storage and infx's runtime/acp/session/tool). It confirmed every round-2 fix and found three low
  items, all only when fx's input queue is full:
  - fixed: a write longer than the input queue got FX_BACKPRESSURE forever; fx_runtime_write now
    returns FX_INVALID_ARGUMENT ("FrameTooLarge") and fx.h says so.
  - fixed in infx (332d7df): its 30-s retry slept while holding the active-turn lock (a dropped
    prompt's cancel could stall the reader and be lost) and on Tokio worker threads. One writer
    thread now writes every frame in order, and requests await their write's result.
- Stage 7, review round 4 (2026-12-14, fresh reviewer on round 3's changes, the whole 0.0.22 range
  and the release workflow, which it expects to succeed). Nothing high or medium; fixed in infx:
  the guard again queues the cancel while it holds the turn slot (releasing it first let a next
  prompt on the same session be cancelled); a control request's 60 s cover the write wait; the
  writer retries a frame until fx takes it or closes, so a reply nobody waits on isn't dropped.
  The changelog's writeStdin line now names `fx/unifiedExec/writeStdin`.
- Stage 7, review rounds 5 to 7 (2026-12-14). fx: nothing new in the code. infx (7b5f7e9, 658d153,
  be2fb4a): a prompt sent right after a dropped one waits up to 30 s for fx to end the dropped turn
  instead of failing "Prompt already in progress"; guard, reader and writer agree on the turn slot
  (lock order `active` then `pending`), so a turn fx already answered, or a prompt fx never got, frees
  its slot; an ACP peer's cancel stays behind its prompt. Round 7 found one low item (be2fb4a: a
  failed prompt write also drops its pending entry; untested, it needs a native write error).
  Round 8 (fx d79c5f15c, infx be2fb4a) found nothing to fix.
- CI: "every menu that sets a $ draft aside…" crashed linux-aarch64 unit shard 2 three times (also
  before these rounds). Cause (reproduced on x86_64 by forcing the network path): its Ctrl+P cases
  opened the model picker, whose revalidation started a live catalog fetch; the fetch's detached open
  job outlived the test and touched std.testing.io during the runner's teardown. Upstream issue; the
  test now marks the catalog fresh first, as upstream 8eaf4d0f6 did for the fork test.

## CI/CD speed-up (2026-12-14, branch `ci/incremental`)
Owner's ask: make CI fast enough to iterate, like liftgate, running only what a change needs.
Owner's rules for this work: stages, commit + push + note here after each; review rounds until
clean, then merge into `byok`; keep a way to run the full suite; keep release working.
Baseline (run 49323704736): 28 jobs, 40 min wall; the slowest path is a macOS unit shard
(14 min queued + 26 min); unit shard 2 takes 7-11 min of test time on every platform while the
others take 1-3; every job saves its whole Zig cache each run (up to 1.6 GB).
- Stage 1 (this commit): `scripts/ci_scope.py` + Scope job pick the jobs from the change
  (docs/fork-port/ci.md, "Which jobs a change runs"). Build jobs folded into unit shard 0.
  Windows filters moved to `scripts/windows-ci-tests.txt`. `zig_platform_code.py` gained
  `--platform windows`. `native-libraries.yml` takes a `matrix` input. A "CI result" job
  aggregates; its "Full suite passed" step marks full runs. Tests: `scripts/tests/test_ci_scope.py`.
  Simulated on the last 25 byok commits: docs-only commits run nothing; most code commits
  skip macOS and Windows.
  First run (49338346428, a full run since CI changed): 28 min wall, all green.
- Stage 2: measured every unit test locally (`scripts/unit_test_times.py`, ~12 min for 19,854
  tests on 4 cores). Shard 2's slowness was one stress test in
  `core/workspace/tool_call_metrics.zig` (199 s; per-thread calls cut 12,500 -> 1,250, now 17 s,
  rings still wrap 100+ times) and `ui/resize_tests` (115 s). Shards are now dealt by weight
  (`scripts/unit_test_weights.json`; shard 0 starts with 240 s for its extra tests).
  `release.yml` builds beside the CI suite instead of after it; publishing still waits for both.
  Zig caches left alone: save/restore take seconds, and fx rebuilds whole on any source change.
  Run 49349635369 (full): Linux shards 9.5-12.8 min (were 8-27).
- infx (branch `ci/incremental`): pins fx v0.0.22 and runs incremental CI the same way.
- Review round 1 fixes: release.yml's `tests` job grants `actions: read` (a called workflow cannot
  ask for more than its caller; without it every release would be refused at start);
  `benchmarks/` counts as code (`zig build test` runs its tests); byok's tip or a pull request's
  base is a base only when CI passed on that commit (`verified_green`), else everything runs;
  same-repository pull requests run again (incrementally, from their base); the cross jobs also
  build libfx for Windows MSVC and arm64 macOS (~4 min, Debug); the Windows job also runs for
  `src/main.zig`, `src/acp/`, `src/core/{auth,execution,shared}/` and the session store's trace
  and fuzz corpora; `.gitattributes` runs everything; release build artifacts kept one day.
- `zig build --watch -fincremental` now builds fx: `crash_panic.zig` reads `__ehdr_start` through a
  weak extern, and the single-threaded watcher check skips incremental. A one-line edit rebuilds
  in ~0.1 s instead of ~50 s. The aarch64-flaky `process_tree` activity test waits for 200 ms of
  steady samples.
- "Crate first" (owner's ask 2026-12-14): Zig compiles the whole import graph of a binary as one
  unit and caches it by every reachable file, so splitting fx into more binaries or modules makes
  builds slower, not faster (8 test binaries = 2.1x compile CPU; a median commit invalidates 99%
  of them; the import graph has a 256-file cycle). Not restructured; the fast loop is
  `--watch -fincremental` plus `-Dtest-filter`. Written up in AGENTS.md "Modules, files, and
  functions".
- AGENTS.md trimmed from 609 to ~105 lines; details moved to `docs/agents/` (architecture,
  config-and-permissions, zig, testing, upstream-process). The CI `checks` job now runs every
  `scripts/check-*-boundary.sh`, the unused-imports check, the test-sleep baseline and the
  deprecated-API check; the fork's violations were fixed (mods store keeps its own copy of the
  file-mode helpers; Unified Exec's thread starts and process spawn are registered exceptions)
  and every deprecated API call replaced.
- infx: `runtime.rs` split into `runtime/{mod,builder,transport}.rs`; AGENTS.md gained crate-first
  rules.
- Review round 2 fixes: docs and other inert changes run the checks job (its public-surface
  audit scans every tracked file); CONTRIBUTING/skill links point to docs/agents/; the fxstack
  line is back in AGENTS.md. infx: main's tip or a PR base is a base only when CI passed on it.
- Review round 3 fixes: release build artifacts kept a week, and the release job checks all
  five fx archives are there before it publishes (a late re-run of failed tests could otherwise
  publish without them); `scripts/tests/` changes also run the checks job; the docs rule
  (`--help`, `sdk/README.md`, `CONTRIBUTING.md`) is back in AGENTS.md; references to moved
  AGENTS.md sections fixed; unit_test_shards' usage text back under 2 KB.
- Next: review round 4+, then merge into `byok` (fast-forward; no version change, so no release).

## Remaining steps, in order
1. (done) Merge the two wip branches.
2. Port Unified Exec + tool mode + host tools + web tools: `docs/fork-port/exec-tools.md`
   (port byok's exec engine wholesale; exec_command/write_stdin; fx/unifiedExec/{writeStdin,kill};
   fx/backgroundTerminals/list; bash-first auto|on|off + fx/toolMode/set; host tools via `_infx/tool/call`
   with approval for read_only=false; single `web_search`; `web_fetch` bypassing permissions;
   C ABI must allow several runtimes per process and accept infx's config fields).
3. Port turn control + Codex compaction: `docs/fork-port/turn-compaction-removal.md` parts A and B
   (fx/turn/steer and fx/turn/status as adapters on upstream steering, steer admission flag;
   Codex remote compaction via `compact_with_provider`; codex headers/prompt_cache_key/FX_CODEX_BASE_URL).
3b. (done) Windows: see docs/fork-port/windows.md.
4. (done, see stage 4c) Bring CI in: upstream's `.github/workflows` minus MCP/hooks/TLA-for-removed-code jobs and
   upstream-only release/CDN/signing jobs that need secrets; push and make sure the runs are green.
5. Verify: build matrix (below), `zig build test` vs upstream baseline (in a root container upstream
   itself fails ~20 permission/deadline tests), infx tests against the new libfx, `fx ask` and TUI smoke.
6. Review rounds (fresh reviewer each round) until one finds nothing.
7. Final commit = merge with `byok` as first parent and the rebuilt tree; push as a new branch;
   ask the owner before moving `byok`.
8. infx: (on branch zig-0.17.1-fx-rebuild; checksums pinned, native release v0.0.20, next v0.0.21) bump
   `native-release.json` to the new fx; update OAuth fixture env names per `provider.md`; run its tests and CI.
   No infx change is needed for stages 2c-2e-1: `tools.rs`, `native.rs` (bashFirst, host tools,
   two runtimes) and `cancellation.rs` pass unchanged; the acp/auth failures are fx-side (above).

## Build / test
Zig 0.17.1 (`pip install ziglang==0.17.1`). Matrix:
```
zig build
zig build libfx -Doptimize=ReleaseFast
zig build -Dwasm-surface=core -Doptimize=ReleaseSmall
zig build -Dwasm-surface=term -Doptimize=ReleaseSmall
zig build -Dnapi-surface=core
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
zig build test            # -Dtest-filter=<name> for a subset
```
infx against a local libfx: put `libfx_core.a` and `fx.h` in a dir laid out as
`crates/infx-sys/build.rs` expects, then
`INFX_FX_LIB_DIR=<dir> cargo test --workspace --no-default-features --exclude 'infx-native-*'`.

## CodeMode: call any tool from bash (2026-12-14, branch `feat/code-mode`)
Owner's ask: a bash-first CodeMode, on by default, where a command run by exec_command can call
every built-in tool and every host tool; MCP stays removed. Design: `docs/fork-port/code-mode.md`
(upstream's `fx mcp call` bridge generalised to any tool, a small embedded `fxtool` client because
libfx hosts have no `fx` binary, same admission as a direct call, per-command tokens).
- Stage 1: design only.
- Stage 2: upstream's bridge ported to `src/core/tool_bridge/` with MCP taken out (`core.zig`
  unchanged; `wire.zig` list takes an optional filter; `bridge.zig`/`client.zig` say `fxtool`;
  sweep folders `fx-tool-<hex>`), the `fxtool` CLI (`client.runArgs`), its main
  `src/tool_client_main.zig`, the build embedding (`build.zig` `attachFxtool`, `zig build fxtool`,
  about 180 KB), `child_env` names `FX_TOOL_SOCKET`/`FX_TOOL_TOKEN` (removed from every program the
  bridge did not register), and the `tool-bridge` boundary rule. Nothing calls the bridge yet.
  `zig build test-fx -Dtest-filter=core.tool_bridge` passes (168 tests with child_env and
  shell_resolver). `command_runner` test "FXC-2260: ProcessObserver.abort test cleans up started
  observer on early error" fails in the cloud container on byok too; not from this work.
- Stage 3a (5e10cbc): an exec_command command registers with the bridge
  (`tools/shell/unified_exec.zig` `registerWithBridge`) when `tool_runtime.Context.tool_bridge_agent`
  is set; Unified Exec builds each command's environment itself (`child_env.apply`, the bridge's two
  variables, `<bridge dir>/bin` first on PATH; the pty spawns with `execve` and an explicit map) and
  tells the bridge once when the shell ends (`ExecRequest.end_notice`, also for a command that never
  starts). The bridge writes `bin/fxtool` (0700) at start and removes it at close; the sweep removes
  it too. Test: a command calls a lent tool, a denied tool exits 5, and the token exits 3 after the
  command ended. Builds checked: default, libfx, Windows, wasm core ReleaseSmall, napi core,
  aarch64-macos. Nothing sets `tool_bridge_agent` yet.
- Stage 3b (934d025): `src/core/tooling/tool_bridge_agent.zig`, the agent capability. Authorize runs
  the same checks as a direct call (`tool_runtime.checkBridgeCall`, which keeps the
  `execution_authority`), and asks the person (`needs_turn`) only where `prompt_later` is set; call
  runs `executeToolCallAuthorized`; list/search/help cover model-visible built-in tools and the
  host tools whose definitions the caller passes. Not callable from a command: provider tools, the
  shell family, toolbox, read_tool_result, subagent, ask_user_question, vision.
- Stage 3c: `fx ask` lends its commands the bridge (`cli_ask.zig` `toolBridgeAgent`,
  `openToolBridge` with the run's credentials and the BridgeAsker prompter, `endToolBridge` before
  the run's end and at exit, `leaveStopForExit` in `deinit`). Subagents lend none yet
  (`agent_adapter.zig`). Unit tests in cli_ask; e2e `tests/e2e/cli.test.ts` "cli: fx ask lends its
  commands fxtool" (a real run's command reads a file and lists tools through fxtool; an unknown
  tool exits 5). `core.cli.doctor_probes` test "a child still running at the deadline..." fails
  in the cloud container on byok too.
- Stage 3d: ACP (covers libfx and infx). `src/acp/tool_bridge_lease.zig` (upstream's
  `mcp_call_lease.zig`): each prompt turn lends its prompter to the session's commands and takes
  it back, with any open question, at its end; between turns a check that needs a person waits.
  `server.zig`: `tool_bridge_lease`, `from_bridge` outbound requests, `endToolBridgeAgent` at the
  start of `destroyActiveSession`, `leaveStopForExit` in `deinit`. `prompt.zig`: main's own tool
  context lends `toolBridgeAgent` (a subagent's or a bridge request's route lends none),
  `BridgeTurnAsker` around the prompt turn, `openToolBridge` (route copy, the lease's prompter,
  `prompt_later`, the host's tools from `state.host_tools.dynamic_tools`), and a bridge question
  shows on its own card `<id>-turn-<n>`. Fix found by the e2e test: a file mutation through
  fxtool needs a call arena apart from the result's (`tool_bridge_agent.call`). Tests: two in
  prompt.zig (server end collects the bridge; built-in and host tools, needs_turn between turns,
  asked in a running turn, ended agent), three lease tests, e2e `acp.test.ts` "a session's command
  calls its tools through fxtool" (model-independent block; fake gateway models call
  `exec_command`). Builds: default, libfx, Windows, aarch64-macos, wasm core, napi core.
- Stage 3e: the switch, on by default. Setting `code_mode` (settings_keys, config_runtime,
  startup_state, settings_store patch, `fx config` get/set; `worker_runtime` lists it outside
  turn settings). `fx ask` lends nothing when off. ACP `ServerState.code_mode` (atomic, from
  the setting or libfx's `code_mode` runtime config via `code_mode_override`):
  `fx/toolMode/set {"codeMode"}`, config option `code_mode` (listed on every host, so
  `history_load_golden.jsonl` gained it), `_meta.fx.toolModes.codeMode`. `prompt.zig` splits
  `toolBridgeRuns` (the turn asker) from `toolBridgeServes` (lending, guidance).
  `tool_projection.Options.code_mode` adds `code_mode_guidance` when `exec_command` is
  advertised. e2e: cli.test.ts checks the guidance and a `code_mode:false` run (no fxtool on
  PATH, no socket). Failing in the cloud container before this stage too: main "a hidden
  agent's clipboard read waits..." and acp.test.ts "lists the providers in catalog order",
  "a removal after two digits...", "a removal in an su -c script..." (check on byok in review).
- Stage 4a: the TUI lends every agent's tools (main and subagents). `core/agents/
  tool_bridge_builds.zig` (upstream's McpCallAgent): the bridge thread asks for a build and waits;
  the app's thread builds it in `tickAgentInContext` (`app_agent_runtime.serviceToolBridgeBuilds`,
  an owned copy of the agent's tool context; the credential is the child run's or the queued
  prompt's) and wakes the loop (`agents.setToolBridgeWake(shell_runtime.wakeLoop)`).
  `toolContextWithAuthority` lends `toolBridgeAgent` when `toolBridgeServes` (supported, and
  `App.code_mode`, from the setting). Questions: `worker_runtime.requestPermissionAnyTime` asks
  even while no turn runs (`pending_permission_any_time`; a stop denies it), the approval prompt
  carries `any_time` so a subagent's such question is not routed through the parent, and
  `tickChildren` visits an agent with a waiting build. A grant goes through `propagateGrant`.
  Teardown: `tool_bridge.end()` after `requestShutdown` (close, drop, stop, process exit,
  deinit), then `leaveStopForExit`. `/code-mode [on|off]` (session only). Tests: builds unit
  test, three worker permission tests, router payload; e2e `tui-permissions.test.ts` "code mode
  approvals between turns" (a command's fxtool write after the turn ended asks with the composer
  idle; approve writes and exits 0, deny writes nothing and exits 5). The slash menu counts in
  `command_specs.zig` and `resize_tests.zig` grew by one. Broad unit run (core.app, main,
  core.agent, core.permissions, ui., core.slash_commands, core.tooling): 9330/9331, the one
  failure the known main clipboard test. Boundary scripts, fmt, Windows, aarch64-macos, wasm,
  napi, libfx builds pass.
- Dropped from the design (2026-12-15): a row per bridge call, a session log item, a `fx doctor`
  line. The command row already names each fxtool call, upstream's `fx mcp call` adds none, and
  approvals name the tool.
- Stage 5 (infx branch `feat/code-mode` off `zig-0.17.1-fx-rebuild`, adc51a2): `Builder::code_mode`
  (sends the runtime config `code_mode`), `Harness::code_mode` (`fx/toolMode/set {"codeMode"}`),
  `infx --no-code-mode`, README section. `crates/infx/tests/code_mode.rs` (unix): a command calls
  the application tool `lookup_inventory` through fxtool and pipes it; off at build and off on a
  running harness leave no fxtool and no socket and no guidance. Checked with
  `INFX_FX_SOURCE=<this checkout> cargo test --workspace --no-default-features --features
  infx/build-from-source` (all green) and clippy -D warnings. infx still pins fx 0.0.22: its
  CI runs against that pin, so the code_mode tests need the released fx; move the pin
  (prepare-native.py --all --record, vendor/fx) after the release.
- Review round 1 (2026-12-15, three reviewers): fixed in ee045bd7 (outer FX_TOOL_* names kept
  out of shell startup files; `FX_TOOL_BIN`; noexec TMPDIR fallback to XDG_RUNTIME_DIR then /tmp,
  else code mode unavailable; helper written after the socket so a killed fx's folder is swept)
  and 0c46a209 (off is a kill switch; ACP refuses on where it can't run and resends config
  options; a turn's cancel no longer denies a command's question or host tool call; mode
  read-only policy applies to fxtool; TUI subagent live authority; TUI owned context copies what
  a session switch frees; Esc denies a command's question alone; request memory zeroed). Checked
  unchanged: TUI exit order (main's end waits only for main's requests), `fxtool help <unknown>`
  exits 1. Unit suites acp, core.app, core.tool_bridge, core.tooling, subagent, worker_runtime,
  cli_ask, mode_registry green; cross builds (x86_64-windows, aarch64-macos, musl), libfx and
  wasm core build; e2e fxtool tests (cli, acp, tui-permissions incl. Esc) pass. Pre-existing:
  tui-permissions "a shell refresh while the approval prompt is open" uses the unsupported
  `shell` tool and fails on base too.
- Owner's decision 2026-12-15: Windows goes into this release.
- Stage 6, Windows: `src/core/tool_bridge/sock.zig` is the platform layer. On Windows the bridge
  listens on 127.0.0.1 (Winsock loaded at run time, so libfx links nothing new; std's Windows
  sockets are AFD handles WSAPoll cannot wait on) and writes `127.0.0.1:PORT` into the file
  `FX_TOOL_SOCKET` names; `fxtool.exe` reads it and connects to loopback only. Wakes are socket
  pairs; no handle is inherited. Base folders %TEMP% then %TMP%; no mode bits. `fxtool.exe` links no C
  runtime, so `-msvc` targets build it. aarch64-windows needed `@alignCast` on GetProcAddress
  results (also in `windows_clipboard.zig`, broken there before this work). Windows test: unified_exec "on Windows a Git Bash
  command calls the agent's tools with fxtool.exe"; `scripts/windows-ci-tests.txt` adds it and
  the bridge tests that run there. wine does not start in the cloud container, so the Windows run is the fork
  CI's Windows job. Platform table: `docs/fork-port/code-mode.md` Platforms. Next: more review
  rounds, then merge.
- Stage 6 follow-ups from the fork CI (838b7244, 11c1ed95): a Windows test binary has no
  environment of its own, so the bridge reads TEMP from `std.testing.environ` in tests
  (`windowsEnv`); `fxtool.exe` is about 540 KB from this toolchain, so the size test allows 768 KB.
- Review round 2 (two reviewers, 16 findings, all handled):
  - Windows: sockets made overlapped as WSAPoll expects; `fxtool` connects only while the live
    file's lock says the bridge that wrote the endpoint still runs (a port outlives its fx);
    bridge folders made with an owner-only protected DACL (`sock.createPrivateDir`); accepted
    sockets non-blocking; the inheritance window after accept and the wake pair per request are
    documented (bounded by the 64-request limit).
  - Shared helper: on Linux and macOS one `fx-tool-bin-<sha256 prefix>/fxtool` per user and build,
    checked (owner, no group or other rights, no links, same bytes) and probed once per process,
    so PATH is the same for every command and daemons keep a folder that stays. Falls back to
    the bridge's own `bin` when that folder is not private; Windows always uses its own `bin`.
    The probe has a 10 s limit.
  - A start that fails for another reason turns code mode off for 60 s (`failed_until_ms`).
  - A call that waited for room re-opens its agent and checks the tool against the mode and the
    agent's tools before it runs (`runAfterRoomWait`, `Capability.permits`).
  - A check that needs a person while its agent's turn runs and can ask no one pauses 250 ms
    between checks, counted toward the turn wait, then is denied (no tight loop under ACP).
  - `fx config` turns `code_mode` off but never on; a chat's end ends its bridge builds, denies
    its pending question and stops stale ids; a request that ended (cancel or withdraw) keeps no
    session approval from the answer to its question.
  - Note: `exec_command` children get `FX_SESSION_ID`/`FX_AGENT` even with code mode off, as
    `run_command` children do (intended).
- Review round 3 (two reviewers):
  - Security: the round 2 shared folder sat in `/tmp`, where another user could make
    `fx-tool-bin-<hash>` first (forcing the per-bridge fallback, whose folder goes at stop and can
    be made again with planted programs) or after a cleaner removed it. Now the shared folder is
    in the user's cache folder or `$XDG_RUNTIME_DIR` (root, folder and file checked private), and
    commands get the helper folder appended to `PATH`, never first.
  - TUI use-after-free: a bridge request's context now copies the workspace access scope,
    workspace root and skills folder (`/workspace add|remove` frees them while a request runs).
  - The recheck pause really waits (other requests' changes don't end it), grows 250 ms to 4 s,
    and checks use two arenas that take turns.
  - A call that waited for room runs the whole permission check again and uses its result.
  - A probe that times out or lacks resources backs off 60 s instead of turning code mode off for
    good; `usable()` reports only the permanent state, so settings and guidance don't flip.
  - A cancelled or withdrawn request's TUI question comes down; Esc on a stale question keeps the
    turn's prompt; `/code-mode on` says when fxtool cannot run here.
- Review round 4 (two reviewers; no use-after-free or authority escalation found):
  - The recheck after a wait for room asks no one (`Opening.ask_person = false`, no prompt lock).
    When it would need a person, the call runs with the earlier allow only if a person allowed
    this very call (`Authorization.allow.person_approved`); "Allow once" is asked once.
  - ACP: a `cancelled` answer to a command's question (sent once the turn is cancelled) is no
    refusal; the call asks again in a later turn (`awaitBridgePermissionDecision`).
  - Shared helper root: resolved through links, and every folder above it must be root's or this
    user's and writable by no one else unless sticky with this user's folder below
    (`sweep.trustedAncestry`). The cache folder is skipped when its nearest existing folder is
    another user's (`sudo -E`).
  - `PATH`: the shared private folder goes first (no project `fxtool` shadows it), a bridge's own
    folder last; an unset `PATH` gets a default before the folder (`ExecRequest.path_folder`).
  - Start failures back off 60 s doubling to 30 minutes; a shared folder that failed is retried
    after 10 minutes; old builds' shared folders unused for 30 days are removed at a start.
  - Text: a stopped ask has its own reason; `/code-mode on` says when starts are paused; doc
    notes that `fx ask` bridge calls see and keep no session grants (stricter than direct).
- Review round 5 (two reviewers; nothing high):
  - The quiet recheck reads a safety review with no decision as needing a person, so a call a
    person allowed after such a review still runs (`checkBridgeCall(..., quiet)`). A file change
    with saved session rules is prepared and checked against them even when no one can be asked.
  - ACP: `cancelled` refuses in a turn that still runs, so a client that always answers it is not
    asked again and again; it asks again only once the turn is cancelled or ended.
  - Shared helper: each start marks its folder used (no prune under a long-running fx), checks the
    full bytes, and refuses a folder holding anything but `fxtool` and fx's own leftovers (it is
    first on `PATH`). Prune reads each entry's kind from stat.
  - Doc and text fixes (`/code-mode on` messages, `person_approved` covers hook and parent answers).
- Review round 6 (two reviewers; permissions clean of medium/high; two medium in the temp folders):
  - POSIX bridge folders now live in this user's own `fx-<uid>` (0700, never removed) under each
    base, so no other user can remake a stopped bridge's folder; `fxtool` refuses a socket whose
    folder is not this user's alone (`error.BridgeNotPrivate`).
  - A call its recheck denies after a wait for room is told `denied`, not `failed`.
  - With no prompter, a failed edit of a file that reading needs a person for reports
    `permission_required`, so the new saved-rule check leaks nothing about the file.
  - A probe that exits non-zero or is killed is a passing failure (no permanent unusable). Prune
    removes `fxtool.<hex>.new` leftovers. Tests restore the remembered shared folder and skip the
    ancestry test where `/` or `/tmp` are not the usual layout.
  - Accepted: between turns in auto mode with the reviewer down, a call is refused rather than
    waiting (fail closed); a command can drop files into the shared folder between starts (same
    user, caught at the next start); Windows may leave a bridge folder when `fxtool.exe` is held
    open; quiet rechecks spend review budget.
- Review round 7 (two reviewers; four medium):
  - Socket path limit is exact (`socket_suffix_max`, 103 bytes), so macOS's own `$TMPDIR` is kept.
  - `fx-<uid>` held by another user falls back to a found or made `fx-<uid>-<8 hex>` of this
    user's; bases with no usable folder make the start a passing failure, not "unusable".
  - ACP: a bridge host tool call waits with its cancel flag (`awaitBridgeOutboundResponse`), so
    a command's or a session's end cannot hang on the client (and cannot deadlock dispatch).
  - `fxtool` reports a gone socket folder as gone, not `BridgeNotPrivate`; a shared-folder probe
    failure falls back to the bridge's own folder; a closed stdout pipe exits 0 quietly.
  - Accepted and documented: unknown tool exits 5; Linux never reports busy (connect waits).
- Review round 8 (two reviewers; three medium, no high):
  - ACP: a withdrawn request's question comes down (`awaitBridgePermissionDecision` polls the
    request's cancel, carried on `PermissionRequest.cancel`); `Check.run` asks no one for a request
    that went while it waited for the prompt.
  - ACP: a command's host tool result is limited by `capability.max_result_bytes` (16 MiB), not the
    turn's model limit; over that it is `too_large`.
  - A suffixed user folder made on a file system without modes is removed, so starts don't leak one.
  - Lows fixed: bridge requests cap at 24 outbound slots; `io.recancel()` after a taken cancel;
    ETXTBSY is a passing probe failure; one probe failure skips the other shared roots; PATH
    separator in a base or root skips it; base-local start errors go on to the next base; the
    shared helper is marked used on `register` once a day.
  - Accepted: tmp cleaners removing an old `fx-<uid>` (documented in code-mode.md).
- Review round 9 (two reviewers; permissions side clean, one medium on the bridge side):
  - Medium fixed: the bridge parsed a whole request line as JSON before checking its token; on
    Windows any local user could exhaust memory. `wire.peekToken` reads the token from the line's
    start and `tokenInForce` refuses an unknown one before any parse.
  - Lows fixed: a passing base error no longer turns code mode off when another base cannot run
    `fxtool` (round 8 regression); the daily used mark runs outside the bridge lock and counts
    real time, as prune does.
  - Accepted and documented in code-mode.md: tokens separate users, not commands of one user;
    host "limit reached" exits 6; rich results over 8 MiB exit 6; `fx ask` end can wait on an
    open prompt; closed stderr exits 1; one command can hold all 64 requests while it asks;
    Windows `TEMP` shared with others.
- Review round 10 (two reviewers; no high, four medium):
  - A host tool named like an `fxtool` verb (call, list, search, help, info) could not be called
    as its help said; `fxtool help` now shows `fxtool call NAME`, the guidance says so, and
    `list`/`search` with split words say to quote them.
  - Windows wrote and probed `fxtool` on every bridge start; the probe now runs once per base
    folder in a process.
  - A command's question shown between turns took keys typed for the composer; the TUI drops
    keys for 700 ms after it appears.
  - Automatic review cleared a command's host tool call without seeing the command; such a call
    now asks a person (or is refused with no one to ask), never the review.
  - Lows fixed: `/code-mode off` says running commands' calls are refused too; the ACP
    `code_mode` option reads On only where `fxtool` serves. Documented: a subagent's
    `write_stdin` reaches the parent's shells, review reads the root request as it stood, the
    token shows in a printed environment.
- Review round 11 (two reviewers; no high, one medium):
  - A subagent's command question lent to the instance screen kept the key guard's time from
    when its worker first saw it; `lendApproval` now starts the guard when it lends.
  - Lows fixed: in ACP auto mode a command's host tool call that no one can answer now waits
    for a turn (as in ask mode) rather than being refused; the accept loop waits 100 ms after a
    failed accept or poll instead of spinning or ending; fxtool refuses a request line over
    1 MiB before it sends it (exit 2); bridge tokens come from the system's entropy
    (`randomSecure`).
  - Documented: exit 5 vs 3 for an agent's end, a failed registration leaves the bridge open,
    ACP session grants stored through the open turn, no key guard after a full-screen view.
- Review round 12 (two reviewers; one high, one medium):
  - High fixed: arguments with a line break (a file with a final newline on stdin, jq output)
    cut the request line short, so the bridge refused them as malformed. `fxtool` now turns
    each line break into a space before sending (JSON holds them only as whitespace).
  - Medium fixed: when a command's question was withdrawn and the turn's question took its
    place, a key typed for the first answered the second. Any question that replaces another
    unanswered, or is lent to the screen, now drops keys (Esc included) for 700 ms
    (`ApprovalPrompt.swapped_in_ms`).
  - Low fixed: the bridge's own token is drawn before `startIn` makes anything, so a failed
    draw leaves nothing to undo under a running accept loop.
  - Documented: a command's reviewed calls do not count against the turn's review budget.
- Review round 13 (two reviewers; bridge side ran fxtool for real with no medium or high,
  permissions side one medium):
  - Medium fixed: a subagent's question lent to the screen and then replaced by the main agent's
    own question got no key guard, since the swap was read after the lent question came back.
    `syncState` now uses the state from before the return.
  - Lows fixed: arrows and other keys are dropped while the guard holds; Esc between turns
    declines a command's question; arguments deeper than fx takes from a model (64 levels) are
    refused by fxtool (exit 2) rather than by the agent (exit 5); numbers reach the tool as
    written; a byte order mark is dropped; non-UTF-8 argv is refused; arguments that are not
    one object say why.
  - Documented: socket mode follows the umask (the 0700 folder protects it), Git Bash path
    rewriting on Windows, the guard's stricter cases, stdin edge cases.
- Review round 14 (two reviewers; one high, one medium):
  - High fixed: `fxtool` wrote stdout and stderr with Zig's positional file writer, at offset 0,
    so output redirected to a file overwrote what the shell wrote before it (`> f 2>&1`, loops).
    `tool_client_main.zig` now uses `writerStreaming`; stdin is read with `readerStreaming`
    (`io.readStreamToEndWithReaderErr`), from the shell's offset.
  - Medium fixed: `approvalOutOfDate` compared only whether a decision waits and whether one
    shows, so a subagent's next `fxtool` question that came as its lent one was answered was
    never visited and stayed hidden. It now compares request ids (`awaitedPermissionRequestId`).
  - Low fixed: a question that shows a pass after another went unanswered starts the key guard
    (`ApprovalPrompt.withdrawn_ms`).
  - Documented: `help` on an unknown tool exits 1, non-integer `v` reads unauthorized, closed
    stdin reads ReadFailed.
- Review round 15 (two reviewers; bridge side ran fxtool for real with no medium or high,
  permissions side one medium):
  - Medium fixed (round 14 regression): with ids compared, an answered lent `fxtool` question
    left both sides null, so the lender was never visited and the lend never went back,
    blocking the tree's next lend. `tickChildren` now also visits a lender whose lent prompt is
    no longer active (`lentApprovalAnswered`).
  - Lows fixed: `keepLentApproval` stamps `withdrawn_ms` on main's prompt when a lent question
    goes unanswered; `fxtool` ignores SIGPIPE; a failed stdout write says the tool ran.
  - Documented: non-sticky shared `$TMPDIR` swap race between the folder check and connect.
- Review round 16 (two reviewers; permissions side no medium or high, bridge side one medium):
  - Medium fixed: `read_file` on a picture through `fxtool` returned its text "image attached"
    with exit 0 while the image was dropped. `tool_bridge_agent.call` now turns a result with
    an image into a tool error that says to call the tool directly.
  - Lows fixed: a turn's cancel leaves a command's question alone (`denyTurnPermissionLocked`),
    and a cancelled turn's own request that waited behind it is denied unasked; stdout failure
    wording only says the tool ran for a call (`client.callsTool`) and drops the buffered
    summary line.
  - Documented: `fxtool` file changes are not tracked for `/undo`.
- Review round 17 (two reviewers; bridge side used through real `fx ask` probes; one medium each):
  - Medium fixed: a cancelled turn's own permission request waiting in line behind a command's
    open `fxtool` question stayed blocked until a person answered that question, so a stop of a
    subagent's turn hung on it. `requestPermissionWhen`'s line wait now ends once the turn is
    cancelled; the request is denied and the command's question stays.
  - Medium addressed by documentation: a relative path in a call's arguments resolves against
    the workspace root, not the command's current folder (after `cd sub`, `read_file` printed
    the root's file). Calls run as direct calls do, so this is the contract; the model guidance
    and `fxtool --help` now say it.
  - Regression from round 16 fixed (CI unit shard 2 failed at b713315e): a turn's request made
    after its turn's cancel was denied before it was registered, so a subagent's parent never
    saw the approval start and end (`managed_owner` cancellation join tests). It is now
    registered and denied at once, as a stop's is; one already asked when the cancel lands keeps
    its question.
  - Lows fixed: `cancelApprovalWait` ignores a command's question; `fxtool search ""` and
    `fxtool help ""` are usage errors.
  - Documented: exit 5 also covers a tool's own refusal before it ran; a call still running
    when its shell ends reports a lost connection.
- Review round 18 (two reviewers; permissions side no medium or high; bridge side used real
  host tools through a C host linked to `libfx_core.a`, one medium):
  - Medium fixed: a host tool named `search` or `list` called the plain way
    (`fxtool search '{...}'`) ran fxtool's own lookup and exited 0. JSON after `list` or
    `search` is now a usage error pointing to `fxtool call NAME`, and lookup lines mark
    verb-named tools.
  - Lows fixed: `cancelApprovalTurn` broadcasts so a turn request in line wakes; the
    after-cancel snapshot is taken before the observer runs; empty lookups say "no tool
    matches"; the summary line no longer glues onto a result without a final newline.
  - Documented: substring search matches short words broadly; `fx ask` subagents get no
    `fxtool`; a parent reads a child's command question as an approval wait.
- Review round 19 (two reviewers; permissions side no medium or high; bridge side one medium):
  - Medium fixed: round 18's check missed the stdin form (`echo '{..}' | fxtool search -`) and a
    leading byte order mark, so a verb-named host tool still ran fxtool's lookup with exit 0.
    Call-shaped arguments (`-`, or a JSON object after an optional BOM) after `list`, `search`,
    `info`, `-h`, `--help`, and JSON after `help`, are now a usage error.
  - Lows fixed: the summary's leading newline only when stdout and stderr are one file (same
    kind and inode); "1 line".
  - Documented: `/code-mode off` leaves a question already on screen answerable, and an allow
    there runs that one call; in ACP a call waiting for a turn learns of it at the next turn.
- Review round 20 (bridge reviewer with real probes and a host linked to libfx; a fresh
  whole-diff reviewer on libfx/ACP, shell env, Windows, settings and lifetimes): no medium or
  high on either side, so review is clean. Small lows fixed afterwards: ACP advertises
  `codeMode` via `codeModeAvailable`; `fxtool call '<json>'` / `fxtool call -` without a tool
  name is a usage error; doc drift (Windows support, bridge stop per last command).
  Documented: bridge restart per command, the two-runtime owner-ended leak until process exit,
  stderr summaries grouped after stdout in `exec_command`.
- Release: CI green on 281731e9 (run 49698964946); version bumped to 0.0.23 and byok
  fast-forwarded to this branch, which releases fx v0.0.23 with CodeMode on by default.
  Next: move infx feat/code-mode to v0.0.23 (prepare-native.py --all --record, vendor/fx).
- CodeMode measured on a Grok model, and what it fixed (2026-12-21, PRs 53 to 58):
  - Method: infx drove this engine over ACP against a local Responses gateway to grok-4.7, full
    access, CodeMode on. 8 host tool tasks, 6 held-out host tool tasks that were not used to
    choose any wording, and 12 repository tasks, each graded against fixed answers or tests.
    A scripted model reproduced every defect before its fix.
  - Found on 0.0.23: the model never called `fxtool` (0 calls in 16 task runs); a command
    without a tty waited 10 s on an open stdin pipe; a long result hid its end and exit code;
    an ACP exec card sent its whole output with every chunk (109 MB for 70 KB); an embedded
    runtime gave its programs its state folder as HOME and its API key; a base URL fx would
    not use fell back to api.openai.com with the host's key; a libfx host was started a second
    time by the routine command check; a command that named its own shell skipped the review;
    a loop of `fxtool` calls filled its result with summary lines.
  - After: 8 host tool tasks went from 250 and 155 model requests (two baseline rounds) to 25,
    392 s and 381 s to 195 s, 4.39M and 3.48M tokens to 1.09M; the 6 held-out tasks from 228
    requests to 29, 475 s to 171 s, 3.52M tokens to 1.37M; every answer correct before and
    after. The 12 repository tasks, which have no host tools, went from 1917 s to 1269 s and
    11.67M tokens to 9.83M; 10 and 9 of 12 got full marks, and the one that differs passes 5 of
    7 runs on 0.0.23 and 3 of 8 after, with the model undecided in both about one `export`.
  - In auto mode the same host tool tasks went from 164 requests to 48 and 3.22M tokens to
    1.37M, but wall time did not improve: 339 s before, 378 s after, and 309 s in an earlier
    run of the stack. In a libfx host every `exec_command` call is reviewed, and each review
    is a full request to the session's model: with `FX_REVIEW_MODEL` set, the review request
    of a `byok` connection still names the session's model (scripted model, 2026-12-21). A
    reviewer model for `byok` is the next step for auto mode, and is not built.
  - Not done, by decision: no new review-free command form (`docs/fork-port/exec-tools.md`);
    bash-first `auto` still follows the permission mode as before, and turning it on only in
    full access waits for the owner; a retry budget for an embedded runtime's model requests
    is designed and not built; zsh's `=cmd` gap in the routine command parity tests is open.
  - A full local unit run on the stack: 20058 pass, 31 skip, 2 fail. Both failures are this
    machine's: "doctor reports command auth program resolution" also fails on 0.0.23 here, and
    a `tool_bridge/sock.zig` test's socket path is over macOS's 104 bytes in a deep worktree.
- Release: CI green on 09a31b23 (runs 50668689888 and 50668684382), the top of the stack of
  PRs 53 to 58; version bumped to 0.0.24 and byok fast-forwarded to this branch, which
  releases fx v0.0.24. Next: move infx to v0.0.24 (prepare-native.py --all --record,
  vendor/fx) and release it as 0.3.0.
  - CI for round 17 (d12b1cb8): all 8 unit shards and builds green; "Format and source checks"
    was cancelled when Setup Zig timed out (ziglang.org download).
  - Full local unit run had 10 failures in unrelated areas (rex_rule, change_tracker as root,
    web_fetch, clipboard handoff) under heavy parallel load; CI is the judge for those.
- Retry budget for an embedded runtime (2026-12-21), built after 0.0.24: `fx_runtime_create`
  takes `retry_budget_ms` (null: five minutes, 0: no resend, over a day: `InvalidRetryBudget`) for
  every model request of a session's turns and their subagents, through the rule `fx ask` uses.
  `fx acp`, the TUI, `fx ask` and the JavaScript libfx keep their behavior; a command's safety review
  keeps its own two minutes. `scripts/smoke-native-retry-budget.py` checks it on every native target.
  infx's `Builder::retry_budget` follows once a release has the field.
- Reviewer model for `byok` (2026-12-21, PR 59), built after 0.0.24: in auto mode a `byok`
  session's safety review asks for the model that `review_model` or `FX_REVIEW_MODEL` names
  (`gateway/chat_completions.zig:reviewerModel`); a connection from settings still ignores the
  setting, and a model the endpoint refuses fails closed after one send. This is the knob the
  0.0.24 entry above calls the next step for auto mode. Its effect on wall time with a faster
  review model has not been measured.
- Release: PRs 59 and 60 each passed CI (56 checks) and were squash-merged into byok
  (ee442e7e, f9791855), which do not conflict; version bumped to 0.0.25 on top, so the Release
  workflow's full CI is the first run of the two together. Next: move infx to v0.0.25 with
  `Builder::retry_budget` and the review model note.
