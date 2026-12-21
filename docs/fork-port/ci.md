# Fork CI (GitHub Actions)

The fork keeps a small workflow set modelled on byok's (`origin/byok`
`.github/workflows`), adapted to this tree and Zig 0.17.1. Nothing in it needs a
repository secret, signing, a CDN, PGSO evidence or a live model, except
byok's release, which runs only on `byok`.

## What runs

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | push to any branch but `main`/`byok`, pull request, manual, `workflow_call` from `release.yml` | see below; a push or pull request runs only what its change needs (below) |
| `native-libraries.yml` | `workflow_call` (CI, with a `matrix` input naming the targets; a release gets all five through its call of CI) | `scripts/package-native.py` on a runner of each infx target: builds `libfx_core` (`zig build libfx -Dcpu=baseline -Dembedded-strip=true`), links `scripts/native-smoke.c` against it, runs it, `scripts/smoke-native-cancel.py` (a cancel of a silent stream through the C ABI against a loopback fake) `scripts/smoke-native-reexec.py` (one auto-mode turn that runs `git status --short` through `exec_command` against the same kind of fake: the command runs after one review and the library never starts the host program again), and `scripts/smoke-native-retry-budget.py` (a fake that answers every request with HTTP 503: a `retry_budget_ms` of 0 ends the prompt after one request and 1500 after two, and one over a day is refused at create), and packages `fx-native-<target>.tar.gz` + `.sha256` with a manifest (the archives infx pins) |
| `release.yml` | push to `byok` (and manual, but its first job only passes on `refs/heads/byok`) | byok's release unchanged in behaviour: when the version in `src/version.zig` has no `v<version>` tag, runs the full CI suite and, beside it rather than after it, builds fx for linux x86_64/aarch64, macOS x86_64/arm64 (signed by `scripts/sign-macos-release.sh`: Developer ID + notarization when the `apple-signing` secrets are set, otherwise an ad-hoc signature) and windows x86_64 (kept as run artifacts for a week, and the release job checks all five archives are there before it publishes); the native libraries come from the CI suite. Once both pass, it tags the commit and publishes a GitHub Release with the `<!-- release:start -->` CHANGELOG entry |

`ci.yml` jobs:

- **Format and source checks**: `zig fmt --check` (src and the build files),
  `check-public-surface.sh`, `check-indexer-boundary.sh`, and
  `unit_test_shards check` (every named test in exactly one shard).
- **Unit tests (ReleaseSafe)** on linux-x86_64, linux-aarch64 and
  macos-aarch64, four shards each (`scripts/unit_test_shards.py`, as upstream;
  shard 0 runs `zig build test`, the others `zig build test-fx`), with
  `--test-timeout 10m`. Linux installs zsh and tmux as upstream did. Shard 0
  then runs `scripts/smoke-binary.sh` on the fx binary the tests installed
  (the unit tests depend on the install step), which the separate Build jobs
  did before. The fork deals the test groups to the shards by weight rather
  than by number of tests: each test counts a share of compile time, each
  group adds the seconds its tests took to run (`scripts/unit_test_weights.json`,
  measured with `scripts/unit_test_times.py`, whose header says how), and
  shard 0 starts with the time of its extra session manager and fuzz seed
  tests. Before, one shard held both slow groups (`core/workspace`,
  `ui/resize_tests`) and ran 7 to 11 minutes of tests against 1 to 3 for
  the others. Measure again when a shard's test time drifts well past the
  others'.
- **Windows (windows-2025)**: `zig fmt --check src/`, ReleaseSafe build, the
  Windows runtime tests byok ran that still exist (one filter a line in
  `scripts/windows-ci-tests.txt`, below), and a CLI + ACP `initialize` smoke
  test.
- **Cross build**: x86_64-windows, aarch64-macos, x86_64-macos,
  aarch64-linux (ReleaseSafe).
- **Native libraries**: `native-libraries.yml` for x86_64/aarch64 linux-gnu,
  x86_64/aarch64 apple-darwin and x86_64-pc-windows-msvc.
- **WASM and N-API builds**: `-Dwasm-surface=core` and `term` (ReleaseSmall),
  `-Dnapi-surface=core`.
- **Benchmarks build**: `zig build bench-file-index bench-grep`.
- **CI script tests**: `scripts/tests/test_ci_scope.py` (the scope rules,
  the job wiring of `ci.yml` and the Windows platform detector) and
  `scripts/tests/test_unit_test_weights.py` (the weighted shards).
- **CI result**: one job that passes when every other job passed or was not
  needed. Its step "Full suite passed" runs only in a run that ran
  everything.

### Which jobs a change runs

The **Scope** job (`scripts/ci_scope.py`) compares the commit with a base
and turns the changed paths into the jobs above:

- Base: for a pull request, its base commit. For a push, the newest commit of
  the branch whose `ci.yml` push run passed and that the pushed commit descends
  from (so a run checks what changed since the last green one), else
  `byok`'s tip (a tree diff, which needs no shared history).
- `byok`'s tip or a pull request's base counts only when CI passed on that
  very commit: a push or manual `ci.yml` run, or a release run whose suite
  ran in full (its `tests / CI result` job has a passed "Full suite passed"
  step). `byok` runs no CI of its own on a push, so after a merge that was
  not a fast-forward, or a commit pushed straight to `byok`, the next branch
  run checks everything.
- `docs/`, `examples/`, top-level `LICENSE`/`.gitignore` and Markdown outside
  `src/`, `tests/` and `include/`: only the format and source checks job
  runs (a few minutes), since its public-surface audit scans every tracked
  file.
- `src/`, `tests/`, `benchmarks/` (whose tests run in `zig build test`):
  format checks, Linux unit tests (both arches), cross builds of fx and of
  libfx (Windows MSVC and macOS), WASM/N-API, Linux native libraries and the
  benchmarks build.
  - macOS unit tests and the macOS native libraries are added when upstream's
    `scripts/detect-macos-need.sh` says the change reaches macOS code
    (`scripts/zig_platform_code.py`: a changed line inside a macOS or Linux
    branch, a macOS API, or a test of a macOS-only file). The cross builds
    still compile both macOS targets for every code change.
  - The Windows job and the Windows native library are added when the change
    touches the session store (`src/core/session_manager/` and its trace and
    fuzz corpora), code the job's `fx.exe` CLI and ACP smoke runs (`src/main.zig`,
    `src/acp/`, `src/core/auth/`, `src/core/execution/`, `src/core/shared/`),
    a file holding a test from `scripts/windows-ci-tests.txt`, or Windows or Linux code
    (`zig_platform_code.py --platform windows`, the same rules with Windows
    names: `.windows` branches, `std.os.windows`, names that say Windows,
    files named for Windows).
- `include/`, `scripts/package-native.py`, `native-smoke.c`,
  `smoke-native-cancel.py`, `smoke-native-reexec.py`,
  `smoke-native-retry-budget.py`: the native libraries for all five targets.
- `scripts/tests/`: the CI script tests and the format and source checks
  (its audit scans every file). Other `scripts/`: the format and
  source checks.
- Everything runs for a change to `.github/`, `build.zig`, `build.zig.zon`,
  the other build files, `scripts/ci_scope.py` and the scripts it relies on,
  `scripts/unit_test_shards.py`, `scripts/smoke-binary.sh`,
  `scripts/windows-ci-tests.txt`, and any path the rules above do not name.
- Everything also runs for a manual run, a call from `release.yml`
  (`full: true`), and whenever the base cannot be read (the job says why in
  its summary).

The job summary lists the base, the changed paths and why each job runs.
To run everything on a branch, start CI by hand (Actions > CI > Run
workflow).

### Windows test filters

Kept from byok's `full-ci.yml` `windows-native` job (the test still exists):
"model tool projection identifies the actual default command shell",
"browser callback survives a reset queued before accept", the six "unified exec
..." tests (returns short commands synchronously, Windows resolver runs commands
through installed Git Bash, keeps long process addressable and polls output,
writes interactive input without blocking the caller, activates the observer
before a direct write can fail, manager cleanup terminates a still-running
process group), "Codex CLI parser validates the account bound to the access
token", "Grok Build parser", "provider setup JSON never contains credentials",
"provider setup poll does not expose the completion transition as idle",
"snapshot round trips, rejects tampering", "device OAuth".

Added by the fork for the v2 session store: "ACP session/remove deletes the
session it just prompted" (delete of the active session right after a turn,
and Busy while another open holds a session) and "ACP load and resume of a
session another open holds are busy at once" (the lock file names its
holder's PID). The Windows job also runs the store's own tests, `zig build
test-session-manager`, with and without its fault hooks.

Added by the fork for Unified Exec's standard input: "a command without a
terminal reads end-of-file on stdin" (a PowerShell command's read of standard
input ends at once, because the command's stdin is `NUL`) and "non-tty
write_stdin accepts polling and control-c only" (control-C ends the command's
job; no other test runs that branch).

Added by the fork for Unified Exec's output: "a snapshot under its limit
keeps every byte", "a cut snapshot keeps the first and the last bytes"
(a stream's start, its end, and the count of what was left out), and "the
state of an exec result comes before its output" (exit_code, signal, or
session_id first). They are pure, so they hold on every platform.

Dropped because no test of that name exists in this tree (byok's Windows code
they tested was not carried over, see `windows.md`): "resolver builds Windows
command invocations", "Windows shell discovery prefers Git Bash installations
and PATH roots", "Windows resize polling applies changed console geometry",
"raw console setup restores captured modes after a partial failure", "platform
temporary directory resolves to an existing absolute directory", "temporary
image snapshots use the platform temporary directory", "web_fetch Windows
connect control does not truncate a later deadline to one second", "Windows AFD
listener accepts a connection arriving during the wait", "browser callback
reads request bytes arriving after accept", "browser callback classifies the
Windows AFD reset status as unrelated", "unified exec Windows reaps each
completed stdin writer before replacement", "private file permissions accept
owner-only read-only mode", "bounded native profile file is present", "Grok
team refresh preserves the principal binding", "Grok team principal round trips
for refresh", "ACP provider replies expose settled state", "device login
preparation and cancellation", "recovery markers are idempotent and clear
durably", "cloneEnvironMap converts the native Windows environment to WTF-8",
"native hosts still load project instruction files".

The v2 session store's own tests (`zig build test-session-manager`) run on
Windows. The store came from upstream after byok; a first trial run on
windows-2025 failed 129 of its 621 tests (folder renames and deletes with
open handles, lock PIDs, read-only blobs, mode-bit checks, fault-injection
traces). `windows.md` lists what the port changed and the tests that skip
there.

byok's Windows smoke test also ran `fx setup --json` and the ACP
`fx/provider/setup/*` methods; `fx setup` is removed upstream and ACP needs a
credential at `initialize`, so the smoke test runs `help`, `status --json` and
an ACP `initialize` with a synthetic `AI_GATEWAY_API_KEY`.

## What was dropped, and why

Upstream workflows (vercel-labs/fx) removed from this tree:

| Workflow | Why |
|---|---|
| `ci.yml` (upstream's) | replaced by the fork's `ci.yml`. Of its jobs, the fork keeps the sharded unit tests, formatting, public-surface/indexer checks and the WASM/N-API builds. Dropped: the other ~25 boundary/script checks and Python script test suites (they test upstream's release/CDN/PGSO/merge-queue tooling); the TLA+ model and driver jobs (`checks-recovery-*`, `checks-models`, `drivers`, `tla-transcript-window`, `tla-subagent*`, `tla-managed-execution`, `tla-acp`) — they need TLC downloads and several model the removed MCP/hooks code or upstream's `shell`/managed-execution path that exec_command replaced; `ci-need` (merge-queue/upstream infra); `sdk-napi-pgso` (PGSO evidence); the SDK Node/Bun/Browser test jobs, `sdk-model` and `sdk-package-guards` (upstream npm packaging); the deterministic E2E shards (TS tests written against upstream's `shell`/`monitor` tools, MCP and hooks, so they would first need porting to exec_command); `E2E ACP (live models)` (needs `AI_GATEWAY_API_KEY` and live calls); `lint-scripts` (upstream's script list) |
| `release.yml` (upstream's) | replaced by byok's release: upstream's needs Vercel's Apple signing, `BLOB_READ_WRITE_TOKEN` (CDN), Google OAuth secret and PGSO evidence |
| `dev-build.yml`, `dev-release.yml` | dev channel builds published to Vercel's CDN; need `BLOB_READ_WRITE_TOKEN`, `FX_GOOGLE_OAUTH_CLIENT_SECRET`, `FX_WEB_DEPLOY_HOOK_URL` |
| `cdn-backfill.yml` | CDN upload; needs `BLOB_READ_WRITE_TOKEN` |
| `release-dry-run.yml` | rehearses upstream's release (signing, CDN layout) |
| `sign-macos-arm64-from-run.yml` | Vercel Developer ID signing (`apple-signing` secrets, Vercel identity) |
| `publish-libfx.yml` | publishes the upstream `libfx` npm packages after CI/Release on `main`; needs npm publishing rights the fork does not have (byok carried it too, but it never ran for the fork) |
| `pgso-*.yml` (bisect, bisect-round, linux-arm64, linux-x86_64, macos-arm64, stale-linux-arm64, stale-macos-arm64) | profile-guided size optimisation: needs PGSO evidence artifacts, LLVM setup and the Google OAuth secret |
| `bench.yml` | upstream's latency gates (hyperfine download, TUI performance E2E, PGSO artifacts); the fork's CI only builds the benchmarks |
| `binary-size.yml` | size comparison against upstream's main and PGSO estimates; the fork's cross build reports sizes in the job summary instead |
| `examples.yml` | builds upstream's `examples/` against the npm SDK |
| `fuzz.yml`, `fuzz-debug-search.yml` | nightly/PR fuzzing (long-running); the fuzz seed corpora still run as unit tests in shard 0 |
| `macos.yml`, `macos-label.yml`, `macos-e2e.yml` | upstream's label-gated macOS jobs; the fork's CI runs the macOS unit tests when `detect-macos-need.sh` asks for them (above) and always in a full run. macOS E2E dropped with the other E2E |
| `tla-configured-provider.yml`, `tla-mods.yml` | TLA+ models (TLC download); not part of the fork's gate |
| `tsan.yml` | Thread Sanitizer build of the whole suite (needs a separate LLVM toolchain setup and ~2 h) |

Also removed: `.github/actions/*` (upstream's composite actions for its cache
policy, PGSO, LLVM and binary-size reports); the fork uses `mlugg/setup-zig`
directly, as byok did.

byok workflows not carried over: `full-ci.yml` (merged into `ci.yml`, which now
runs on both pushes and pull requests), `bench.yml`, `binary-size.yml` and
`pgso-macos-arm64.yml` (same reasons as above), `publish-libfx.yml` (above).

## Notes

- Zig caches: every job restores and saves its Zig cache through
  `mlugg/setup-zig` (a few seconds each way). fx compiles as one unit, so a
  changed source file rebuilds fx and its tests whatever the cache holds; the
  cache mostly saves the Zig download and the small dependencies. It was
  left as it was.

- A push to `byok` releases the version in `src/version.zig` when no tag has
  it yet: `v0.0.20` was the first release of the rebuilt tree, `v0.0.21` adds
  the Windows session store fixes. Upstream's own versions keep counting too,
  so a later upstream merge may need the fork's version raised past them.
- `scripts/package-native.py`, `native-smoke.c`, `smoke-native-cancel.py`,
  `sign-macos-release.sh` and `fork-sign-and-notarize-macos.sh` come from byok
  (Zig 0.17.1, version read from `src/version.zig`). Upstream's
  `sign-and-notarize-macos.sh` (Vercel's identity) is left as it was.
