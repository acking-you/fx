# Upstream's pull request, CI, documentation and release process

<!-- Moved out of AGENTS.md on 2026-12-14. -->

This is how upstream (`vercel-labs/fx`) runs pull requests, CI, the fx.sh manual and releases. The fork does not run most of it: its CI is `docs/fork-port/ci.md`, and its release is byok's (`AGENTS.md` **CI and releases**). It is kept here, unchanged, for reference when syncing with upstream; the workflows and labels it names are upstream's.

### Pull Request Classification

Every pull request must have exactly one `type:` label before it merges, chosen by its primary intent:

* `type: bug`: fixes incorrect behavior

* `type: feature`: adds a new user-facing capability

* `type: improvement`: improves existing user-facing behavior

* `type: docs`: changes documentation only

* `type: maintenance`: changes internal tooling, dependencies, CI, or implementation structure without a user-facing behavior change

* `type: release`: prepares or repairs a release

* `type: security`: fixes or hardens a security boundary

If the authenticated contributor can manage labels on `vercel-labs/fx`, which takes triage access or higher, assign the label when the PR is opened and keep it accurate when the PR changes. For a mixed PR, choose the label that describes the primary reason the PR exists. If that is ambiguous, ask before applying or changing the label. Outside contributors cannot manage labels, so their pull requests do not need one when opened: a maintainer applies it during review. Do not hold an outside contributor's PR in draft for a missing label.

Keep PR titles as clean imperative sentences, such as `Restore feedback report file clipboard`. Do not add bracketed prefixes such as `[bug]`, `[feature]`, or `[improvement]`. Type belongs in the label, not the title.

### CI on Pull Requests

Do not run the complete deterministic test suite locally as the default development loop. Run the focused test for the changed path, build the binary, and exercise that path with `./zig-out/bin/fx`.

After the focused checks pass, create a clean checkpoint commit, push the non-`main` feature branch, and open a draft PR immediately. Linux is the gate for every change because most fx behavior is identical on every platform:

* `.github/workflows/ci.yml` runs on Linux x86_64. It checks formatting, deprecated Zig declarations, the PGSO corpus, the public surface, and the agents, compactor, indexer, recovery, and libfx boundaries, model-checks request recovery, the empty-reply nudge, the malformed tool call feedback, the recovery after a reply cut off at its output limit, and the compaction row's number, runs the ReleaseSafe unit tests, runs the E2E files in twelve weighted shards, and qualifies the SDK packages. The unit tests, the checks and model checks that need no fx binary, which run in four jobs of their own, and the model drivers that walk the built fx all run as parallel jobs, and `Build & Test` requires every one of them. A failed E2E file is retried once. A file that passes only on retry gets a warning annotation; investigate it as a possible race. `Build & Test` fails when any SDK job fails.
* `.github/workflows/binary-size.yml` builds the Linux release targets on their native runners, reports the size change, and smoke-tests each binary. The macOS targets are measured after the merge, on each push to `main`. See **Binary Size Observability**.
* `.github/workflows/bench.yml` enforces the startup latency budget. See **Benchmarks** in `docs/agents/testing.md`.

Linux jobs install Zig through `.github/actions/setup-zig`, which restores the Zig cache that runs on `main` save with `.github/actions/save-zig-cache`. Pull requests never save a Zig cache through these actions, so they cannot push `main`'s entries out of the repository's cache quota. The dev release and libfx publish builds use the same actions. The PGSO workflows, through `.github/actions/setup-pgso`, and the stable release's and release dry run's macOS Intel builds install Zig with no cache, so no cache from an earlier run reaches a release binary.

macOS runs only when `scripts/detect-macos-need.sh` finds a change that can behave differently there, such as a change to a Zig file's macOS, BSD, or Linux code (`scripts/zig_platform_code.py` decides from the changed lines), `build.zig`, the macOS signing script, the native SDK addon, or a platform E2E file. If the detector cannot read the change, the `macOS arm64` check fails instead of passing. When the change does not need macOS, the check passes without starting a macOS runner. To request macOS for a same-repository pull request, add the `ci:macos` label or run `gh workflow run macos.yml --ref <branch>`. The label needs triage access, the dispatch needs write access, and `gh workflow run --ref` takes only branches in `vercel-labs/fx`. For a fork pull request, an outside contributor asks in the PR; a maintainer adds `ci:macos`, and then a push or a close and reopen starts the run. Every E2E file that branches on `process.platform` or `platform()` being `darwin` or `linux` must appear in `tests/e2e/macos-platform-tests.json`, and `tests/e2e/ci-shards.test.ts` enforces that.

The pull request macOS run covers only the platform list. `.github/workflows/macos-e2e.yml` runs every root E2E file on macos-15 for `main`'s newest commit three times a day, in the quiet hours for macOS runners, and skips a run when `main` has not changed since the last finished one. It builds fx once on Linux, runs six shards balanced by `tests/e2e/macos-shard-weights.json` with the retry rule of `tests/e2e/ci-run-files.sh`, and on a failure opens or updates the issue "Scheduled macOS E2E failed", naming the commit and the files that failed; the next passing run closes it. Run it on a branch with `gh workflow run macos-e2e.yml --ref <branch>`, which prints the issue text instead.

The durable-session model check takes about 45 minutes of TLC and driver runs, so it runs in the four `SDK durable model check` parts side by side, which `scripts/sdk-model-check.sh` defines, and a pull request runs it only when `scripts/detect-ci-need.sh` finds a change to code libfx owns: `sdk/`, `tests/tla/sdk/`, `scripts/sdk-model-check.sh`, the drivers in `tests/tla/drivers/*.mjs` and `tests/tla/drivers/sdk/`, the shared driver code in `tests/tla/drivers/lib/`, the shared TLC code in `tests/tla/lib/`, the Node-API and WebAssembly core entry points, `src/acp/`, `src/core/hosts/`, `src/core/session_manager/`, `build.zig`, `build.zig.zon`, or `.github/workflows/ci.yml`. Every push to `main` runs it, which catches a durable-session regression in shared code such as the agent loop after it merges. To run it for any other change, run `gh workflow run ci.yml --ref <branch>`. If the detector cannot read the change, `Build & Test` fails instead of passing.



The `TLA+ transcript window model` job takes about 4 minutes, so a pull request runs it only when the same detector finds a change to `src/ui/transcript/transcript_window*`, the model in `tests/tla/transcript_window/`, its drivers in `tests/tla/drivers/transcript_window/`, the driver code they share (`tests/tla/drivers/lib/` and `tests/tla/drivers/graph.mjs`), the helpers those drivers load (`tests/e2e/tmux-helpers.ts` and the `tests/e2e/fixtures/held-replies.ts` it imports, `tests/e2e/saved-sessions.ts`, and `tests/evals/eval-helpers.ts`), `build.zig`, `build.zig.zon`, or `.github/workflows/ci.yml`. It runs `tests/tla/transcript_window/check.sh --ci`, which leaves out the planted bugs and the run of a built fx along the model; run `tests/tla/transcript_window/check.sh` without `--ci` before you change the window.

The `TLA+ subagent and session-write models` and `TLA+ subagent and session-write drivers` jobs take a few minutes, so a pull request runs them only when the same detector finds a change to `src/core/subagent/`, `src/core/session/`, `src/core/agent/worker_runtime.zig`, `src/core/agent/runtime/parallel_execution.zig`, the models in `tests/tla/subagent/` and the session-write and live sessions models in `tests/tla/session/`, their drivers in `tests/tla/drivers/subagent/`, `tests/tla/drivers/session/write.test.ts`, and `tests/tla/drivers/session/live.test.ts`, the shared code in `tests/tla/lib/` and `tests/tla/drivers/lib/`, the helpers those drivers load (`tests/e2e/tmux-helpers.ts` and the `tests/e2e/fixtures/held-replies.ts` it imports, `tests/evals/eval-helpers.ts`, and `tests/e2e/saved-sessions.ts`), `build.zig`, `build.zig.zon`, or `.github/workflows/ci.yml`. They check the models' design configs and drive a built fx along them, and leave out the planted bugs and fx's old defects; run `tests/tla/subagent/check.sh` and `tests/tla/session/check.sh` with no arguments before you change that code.

The `TLA+ shell quiet notice model` job takes a few minutes, so a pull request runs it only when the same detector finds a change to `src/core/execution/quiet_notice.zig`, `src/core/execution/managed_execution.zig`, `src/tools/shell/`, the model in `tests/tla/managed_execution/`, its drivers in `tests/tla/drivers/managed_execution/`, the shared code in `tests/tla/lib/`, `tests/tla/drivers/lib/`, and `tests/tla/drivers/graph.mjs`, the helpers those drivers load (`tests/e2e/tmux-helpers.ts` and the `tests/e2e/fixtures/held-replies.ts` it imports, and `tests/evals/eval-helpers.ts`), `build.zig`, `build.zig.zon`, or `.github/workflows/ci.yml`. It checks the model's design configs, runs `walk.ts` on `quiet_notice.zig` through `lab.zig`, and runs `binary.ts` against the built fx, and leaves out the planted bugs, `--self-check` mutants, and stress driver; run `tests/tla/managed_execution/check.sh` with no arguments, `bun tests/tla/drivers/managed_execution/walk.ts --self-check`, `bun tests/tla/drivers/managed_execution/binary.ts --self-check`, and `bun tests/tla/drivers/managed_execution/stress.ts` before you change that code.

The `TLA+ ACP models and drivers` job takes about 5 minutes, so a pull request runs it only when the same detector finds a change to `src/acp/`, the models in `tests/tla/acp/`, their drivers in `tests/tla/drivers/acp/`, the code they share (`tests/tla/drivers/lib/` and `tests/tla/lib/`), the helpers they load (the fake Gateway in `tests/e2e/tmux-helpers.ts` and the `tests/e2e/fixtures/held-replies.ts` it imports, `tests/evals/eval-helpers.ts`, and the saved-session helpers in `tests/e2e/saved-sessions.ts`), `build.zig`, `build.zig.zon`, or `.github/workflows/ci.yml`. It runs `tests/tla/acp/check.sh --ci`, which checks every ACP config and runs every driver in `tests/tla/drivers/acp/` against the built fx; run each driver's `check-spec.ts`, the planted bugs, by hand when you change its model.


The custom model connection model check, `.github/workflows/tla-configured-provider.yml`, runs `tests/tla/configured_provider/check.sh` and `bun tests/tla/drivers/configured_provider/driver.ts --self-check`: TLC on every config and planted mutation, the built fx against local fake servers along the models, and the deadline module through its lab. It runs only on request, never on a push: on a pull request with the `ci:tla-configured-provider` label, or with `gh workflow run tla-configured-provider.yml --ref <branch>`. Run it when you change `src/core/config/configured_provider.zig` or the custom connection adapters in `src/gateway/`.

The mod store model check, `.github/workflows/tla-mods.yml`, runs `tests/tla/mods/check.sh` and `bun tests/tla/drivers/mods/driver.ts --self-check`: TLC on every config and planted mutation of `ModStore.tla` and `ModUse.tla`, then `mods-walk` (`lab_store.zig`) and `use-walk` (`lab_use.zig`) along each model's state graph, with a real `kill -9` for each crash, and the planted bugs each walk must catch. Every push to `main` runs it. A pull request runs it only with the `ci:tla-mods` label, and `gh workflow run tla-mods.yml --ref <branch>` runs it on any branch. Like `ci:macos`, the label needs triage access. Run it when you change `src/core/mods/store.zig`, `src/core/mods/pins.zig`, or the models in `tests/tla/mods/`. The labs build `store.zig` standalone, so `store.zig`, `pins.zig`, and `manifest.zig` import only `std`, `builtin`, and each other, and `scripts/check-mods-store-boundary.sh` enforces this on every pull request.

The macOS arm64 PGSO workflow does not run on pull requests. The release dry run runs it every night on `main`, and the stable release always runs it. To qualify a change, such as one to the PGSO pipeline in `scripts/pgso/`, run `gh workflow run pgso-macos-arm64.yml --ref <branch>`.

The Linux arm64 PGSO workflow, `.github/workflows/pgso-linux-arm64.yml`, builds and qualifies a Linux candidate on GitHub-hosted arm64 runners with the same sharded jobs as the macOS workflow. Like the macOS workflow, the release dry run runs it every night on `main`, and it does not run on pull requests; and `gh workflow run pgso-linux-arm64.yml --ref <branch>` runs it on a branch. The stable release always runs it and ships its candidate as the Linux arm64 binary. `.github/workflows/pgso-linux-x86_64.yml` does the same on a GitHub-hosted x86_64 runner, in the same nightly run, and the stable release ships its candidate as the Linux x86_64 binary.

The release dry run, `.github/workflows/release-dry-run.yml`, runs every night at 02:07 UTC on `main`'s newest commit whose CI push run passed, or on `main`'s head when no recent commit did, and on request with `gh workflow run release-dry-run.yml --ref <branch>`, which builds the branch. It runs the three PGSO workflows, Release's Linux packaging checks, the macOS arm64 release eligibility check, and an unsigned macOS Intel build, which builds on Linux as Release's does and runs on an Intel Mac. It never publishes, names no environment, so no approval holds it, and has its own concurrency group, so it never waits in or holds Release's queue. It does share GitHub's macOS runners with a release that runs in the same hours. It does not sign or notarize, since signing needs the `apple-signing` approval; the validate-only release covers that. On `main`, a run with a job that failed or did not finish in time opens or updates the issue "Nightly release dry run failed", naming the commit it built, and the next passing run closes it.

The stale-profile PGSO check, `.github/workflows/pgso-stale-linux-arm64.yml`, builds a Linux arm64 PGSO candidate from main's newest commit every two hours, and from a pull request that changes `scripts/pgso/` or `build.zig`, with the profile of the last release dry run whose Linux arm64 qualification passed. It finds a broken PGSO pipeline before the night does, and never qualifies a release. A scheduled failure opens or updates the issue "Stale-profile PGSO check failed". `.github/workflows/pgso-stale-macos-arm64.yml` runs the same check for macOS arm64 in one macos-15 job every six hours on main's newest commit, never on a pull request, and a scheduled failure opens or updates "Stale-profile PGSO check failed on macOS arm64". `scripts/pgso/README.md` says what they check.

`.github/workflows/pgso-bisect.yml` finds the first main commit that breaks the PGSO pipeline, such as the one behind a failed nightly qualification. Run it on request with `gh workflow run pgso-bisect.yml -f good_sha=<commit> -f bad_sha=<commit>`: it builds each probed commit's candidate with the stale-profile path, in rounds of parallel jobs that `scripts/pgso/nightly_bisect.py` plans, and reports the first bad commit and the pull request that merged it. `scripts/pgso/README.md` describes its modes.

Live model evals and the live ACP suite need credentials and are not deterministic, so they run only on request. Run the live ACP suite with `gh workflow run ci.yml --ref <branch> -f acp_live=true`.

A CI result is valid only when it belongs to the exact current commit and `Build & Test`, `E2E (deterministic)`, `Shellcheck`, `Startup Latency`, and `macOS arm64` all succeed. `ci.yml`, `bench.yml`, and `macos.yml`, which report those five checks, also run on the merge queue's `merge_group` event and decide what to run from the queue commit's diff against the queue's base (`scripts/ci-diff-base.sh`), not against its first parent, because a queue commit can sit on other queued pull requests; `scripts/tests/test_merge_group.py` checks that each required check keeps that trigger. Do not mark the draft PR ready or request review from a stale, partial, queued, cancelled, skipped, or failed run. If CI fails, make the smallest repair, rerun the focused local proof, push the new commit to the same draft PR, and wait for CI on the new exact commit. After CI passes, run the final ship gate and mark the PR ready only when it reports `SHIP` for that exact commit.

### Binary Size Observability

Every pull request runs `.github/workflows/binary-size.yml`, which builds the
Linux x86_64 and Linux arm64 targets and their base commit on native runners,
reports the size change, and smoke-tests the pull request binary with
`scripts/smoke-binary.sh`. Pull requests do not measure the macOS targets,
because the required macOS arm64 check waits for the same few macOS runners.
Each push to `main` measures all four release targets against the `main`
commit before it, smoke-tests them, and caches that commit's binaries, so a
pull request based on it restores its base binary instead of building it.
The macOS binaries build on Linux, which gives the same bytes as a build on
macOS, and a macOS runner of each architecture measures and smoke-tests them.
Pull requests never save that cache. When the base commit does not build, such
as on a broken `main`, the check warns and reports no delta instead of failing.

Each platform check is informational. An increase of at least 52,429 bytes
(0.050000 MiB) emits a warning and retains that platform's binaries for
investigation, but does not reject the pull request. Investigate notable
unexplained growth before changing the threshold. The full macOS arm64, Linux
arm64, and Linux x86_64 PGSO release qualifications remain authoritative for the
production ceilings (8.750 MiB for macOS arm64, 9.000 MiB for Linux arm64, and
11.500 MiB for Linux x86_64) and performance gates.

On a pull request, Binary Size also estimates each PGSO target's size, as an
early and informational warning (`scripts/pgso_size_estimate.py`). The newest
passed release dry run on `main` records, for each target, its PGSO candidate's
size and the ReleaseSafe control it came from, which is the same build Binary
Size measures. Their ratio, times the pull request's ReleaseSafe size, gives the
estimate; macOS arm64 takes its ratio against the Linux arm64 control, since
pull requests build no macOS binary. When an estimate leaves less than PGSO's
preferred headroom under the ceiling, the step adds a warning annotation. It
adds a summary line for every target and never fails the check.

### Documentation

When adding or changing user-facing behavior, update the documentation this repository owns in the same change:

1. `--help` output via command specs in `src/builtins/commands.zig`
2. `sdk/README.md` if libfx's supported public behavior or setup changes, as `sdk/AGENTS.md` describes
3. `CONTRIBUTING.md` if build steps, development setup, or collaboration rules change

The user manual at fx.sh/docs is built from a private repository. When a change makes a page wrong or incomplete, updating the manual is part of the change:

* If you are a member of the `vercel-labs` organization on GitHub, you can fetch the private repository behind fx.sh. When you can push to it, update the page there in a companion pull request and link it from this one. A page's source is `apps/marketing/app/(site)/(docs)/docs/<path>/page.mdx`, where `<path>` is the part of its URL after `fx.sh/docs/`.

* If you can't push to that repository, add a `## Docs` section to the PR description with the exact change each affected page needs, as `CONTRIBUTING.md` describes, so a maintainer can make it.

Do not move feature descriptions, option lists, or usage examples into `README.md` in place of the manual.

`README.md` is a short introduction that links to fx.sh/docs. Change it only when one of its statements becomes false, such as a command, flag, path, or link it names, or when a change adds a capability as broad as the ones in its feature list. A single new option, command, or environment variable belongs in `--help` and the manual, not in `README.md`.

Do not document intended behavior as if it already exists.

### Releasing

Releases are prepared by hand in a release PR. The maintainer controls the changelog voice and format.

#### Preparing a release

To prepare a release:

1. Run the validate-only release on current `main`, the code the release PR will build on: `gh workflow run release.yml --ref main -f validate_only=true`. It takes about as long as a release build and publishes nothing. A failure means a PGSO training, behavior, size, or performance gate failed on code that would ship. Fix it on `main` and run it again, and continue only when it passes.
2. Create a branch (e.g. `prepare-v0.3.0`)
3. Bump `pub const version` in `src/version.zig`
4. Write the changelog entry in `CHANGELOG.md` at the top, under a new `## <version>` heading, wrapped in `<!-- release:start -->` and `<!-- release:end -->` markers. Remove the markers from the previous release entry so only the new release has them.
5. Open a PR and merge to `main`

When the PR merges, CI compares the version tag to what exists in git. If the tag is missing, it builds all platform binaries, creates the git tag, and publishes a GitHub Release with the binaries attached. Only the push that changes the version starts a release. To retry a failed release after a fix, run the Release workflow on `main` by hand with `validate_only` off. The release body is extracted from the content between the `<!-- release:start -->` and `<!-- release:end -->` markers in `CHANGELOG.md`.

#### Writing the changelog

The changelog is public product copy. Describe observable user behavior, not the engineering process behind it. Use the diff, commits, and merged pull requests as research evidence only.

Public changelog entries must:

* Spell the product name `fx`. Preserve different casing only when it is part of an exact code identifier such as `FX_MODEL`.
* Open with a short bold summary of the release.
* Use only relevant sections from `### Breaking Changes`, `### New Features`, `### Improvements`, `### Bug Fixes`, and `### Security`. Omit empty sections.
* Write each bullet as one or two plain sentences on a single line. Lead with the concrete change, then say what happens now. Do not add a bold `**Label:**` prefix.
* Omit pull request numbers, issue numbers, commit hashes, contributor names, and author attribution.
* Omit internal details such as repository moves, website or marketing work, CDN layout, CI workflows, test fixtures, branch history, and implementation-only refactors. Translate relevant work into its public user outcome or leave it out.
* Avoid forcing every merged change into the notes. A change without a public user outcome does not need a bullet.

Only the current release should have markers; remove `<!-- release:start -->` and `<!-- release:end -->` from any previous entry:

```markdown
## 0.3.0

<!-- release:start -->

**`fx sessions` can now list saved sessions from every workspace.**

### New Features

- `fx sessions --all` lists saved sessions across every workspace in the profile.
<!-- release:end -->

## 0.2.5

**The active conversation now stays in view.**

### Improvements

- The active conversation stays visible in terminal scrollback.
```

Do not add a `### Contributors` section or tracker references.

Do not create version tags manually. Do not change `build.zig.zon` version (it is a placeholder).

### Repository and License

The canonical repository is `vercel-labs/fx` on GitHub. All URLs, links, and references to the repo must use `vercel-labs/fx` (not `vercel/fx`, `user/fx`, or any other org/owner). Licensed under Apache-2.0.
