# AGENTS.md

Instructions for AI coding agents working in this repository: the `acking-you/fx` fork of `vercel-labs/fx`, whose default branch is `byok`. This file is the short version; each section links to the full rules.

## Rules

Read `RULES.md` before any change, and cite its IDs. It wins over this file. Do not edit it unless @fazxes asks.

Build and think from first principles. See R6.6.

## Fork scope

This fork is used as an embedded SDK (libfx and its C ABI), and two features were taken out of it:

* MCP is intentionally unsupported in this fork; do not reintroduce its configuration, transports, tools, menus, or authentication. ACP `session/new`, `session/load`, and `session/resume` accept only an empty `mcpServers`, `mcpCapabilities` are all `false`, and a mod manifest's `mcp` key is read and ignored.
* User-configurable hooks are intentionally unsupported in this fork; do not reintroduce hook files, hook settings, hook processes, the `/hooks` menu, `fx hook` verbs, or folder trust for them. `experimental.hooks` in settings is read and ignored. The internal event hooks (`src/core/hooks/`, `src/builtins/hooks/`, `src/acp/libfx_hooks.zig`, and the `hooks` build option) are not user hooks and stay.

For agent work on fx, install the fx development skills from [fazxes/fxstack](https://github.com/fazxes/fxstack): copy its skill and tool folders into your agent's skills folder (for fx, `~/.fx/skills/`), and start each task with the `factory` skill.

## Build and test

fx is written in **Zig 0.17.1**. There is no Node.js runtime and no JavaScript build step for the binary; the suites under `tests/` use Bun and are separate.

```bash
zig build                                    # Debug fx at ./zig-out/bin/fx (about 50 s from cold)
zig build --watch -fincremental              # rebuilds in under a second after each save
zig build test-fx -Dtest-filter=core.mods    # only the unit tests whose names contain the filter
zig build test-fx -Dtest-filter=core.mods --watch -fincremental
zig build test                               # every unit test (slow; CI splits it into shards)
zig fmt src/                                 # format; CI runs zig fmt --check
```

* Develop with `--watch -fincremental` and a `-Dtest-filter` for the code you change. Without `--watch`, `-fincremental` keeps nothing between runs and is slower than a plain build.
* Build and test in Debug locally: a ReleaseSafe compile takes six to eight times as long. CI runs the unit tests in ReleaseSafe.
* Run the narrowest tests for the changed path; CI runs the rest. `docs/fork-port/ci.md` says which jobs a change runs.

## Declaring Work Ready

Do not call work ready, done, or complete until you have run the binary and exercised the change on its happy path. Passing tests are necessary, not sufficient: they do not always build the full runtime, attach a TTY, or start background threads.

1. The build succeeds and the focused tests pass.
2. CI passes for the exact current commit.
3. Run `./zig-out/bin/fx` from this checkout (never an `fx` on `PATH`) and drive one real interaction through the change.
4. The process did not abort, stderr is clean, and the behavior matches what you report.

If you cannot run the binary, say so and ask the user to verify. When a user says a fix still fails, assume the fix is incomplete before suspecting their binary.

## Code style

* Format with `zig fmt`. Follow Zig naming: `camelCase` functions, `snake_case` variables, fields, and file names, `PascalCase` types.
* Keep `pub` to what other files use.
* No emojis in code, output, or docs (Unicode symbols are fine). In docs, never write `--` as a dash.
* CLI flags use kebab-case (`--no-save`), never camelCase.
* Never commit home-directory paths, team IDs, or personal slugs; `scripts/check-public-surface.sh` rejects them. Use `/Users/example/` in fixtures.
* A change to user-facing behavior updates, in the same change, the `--help` text (command specs in `src/builtins/commands.zig`), `sdk/README.md` when libfx's public behavior or setup changes, and `CONTRIBUTING.md` when build steps or collaboration rules change. Document only behavior that exists.
* Mark code that exists only in this fork with a `fork(byok)` comment, so an upstream sync can tell it apart.
* Write prose (docs, commit messages, PR text) with the `technical-writer` skill (`.fx/skills/technical-writer/SKILL.md`), and Zig with the `zig` skill (`.fx/skills/zig/SKILL.md`). This file wins where they differ.

## Modules, files, and functions

Zig compiles each artifact (the fx binary, a unit test binary, libfx) as one unit: every file it reaches is analyzed together, and the cache key covers all of them. Splitting fx into more folders, `b.addModule` modules, or static libraries does not make builds faster the way Rust crates do. Measured on fx in December 2026: eight test binaries instead of one took 2.1 times the compile time, and a typical commit changes a file that nearly every piece imports, so no piece stays cached. A Zig API also has no stable ABI between separately compiled pieces. The edit loop is fast through incremental compilation and test filters (above), not through the split.

So split code for ownership and review, not for compile speed:

* **One owner, one folder, one front door.** A new module gets its own folder and a front door file of the same name (R1.7). Outside code imports only the front door, and the folder imports only what its boundary allows. A module that owns state or a decision gets a `scripts/check-<name>-boundary.sh` rule (`scripts/check_boundaries.py` holds the rules), which CI runs.
* **Decisions are pure.** Retry, wait, recovery, and similar decisions live in a module with no I/O, no clock, and no allocation that returns a plan (R1.5), so they test in microseconds.
* **Files stay focused.** Split a file along an ownership line when it mixes two owners, and consider it when it passes about 1,500 lines. Large test sets may live in a sibling `*_tests.zig`.
* **Functions do one thing.** Keep one level of abstraction per function. Extract a named helper when a function passes about 60 lines, nests more than three levels, or needs a comment to separate its steps.
* **No new import cycles between folders.** The largest cycle today (core/agent, session, tooling, runner, subagent, auth: about 256 files) should only shrink.
* **One definition per rule.** Each rule, list, or limit is defined once and read from there (R1.8). Code that only looks alike may stay separate; do not merge it across a module boundary.

## Architecture

* `src/main.zig` is the composition root: it wires, and holds no feature logic.
* `src/core/` owns contracts, runtimes, config, sessions, permissions, and skills. `src/core/compactor/`, `indexer/`, `recovery/`, `quiesce/`, `continuation/`, `child_env/`, `agents/`, `shortcuts/`, `regex/`, and `images/image_fit/` are modules with front doors and boundary checks.
* `src/tools/` holds built-in tool implementations; contracts and dispatch live in `src/core/tooling/`, and default tool specs in `src/core/tooling/tool_specs.zig` or `src/builtins/tools.zig`.
* `src/ui/` draws and reads input; `src/gateway/` talks to providers. Neither owns product state (R1.3).
* `src/acp/` is the ACP JSON-RPC server, and reaches a session's store only through `src/core/session/session_sink.zig`.
* Every request, child process, thread, tmux command, and session log write goes through its one door in `src/core/shared/` or its owner.
* `src/wasm_core_main.zig`, `src/wasm_term_main.zig`, `src/napi_core_main.zig`, and `src/c_api_main.zig` are the libfx entry points: read `sdk/AGENTS.md` first. fx-core.wasm and the Node addon never import `src/ui/` or `src/core/app/` (`scripts/check-libfx-boundary.sh`).

`docs/agents/architecture.md` has each module's full rule, its front door, and its check, plus the checklists for adding a feature or a command.

## More rules by topic

* Configuration precedence, state under `~/.fx/`, and permissions: `docs/agents/config-and-permissions.md`. Every sensitive tool goes through `src/core/permissions/permissions.zig`.
* Zig memory, errors, strings, JSON, I/O, and 0.17 standard library rules: `docs/agents/zig.md`. In short: pass allocators explicitly, return errors instead of panicking, do all I/O through `std.Io` (`io_mod`), and run background work as an owned `std.Io` task, never a detached thread (R3.9).
* Unit tests live in the file they test. A test waits on the event the code emits, never on a sleep (R7.3); `scripts/test_sleep_baseline.json` holds the remaining sleeps. Bun E2E and eval suites, TLA+ models, render bug repros, and benchmarks: `docs/agents/testing.md` and `tests/AGENTS.md`.

## CI and releases

* CI (`.github/workflows/ci.yml`) runs on every push to a branch other than `byok` and `main`, and on pull requests. It runs only the jobs the change needs; `docs/fork-port/ci.md` explains the rules and how to run everything.
* A push to `byok` whose `src/version.zig` names a version with no tag releases that version: `release.yml` runs the full CI suite, builds every platform, tags the commit, and publishes a GitHub Release from the `CHANGELOG.md` entry between `<!-- release:start -->` and `<!-- release:end -->`. Only the newest entry keeps the markers.
* The changelog is product copy: describe what users see, not how it was built. No PR numbers, hashes, or names. Do not create tags by hand or change the version in `build.zig.zon`.
* Upstream's own PR labels, CI, manual, and release process are in `docs/agents/upstream-process.md`, for reference when syncing.
* R6.2's release ceilings are upstream's PGSO size ceilings, in `docs/agents/upstream-process.md` (Binary Size Observability). The fork's release builds plain ReleaseSafe and does not measure them; keep binary growth to what a change needs.

## What Not To Do

* Do not add hidden product state that only exists in the live shell

* Do not add a second execution path for the same feature without a clear reason

* Do not commit generated state from `.fx/`, `.zig-cache/`, or `zig-out/`

* Do not add dependencies outside the Zig standard library without discussion
