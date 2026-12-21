# Port spec: provider control (BYOK, Codex/Grok sign-in, usage) onto vercel/main

Sources read: `origin/byok` (src/acp/server.zig L1677-2470, src/core/auth/{gateway_session,provider_oauth,provider_setup,device_oauth,login_flow}.zig,
src/core/session/provider_usage.zig, src/core/embedding/runtime.zig, src/core/app/app_auth_runtime.zig, AGENTS.md "BYOK protected behavior
inventory"), `vercel/main` (src/acp/server.zig, src/core/config/{model_provider,configured_provider,config_runtime}.zig,
src/core/auth/{login_flow,chatgpt_oauth,grok_oauth,google_oauth,auth_runtime,subscription_logout,provider_catalog,credentials}.zig, src/usage/*),
infx (crates/infx/src/{session,runtime}.rs, tests/auth.rs, tests/native.rs, tests/fixtures/oauth_server.py, README.md).

## 0. Key decisions

1. **Wire ids stay byok-compatible; upstream ids are added.** infx serializes `Provider` lowercase: `"gateway" | "codex" | "grok"`, and in byok
   `"gateway"` means *the BYOK OpenAI-Responses endpoint* (default `https://api.openai.com/v1`, key from config/`gateway-auth.json`/`OPENAI_API_KEY`).
   Upstream `.gateway` means *Vercel AI Gateway*. Mapping layer (one function, `src/acp/provider_control.zig:wireToProvider/providerToWire`):

   | wire id (ACP + embed config) | upstream `model_provider.ProviderId` | notes |
   |---|---|---|
   | `gateway` (default) | `.configured` named `byok` (synthesized, see 4.1) | BYOK Responses binding |
   | `codex` | `.codex` | ChatGPT subscription |
   | `grok` | `.grok` | SuperGrok / X Premium |
   | `google` | `.google` | new: Google AI Ultra sign-in or Gemini API key |
   | `vercel` | `.gateway` | new: Vercel AI Gateway (upstream catalog slug is already `vercel`) |
   | any other valid id | `.configured` from settings `providers` | new: user-defined connections |
   Outgoing `provider` fields use `providerToWire` (byok→`gateway`, `.gateway`→`vercel`). Error text for unknown ids:
   `"provider must be gateway, codex, grok, google, vercel, or a configured provider"`.
2. **Long work runs off the ACP read loop.** Upstream's `session/set_config_option provider` fetches the catalog synchronously on the reader
   (inputWatch). byok's contract (AGENTS.md L59, infx test `device_request_does_not_block_acp_status_or_cancellation`) requires
   switch/logout/refresh/configure to run on a **provider job worker** and login preparation on the sign-in thread. Port byok's job worker.
3. **Device-code sign-in must be ported** (upstream Codex/Grok/Google are browser+PKCE only; only Vercel `fx_login` is device). infx defaults to
   `device_code` and its tests assert `method:"device_code"`, `userCode`, `verificationUri`, `expiresIn`.

## 1. The 12 methods: byok behavior + what infx reads

Common: all are JSON-RPC requests; errors use `{code,message}` with `invalid_params=-32602`, `invalid_request=-32600`, `internal_error=-32603`.
Optional `sessionId` (any method parsed with `parseProviderParams`/configure): must be a non-empty string equal to the active session id, else
`-32602 "sessionId must be a non-empty string"` / `-32600 "Session is not active"`. Gating (byok `AcpMethod`):
`waitsForActivePrompt=false` for status, usage, login/status, login/submitCode, login/cancel, setup/start, setup/status; `=true` (queued behind a
running prompt) for switch, logout, refresh, configure, login/start. While a provider job runs, only `session/cancel`, login/status,
login/submitCode, login/cancel, setup/status, usage (+ non-provider read-only methods) are admitted (`allowedDuringProviderJob`); others wait.
`session/cancel` also sets `provider_job_cancel`.

### 1.1 `fx/provider/switch` — infx `switch_provider(p)` sends `{"provider":"codex"}`
- Params: `provider` (required string). Missing/non-string → `-32602 "Missing or invalid provider switch params"`; unknown →
  `-32602 "provider must be ..."`.
- Starts job kind `explicit_switch` (target credential: current borrowed credential for target if any). Busy → `-32600 "Provider operation already in progress"`.
- Job: prepare credential + fetch model catalog (`provider_activation.prepare`), pick model = current session model if in catalog, else
  settings `models.<provider>`, else `catalog[0]`; persist session provider/model if a session is active; adopt catalog + credential;
  `state.provider = target`.
- Result: `{"provider":"codex","model":"gpt-5.6-sol"}`. **infx reads `provider`** (tests: `selected["provider"]=="codex"`).
- Job errors (`-32600`): `"Provider operation cancelled"`, missing credential message (Codex: `credentials.missing_chatgpt_credential_message`,
  Grok: `missing_grok_credential_message`, gateway: `missing_credential_message`), `"Credential cannot authorize the selected provider"`,
  `"Failed to load provider model catalog"`, `"Provider returned no supported models"`, `"Failed to prepare provider credential or model catalog"`,
  `"Selected provider is unavailable in this host"`; `-32603 "Failed to load provider settings" | "Failed to persist session provider" | "Failed to activate provider"`.

### 1.2 `fx/provider/status` — infx `provider_status()` sends `{}`
- Never blocked. Result (under credential mutex):
  `{"provider":"codex","model":"gpt-5.6-sol","authenticated":true,"credentialSource":"chatgpt_subscription","accountId":"infx-test-account"}`
  (`credentialSource`/`accountId` may be `null`). `authenticated = state.api_key.len > 0`.
- **infx reads `accountId`, `authenticated`, `provider`** (example prints it). Wire `credentialSource` values: byok emits
  `openai_api_key|chatgpt_subscription|grok_subscription`. On upstream emit `openai_api_key` when the active provider is `byok`, else the upstream
  tag name (`chatgpt_subscription`, `grok_subscription`, `google_subscription`, `gemini_api_key`, `fx_login`, `ai_gateway_api_key`,
  `stored_key`, `vercel_oidc_token`, `configured`, `host_managed`).
- Note: upstream `api_key` stays empty for `.configured` with `auth.command`/`none` and host-managed routes; for those report
  `authenticated = credential_source != null`.

### 1.3 `fx/provider/logout` — infx `logout(p)` sends `{"provider":"gateway"}`
- Params as switch (parse error → raw error propagates; unknown → `-32602`). Refused `-32600 "Cancel or complete the active login first"`
  if a login is polling. Busy → `-32600 "Provider operation already in progress"`.
- Job: `provider_logout.logout(target)`: codex/grok delete `~/.fx/{chatgpt,grok}-auth.json` + revoke; gateway deletes `~/.fx/gateway-auth.json`
  and clears the in-memory binding. Failure → `-32603 "Provider logout failed"`. Marks provider logged out; if it is the active provider,
  clears `state.api_key/credential_source/account_id` (+ active session's copies). Active provider is **not** changed.
- Result: `{"loggedOut":true}`. infx reads nothing but asserts afterwards: status `authenticated` false only when the active provider was logged
  out; files `.fx/chatgpt-auth.json`, `.fx/grok-auth.json`, `.fx/gateway-auth.json` no longer exist under the state dir.

### 1.4 `fx/provider/refresh` — infx `refresh_credentials(p)` sends `{"provider":"grok"}`
- `gateway` → `-32602 "OAuth refresh requires codex or grok"`; login polling / busy as logout.
- Job: `provider_oauth.loadAccess(p, .force)`; null/err → `-32600 "Provider credential refresh failed"`; then the same activation as switch
  (**refresh activates the refreshed provider**). Result `{"provider":"grok","model":"grok-4.20"}`. **infx reads `provider`.**

### 1.5 `fx/provider/configure` — infx `configure_provider(base_url, api_key)` sends `{"baseUrl":"http://127.0.0.1:PORT","apiKey":"k"}`
- Errors (`-32602`): `"Missing params"`, `"Invalid params"`, `"Params must be object"`, `"Missing baseUrl"`, `"Missing apiKey"`,
  `"apiKey must not be empty"`, `"Invalid baseUrl: <advice>"` (`byok_binding.checkBaseUrl`: URL ≤2048 bytes, no whitespace/control,
  `configured_provider.validateBaseUrl`; the advice is `failure_advice`'s sentence for `InvalidBaseUrl` or `InsecureBaseUrl`, such as
  `"Invalid baseUrl: base_url uses https, or http only for localhost, 127.0.0.1, or [::1]"`), `"Invalid apiKey"` (key ≤8192 bytes, no
  control chars).
- chat URL = base (trailing `/` trimmed) + `/responses` unless it already ends in `/responses`; models URL = base + `/models`.
- Job `configure_byok`: fetch `/models` with `Bearer apiKey`, select model, **persist** `~/.fx/gateway-auth.json`
  (`{"version":1,"base_url":"...","api_key":"..."}\n`, private fx dir, lock file `gateway-auth.lock`; failure → `-32603 "Failed to save Gateway URL and API key"`),
  install the in-memory binding, activate `gateway`.
- Result: `{"provider":"gateway","model":"openai/gpt-5","responseUrl":"http://127.0.0.1:PORT/responses","credentialPersistence":"profile"}`.
  infx reads nothing; then expects status `authenticated:true` and a prompt to hit `baseUrl/responses` with `Bearer apiKey`.
- The binding survives temporary switches to codex/grok and back (infx README contract).

### 1.6 `fx/provider/login/start` — infx `login_with_method(p, m)` sends `{"provider":"codex","method":"device_code"}`
- Params object (may be `{}`); `provider` optional (`codex|grok` in byok, else `-32602 "provider must be codex or grok"`); `method` optional
  `"device_code"|"browser"` (else `-32602 "method must be device_code or browser"`); default = `cfg.default_login_method` (embedded:
  `device_code`; CLI ACP: `browser`). No provider → first stored (Codex first, then Grok), else codex; in auto mode a Codex browser
  start error retries Grok.
- Already running → `-32600 "Provider login already in progress"`. Then answers exactly like login/status (usually `"state":"preparing"`).
- Raw ACP without `method` must default to device_code in the embedded runtime (infx test).

### 1.7 `fx/provider/login/status` — `{}`
Result shape (fields omitted when absent):
```json
{"state":"polling","method":"device_code","authorizationUrl":"http://.../codex/device?user_code=TEST-0001",
 "verificationUri":"http://.../codex/device","userCode":"TEST-0001","expiresIn":900,"provider":"Codex",
 "acceptsManualCode":false,"error":"OAuthRequestFailed"}
```
- `state`: `preparing` (polling but code not yet obtained) | `idle` | `polling` | `succeeded` | `failed` | `cancelled`. The terminal state stays
  observable after `pollTransition` consumes it (`provider_login_terminal`), and `error` (Zig error name) after a failure.
- `provider` is the display label (`"Codex"`, `"Grok"`); `method` is the last start's method. The private device code must never appear.
- Success saves the subscription file but does **not** switch provider. **infx reads `state`, `method`, `acceptsManualCode`, `expiresIn`,
  `userCode`, `verificationUri`, `authorizationUrl`.**

### 1.8 `fx/provider/login/submitCode` — `{"code":"..."}`
Errors `-32602 "Missing params"|"Invalid params"|"Params must be object"|"Missing code"`; not accepting → `-32600 "This provider login is not
accepting a manual code"`. Result `{"accepted":true}`. (Grok browser flow only in byok; Google browser flow upstream also accepts a pasted URL.)

### 1.9 `fx/provider/login/cancel` — `{}`
Result `{"cancelled":true}` if a login was polling (cancel requested; state becomes `cancelled` asynchronously), else `{"cancelled":false}`.
**infx reads `cancelled`** and then polls status until state ∉ {preparing, polling}. A cancelled preparing Grok login must not write
`.fx/grok-auth.json`; a new login may start right after.

### 1.10 `fx/provider/usage` — `{}` or `{"provider":"codex"}`
Non-blocking (no network on the reader). Result:
```json
{"kind":"provider_usage","schemaVersion":1,"snapshot":{"provider":"codex","credentialSource":"chatgpt_subscription",
 "accountIdPresent":true,"inputTokens":1200,"outputTokens":800,"totalTokens":2000,"requestCount":2,"contextUsed":0,
 "contextTotal":272000,"primaryLimit":{"kind":"five_hour","remainingPercent":88},"secondaryLimit":{"kind":"weekly","remainingPercent":65}}}
```
`kind` ∈ `five_hour|weekly|daily|monthly|unknown`; limits `null` when unknown. Counters come from the active session; account limits are
overlaid only if the active credential belongs to the requested provider, from a background refresher (5 min). infx returns the raw value.

### 1.11 `fx/provider/setup/start` — `{}` (infx `import_cli_credentials`)
Params, if present, must be an object (`-32602 "Invalid provider setup params" | "Provider setup params must be an object"`). Already running or
completed-but-unread → `-32600 "Provider setup already in progress or awaiting status"`. Starts a thread running `provider_setup.run` and
returns `{"state":"running"}`. Import reads `$CODEX_HOME/auth.json` (default `~/.codex`) and `$GROK_HOME/...` (default `~/.grok`, Grok
issuer `https://auth.x.ai`, client `b1a00492-...`), saving only if no login exists.

### 1.12 `fx/provider/setup/status` — `{}`
`{"state":"idle"}` | `{"state":"running"}` | `{"state":"failed","error":"<ZigErrorName>"}` |
`{"state":"completed","report":{"codex":{"source":"codex_cli","status":"imported"},"grok":{"source":"grok_build","status":"not_found"}}}`;
status ∈ `imported|already_configured|not_found|incompatible|invalid|unavailable`. Completed/failed is returned once, then idle.

### 1.13 `initialize` advertisement
byok adds to `_meta.fx`: `"providerControl":{"switch":true,"login":true,"loginMethods":["device_code","browser"],"setup":true,
"configureByok":true,"usage":true,"status":true,"logout":true,"refresh":true}` (omitted on wasm). Add `"providers":["gateway","codex","grok","google","vercel"]`.

## 2. Embedded runtime config fields

byok `src/core/embedding/runtime.zig` `Config` (JSON from `fx_runtime_create`): `provider` (default `gateway`), `api_key`, `responses_base_url`,
`model`, plus `home`, `workspace_root`, `inherit_provider_environment`, `environment[]`. Effect in byok:
- create refuses a `responses_base_url` fx will not use (`byok_binding.checkNamedBaseUrl`, on the trimmed URL without a trailing
  `/responses`) with `InvalidBaseUrl` or `InsecureBaseUrl`, whatever the provider, and `fx_last_error` reads `"<name>: <advice>"`
  (`runtime.createAdvice`). `environment[]` entries are not checked at create, since programs fx starts may read them.
- builds a **per-instance environment** (`environment_scope`) of two maps (`runtimeEnvironments`); neither changes the process's own.
  - What a program the runtime starts **inherits**: a clone of the process env without the provider-prefixed names (`provider_prefixes`:
    `FX_*`, `OPENAI_*`, `GROK_*`, `CODEX_*`, `AI_GATEWAY_*`, `VERCEL_*`, `GEMINI_*`, `GOOGLE_*`, `XAI_*`, `OPENROUTER_*`), then the
    `environment[]` entries without such a prefix. An entry replaces the host's value, so an empty value blanks a host variable.
  - What only fx reads, its **own**: `HOME=home`, `FX_EMBEDDED_RUNTIME=1`, `api_key` → `OPENAI_API_KEY`, `responses_base_url` →
    `FX_RESPONSES_BASE_URL` (length checks 64 KiB / 16 KiB), the provider-prefixed `environment[]` entries, and the host's
    provider-prefixed names when `inherit_provider_environment`.
  - fx reads its own map first and the inherited one for every other name (`io.getenv`). A program gets only the inherited one
    (`io.cloneEnvironMap`, the scoped spawn), so it keeps the host's `HOME` and never gets the key, the base URL or a provider-prefixed
    name. `~` in a tool path, the turn context's `home_directory` and the shared `fxtool` folder follow the home a program has
    (`io.childHomeDir`, `io.childGetenv`); fx's profile stays under `home/.fx`.
- `acp.runWithTransport` with `provider_override=config.provider`, `model_override=config.model`, `home_override`, `workspace_root_override`,
  `default_login_method=.device_code`, `secret_store=host.unavailable_secret_store` (file-backed logins under `home/.fx`).
- `retry_budget_ms` → `recovery_retry_budget_ms` (`recovery.hostRetryBudget`: null gives `default_retry_budget_ms`, five minutes;
  more than a day is refused with `InvalidRetryBudget`). ACP puts it in every turn's agent config and in the tool context, from which
  a subagent's turn takes it. `fx acp`, the TUI and `fx ask`'s subagents have none.
- byok BYOK resolution: key = `gateway-auth.json` binding if present, else `OPENAI_API_KEY`; base = binding's base_url, else
  `FX_RESPONSES_BASE_URL`, else `OPENAI_BASE_URL`, else `https://api.openai.com/v1`. The first set variable decides: one that names a
  URL fx will not use leaves the environment without a pair, so `byok` gets no key and sends nothing, and the next variable and the
  default are never tried.
- infx test `native_turn_streams_and_isolates_provider_credentials`: two runtimes in one process with different `api_key`/`base_url` must
  send `Bearer key-a` only to model A — **so this must not use process-global setenv**.

Upstream equivalent: `acp_runner.Config` already has `provider_override: ?ProviderId`, `model_override`, `home_override`,
`workspace_root_override`, `credential_override` (Vercel AI Gateway key only, source `.ai_gateway_api_key`), `configured_providers_json`
(libfx kernel only). Upstream reads env through `io_mod.getenv`; there is no environment_scope (the embedding port spec must bring
`environment_scope.zig` + `embedding/runtime.zig` + `c_api_main.zig`; this spec assumes it). Mapping on upstream:
- `provider` (wire id) → `provider_override = wireToProvider(id)` (`gateway`→configured `byok`; `vercel`→`.gateway`; `google`→`.google`).
- `api_key` → keep byok behavior: overlay `OPENAI_API_KEY`. The synthesized `byok` definition authenticates from it (4.1). If
  `provider=="vercel"` and `api_key` is set, also pass it as `credential_override` (upstream's own embed path).
- `responses_base_url` → overlay `FX_RESPONSES_BASE_URL`, read by the `byok` synthesizer.
- `model` → `model_override` (upstream `.configured` requires a model: the synthesizer's catalog fallback in 4.1 covers `model == null`).
- Keep `default_login_method` as a new `acp_runner.Config` field (`login_flow.Method`, default `.browser`; embedded `.device_code`).

## 3. Upstream functions per method (implementation map)

New file `src/acp/provider_control.zig` holds the handlers (keeps server.zig diff small); server.zig only adds enum tags + dispatch + state fields.

| method | upstream calls |
|---|---|
| switch | job → `auth_runtime.prepareCredential(alloc, transport, secret_store, target, pref)` (byok: credential built from binding, see 4.1) → `model_provider.authorizesCredential` → `server.catalogProviderFor(state,target)` → `catalog_provider.fetch(alloc,{.access=credentials.catalogAccessForCredentialAndAccount(...),.endpoint=state.cfg.gateway_models_path,.cancel_flag=&state.provider_job_cancel,.view=.picker})` → model select (as `handleSetConfigOption` L5718-5735, plus byok fallback `catalog[0]` for configured with `fetch_models`) → `commitActiveSessionProvider` (if session) → `capability_resolver.adoptOwnedCatalog` → `supersedeStartupCredential` → `adoptServerCredential`. **Refactor**: extract L5613-5760 of `handleSetConfigOption` into `pub fn activateProvider(state, alloc, target, session: ?*ActiveSessionState, cancel: *atomic bool, credential_override: ?Credential) ActivateError!Activated` and call it from both. |
| status | read `state.provider/selected_model/api_key/credential_source/account_id` under the credential lock (upstream uses `subagent_authority_mutex` around credential swaps). |
| logout | codex `chatgpt_oauth.logout(alloc, transport, null)`; grok `grok_oauth.logout(...)`; google `google_oauth.disconnectAccount(alloc, transport, null)` (or `signOutOnDevice` for local-only); vercel `login_flow.logout(alloc, transport, ...)`; byok `byok_binding.delete()` (4.1); other configured → `-32602 "Configured providers have no stored sign-in"`. Then clear active credential if `state.provider` matches (`auth_transition.logoutFallbackProviders` is TUI-only; ACP keeps byok semantics: no automatic switch). |
| refresh | codex `chatgpt_oauth.loadAccess(alloc, transport, .force)`; grok `grok_oauth.loadAccess(..., .force)`; google `google_oauth.loadAccess(..., .force)`; vercel `auth_runtime.refreshCredentialForAccount(transport, alloc, .fx_login, .force, team, null)`; then `activateProvider` with the refreshed credential. byok/configured → `-32602 "OAuth refresh requires codex, grok, google, or vercel"`. |
| configure | validate with ported `byok_binding.validate`; job: fetch `{base}/models` via configured catalog provider with a temporary definition, `byok_binding.saveAndActivate(base,key)`, rebuild the `byok` definition in `state.configured_providers`, `activateProvider(configured byok)`. Response adds `responseUrl` (= definition `request_url`) and `credentialPersistence:"profile"`. |
| login/start | `login_flow.SignInRuntime` in `state.provider_login`. codex: browser `chatgpt_oauth.startSignIn`, device `chatgpt_oauth.startDeviceSignIn` (ported); grok: `grok_oauth.startSignIn` / `startDeviceSignIn` (ported); google: `google_oauth.startSignIn` (browser only; `device_code` explicit → `-32602 "google supports only browser sign-in"`, omitted → browser); vercel: `SignInRuntime.start(alloc, transport)` (device only; `browser` explicit → `-32602`). Auto-detect order: stored codex, grok, google, else codex. |
| login/status | `SignInRuntime.pollTransition(alloc)` + `snapshot()`; map `verification_uri`→`verificationUri` (device) / `authorizationUrl` (browser: upstream stores the authorize URL in `verification_uri`; use `browserUrlAlloc` for `authorizationUrl` in both cases = `verification_uri_complete orelse verification_uri`), `user_code` (omit if empty)→`userCode`. Add `expires_in` to upstream `SignInSnapshot` (from `flow.device.expires_in`). On `.succeeded` with `.vercel` completion, save with `TeamSelection.currentTeam()` (no picker in ACP). |
| login/submitCode | `SignInRuntime.submitManualCode(alloc, code)` (grok `submitBrowserManualCode`, google `submitBrowserManualUrl`). |
| login/cancel | **do not** call upstream `SignInRuntime.cancel(alloc)`: it sets the state to cancelled and then `join()`s the sign-in thread, which blocks the ACP read loop for the whole in-flight HTTP request (the infx test holds the device request 3 s and requires cancel within 1 s). Add byok's `requestCancel() bool` (only if `state == .polling`: set `cancel_requested`, return true); the thread ends in `.cancelled` and `pollTransition` reaps it. |
| usage | token counters: add `provider_usage_totals: types.Usage` + `provider_request_count: u64` to `ActiveSessionState`, `add(active.usage)` when a prompt is reaped; context total from `capability_resolver.available(model, ...)` context window. Account limits: one `usage.Dashboard` per server (`usage_host.host(home)`), `open(usage.Credential{.scope=.codex|.grok, .bearer, .account_id, .subject})` after each activation, `refresh()` at most every 5 min (it runs its own worker), and `snapshot()` on request: codex `codex_usage.limits[0].primary/secondary` → `remainingPercent = 100 - round(used_percent)`, kind by `window_seconds` (18000 five_hour, 86400 daily, 604800 weekly, ≥2419200 monthly, else unknown); grok `grok_usage.used_percent` → primary with `period_kind` weekly/monthly. |
| setup/start, status | port `provider_setup.zig` (Codex CLI / Grok Build import) onto upstream `chatgpt_session`/`grok_session` (`subscription_session.Store`): add `saveImportedSessionIfAbsent` to the Store (mutation lock; save only if `load()` is null → `.saved|.already_present`). Port byok `ProviderSetupRuntime` (start/poll thread) next to it. |

## 4. User-facing pieces and recommendations

### 4.1 Generic BYOK provider config + `~/.fx/gateway-auth.json` → **port, as a synthesized configured provider**
Upstream configured providers (`settings.json` `"providers":{"name":{"protocol":"openai-responses","base_url":"https://…/v1","auth":{"type":"bearer","env":"VAR"}}}`)
cover arbitrary endpoints but hold no secret and cannot be written from ACP. Keep upstream's mechanism for user-authored connections (it is a
superset of byok's "generic BYOK provider config" — protocols openai-responses / openai-chat-completions / anthropic-messages, headers, timeouts,
model metadata) and add one built-in, synthesized connection `byok`:
- New `src/core/auth/byok_binding.zig` = byok `gateway_session.zig` ported verbatim (file `gateway-auth.json`, schema v1, lock, process
  snapshot, `validate`, `parseConfigureArgs`, `saveAndActivate`, `deleteStoredSession`, `copyStoredBinding`). Add
  `profile_paths.gateway_auth_file_name = "gateway-auth.json"`.
- New `configured_provider.Auth` variant `byok_profile` (internal only; parser never produces it). Credential resolution
  (`credentials.zig` L462 switch): binding api_key if a binding exists, else `loadEnvCredential("OPENAI_API_KEY", .configured)`.
  Other switch sites to extend: `configured_provider.zig:binding_identity` (hash tag only), `gateway/configured_transport.zig:492`
  (Authorization = resolved token, same as `.bearer`), `core/cli/doctor_runtime.zig:526`, `core/mods/verbs.zig:1434`.
- `byok_binding.definition(owned_alloc) Definition`: `id="byok"`, `protocol=.@"openai-responses"`, `base_url` = binding base_url, else
  `FX_RESPONSES_BASE_URL`, else `OPENAI_BASE_URL`, else `https://api.openai.com/v1` (normalized: trim `/`, strip trailing `/responses`;
  a refused environment URL keeps the default here, but `loadApiKeyFor` then gives the connection no key),
  `auth=.byok_profile`, `fetch_models=true`, no metadata.
- Inject it in `config_runtime.loadConfiguredProviders` and in `Registry.parse`'s callers used at startup (`startup_state`), appended after
  settings definitions; reserve the id `byok` in `configured_provider` (`reserved_provider_advice`). A settings entry named `byok` is refused.
- Model selection for `.configured` with `fetch_models` and no saved model: use `catalog.items[0]` (upstream currently errors
  `"Configure a model for the selected provider"`).
- Keep byok semantics: binding wins over env; it is a pair (URL+key) and survives switching away and back.
- Safety review (fork(byok)): in the `auto` permission mode a `byok` session's actions are reviewed by the model that the `review_model`
  setting or `FX_REVIEW_MODEL` names, on the same endpoint with the same key, else by the session's model
  (`gateway/chat_completions.zig:reviewerModel`). Settings cannot define `byok`, so it has no `reviewer_model` of its own. A connection from
  settings keeps its `reviewer_model`, else the session's model, and ignores `review_model`, which often names an AI Gateway model its
  endpoint does not serve. The value goes out as the model name, so it must name a model the endpoint serves. A review the endpoint refuses,
  as with HTTP 400 or 404, fails closed like any refused review: fx sends it once, the session's model does not stand in, and the action is
  held, with a prompt where a person can answer. A rate limit, a 5xx, or a lost connection is sent again within the review's two-minute
  budget, as for every review.

### 4.2 `/provider gateway <url> <key>` → **port as an argument form of upstream `/provider`**
Upstream `/provider` (`app_auth_runtime.runProviderCommand(app, agent)`) opens the picker and ignores args. Change: `runProviderCommand(app, agent, args)`
— empty → upstream picker; `<id>` → switch (accept wire ids, incl. `gateway`=byok, `vercel`); `gateway <base-url> <api-key>` →
`byok_binding.parseConfigureArgs` → same configure job off the UI thread (upstream provider-switch worker in `provider_runtime.zig`). Usage text:
`Usage: /provider [gateway|codex|grok|google|vercel|<configured>] or /provider gateway <base-url> <api-key>`. Port byok
`input_submit_runtime.recordAcceptedSlashCommandHistory` rule: never record `/provider X Y...` (3+ tokens) in prompt history (secret).
`commands.zig` help_entry for `/provider` updated, `has_args=true` already, add `accepts_payload=true`. `/logout gateway` → delete binding
(extend upstream `parseLogoutCommandArgs`: `gateway` now means byok; `vercel` is the Vercel login).

### 4.3 Codex/Grok OAuth sign-in → **keep upstream browser flows; port byok device flows**
Upstream `/login` picker (codex, grok, google, vercel) stays. Port `src/core/auth/device_oauth.zig` (byok, 326 lines) and add
`startDeviceSignIn` to upstream `chatgpt_oauth.zig`/`grok_oauth.zig`, plus `SignInRuntime.startPreparing(alloc, transport, prepare_fn)`
(byok `login_flow.zig` L107-180: state `.polling` with `flow==null` ⇒ snapshot `preparing=true`, prepare runs on the sign-in thread and honors
`cancel_requested`). Endpoints: Codex `POST {issuer}/api/accounts/deviceauth/usercode` → poll `{issuer}/api/accounts/deviceauth/token` →
token exchange with `redirect_uri={issuer}/deviceauth/callback`, verification `{issuer}/codex/device`; Grok RFC 8628
`POST {issuer}/oauth2/device/code` (`scope` incl. `offline_access`, `referrer=grok-build`), poll token endpoint with
`grant_type=urn:ietf:params:oauth:grant-type:device_code`. Use upstream's test env names (`FX_TEST_CHATGPT_ISSUER_URL`, `…_TOKEN_URL`,
`FX_TEST_GROK_ISSUER_URL`, `…_TOKEN_URL`, `…_USERINFO_URL`, `…_REVOKE_URL`, `FX_TEST_OPENAI_CODEX_MODELS_URL`, `FX_TEST_XAI_GROK_MODELS_URL`,
`FX_TEST_XAI_GROK_MODALITIES_URL`); usage origins `FX_TEST_CHATGPT_ORIGIN`, `FX_TEST_GROK_ORIGIN`. **infx follow-up**: rename the fixture env in
`tests/auth.rs` `OAuthFixture::builder` from `FX_E2E_*`/`FX_CODEX_ACCOUNT_BASE_URL`/`FX_E2E_XAI_GROK_BILLING_URL` to these names (or keep
an alias table in the embed overlay; renaming is cleaner). Optional TUI: offer "Use a device code" in the `/login` sign-in stage for codex/grok.

### 4.4 Usage display → **keep upstream `/usage` dashboard**
Upstream `/usage` (src/usage/*: Codex `wham/usage` limits + per-model breakdown, Grok `/billing` credits, Vercel spend) supersedes byok's
footer `Usage: 2k` / `5h 88% · week 65%` (`provider_usage.Summary.statusline`). Port only `provider_usage.Summary` JSON (`writeJson`, ~80 lines)
for the ACP method, fed from upstream `usage.Snapshot` as in §3. If the footer statusline is wanted, it can read the same snapshot later.

### 4.5 Provider switching gateway|codex|grok → **upstream picker + ACP `activateProvider`**; Gemini/Google and Vercel exposed via the
wire ids above. infx follow-up (optional): extend `Provider` with `Google`, `Vercel`, `Custom(String)` (serde untagged string), update the
`--provider` help in `bin/infx.rs`.

## 5. Minimal new/changed upstream files

New:
1. `src/acp/provider_control.zig` (~900 lines): `wireToProvider/providerToWire`, handlers for the 12 methods, `ProviderJob`
   {kind: logout|refresh|explicit_switch|configure_byok}, `startProviderJob/reapProviderJob/providerJobMain/runProviderJob` (byok server.zig
   L2148-2410 adapted to call `server.activateProvider`), `writeProviderLoginSnapshot`, setup runtime glue, usage JSON.
2. `src/core/auth/byok_binding.zig` (port of byok `gateway_session.zig`, ~450 lines incl. tests) + `definition()` synthesizer.
3. `src/core/auth/device_oauth.zig` (port, 326 lines).
4. `src/core/auth/provider_setup.zig` (port, Codex CLI/Grok Build import + `Runtime{start,poll}`).
5. `src/core/session/provider_usage.zig` (port `Summary`, `WindowKind`, `WindowRemaining`, `writeJson`; add `fromUsageSnapshot(usage.Snapshot)`).

Changed:
6. `src/acp/server.zig`: `AcpMethod` + 12 tags in `parse`, `waitsForActivePrompt`, new `allowedDuringProviderJob`; dispatch to
   `provider_control`; `ServerState` fields `provider_login: login_flow.SignInRuntime`, `provider_login_provider: ?WireProvider`,
   `provider_login_method: login_flow.Method`, `provider_login_terminal: ?SignInState`, `provider_login_error: ?[]const u8`,
   `provider_job_thread/running/cancel`, `provider_setup`, `usage_dashboard`; `handleCancel` also sets `provider_job_cancel`; `deinit` reaps the
   job and sign-in thread; extract `activateProvider` from `handleSetConfigOption`; initialize passes `provider_control_capable`.
7. `src/acp/types.zig`: `AgentCapabilities.provider_control: bool`; write `providerControl` in `_meta.fx` (§1.13).
8. `src/core/cli/acp_runner.zig`: `Config.default_login_method: login_flow.Method = .browser`.
9. `src/core/auth/login_flow.zig`: `PreparedSignIn`, `PrepareSignInFn`, `SignInRuntime.startPreparing`, snapshot `expires_in_seconds`,
   non-joining `requestCancel` (upstream `cancel` joins the thread).
10. `src/core/auth/chatgpt_oauth.zig`, `grok_oauth.zig`: `startDeviceSignIn` (+ `prepareDeviceSignIn` using `configuredEndpoint` and the
    existing `completeSignIn/saveSignIn`).
11. `src/core/auth/subscription_session.zig`: `Store.saveImportedSessionIfAbsent`.
12. `src/core/config/configured_provider.zig`: `Auth.byok_profile`, reserve id `byok`; `config_runtime.loadConfiguredProviders` and
    startup registry: append `byok_binding.definition()`; `credentials.zig`, `configured_transport.zig`, `doctor_runtime.zig`,
    `mods/verbs.zig`: handle `.byok_profile`.
13. `src/core/shared/profile_paths.zig`: `gateway_auth_file_name`.
14. `src/core/app/app_auth_runtime.zig` + `src/main.zig` + `core/slash_commands/command_router.zig`: `/provider` args (§4.2), `/logout gateway`;
    `input_submit_runtime.zig` history redaction; `builtins/commands.zig` help text.
15. Embedding (other spec): `core/embedding/runtime.zig` maps `provider/api_key/responses_base_url/model` per §2.

Tests to carry: byok server tests for method parsing (L3124-3132), provider params validation, `gateway_session` tests, `device_oauth` tests,
`provider_setup` tests, `provider_usage` tests; acceptance = infx `cargo test -p infx --test auth --test native` green against the new libfx.

Risks: upstream Codex model catalog parser may require fields absent from infx's `/codex/models` fixture (`supported_in_api`, etc. are present;
verify `FX_TEST_OPENAI_CODEX_MODELS_URL` parsing); upstream `credentials.requireSignInStorage` must accept file storage when
`secret_store = unavailable` (embedded); Vercel device login in ACP lands on a team without a picker.
