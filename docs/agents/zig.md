# Zig patterns in fx

<!-- Moved out of AGENTS.md on 2026-12-14 to keep it short; the text is upstream's, unchanged. -->

Use the `zig` skill (`.fx/skills/zig/SKILL.md`) when you write, review, or upgrade Zig code. It covers what Zig 0.17.x removed, deprecated, or changed without a compile error, including the 0.17.0 to 0.17.1 changes, and Zig ownership, error, I/O, concurrency, and testing practice. Where the skill and this file differ, this file takes precedence.

#### Memory and Errors

* Allocators are passed explicitly. Never use a global allocator.

* Prefer `ArenaAllocator` for request-scoped work that can be freed in bulk.

* When a function returns allocated memory, document who owns it (caller or callee).

* Return errors rather than panicking. `@panic` is for programmer bugs, not runtime conditions.

#### Strings and JSON

* Zig 0.17 removed the `**` operator. Fill arrays with `@splat` and build repeated comptime strings with `text_utils.repeat` from `src/core/shared/text_utils.zig`.

* For compact JSON serialization of strings, optional strings, and `std.json.Value` with default options, use `text_utils.writeJsonCompact` from `src/core/shared/text_utils.zig` instead of `std.json.Stringify.value(value, .{}, writer)`. It shares one encoder for string types instead of generating one per string shape. Use `std.json.Stringify.value` for typed structs or custom options.

* For string-keyed maps, use `collections.StringArrayMap(V)` from `src/core/shared/collections.zig` in place of `std.array_hash_map.String(V)` and `std.StringHashMapUnmanaged(V)`. It shares one string index and value-buffer growth helper across value types instead of generating a hash table per type. Hot 100k-scale, transcript-projection, or per-keystroke paths (such as `file_index.zig`, `capture_store.zig`, and `tool_group_projection.zig`), and code that cannot import it (`src/core/indexer/`, `src/core/compactor/`, `src/core/session_manager/`, and files that import only `std`), keep the standard map.

* To parse JSON into a typed value, use `parseFromSlice` or `parseFromSliceLeaky` from `src/core/shared/json_decode.zig`. They match `std.json`'s, but share one parser across types instead of generating one per type. Parse into `std.json.Value` with `std.json` itself.

* To sort, use `sort` from `src/core/shared/sort_utils.zig` in place of `std.mem.sort`. It takes the same arguments and is also stable, but shares one implementation across element types instead of generating a block sort for each. Code that cannot import it, such as `src/core/indexer/`, `src/core/session_manager/`, and files that import only `std`, keeps `std.mem.sort`.

* For JSON string escaping (writing raw JSON), use the project's `writeJsonStr` helper in `src/acp/jsonrpc.zig` rather than assuming `std.json.encodeJsonString` exists.

* Zig 0.17 uses `std.Io.File.stdin()` / `.stdout()` / `.stderr()`, not `std.io.getStdIn()`.

#### I/O ("Juicy Main")

* `main` uses `pub fn main(init: std.process.Init) !void` signature.

* All I/O goes through `std.Io`, passed explicitly or via the project's `src/core/shared/io.zig` helper (`io_mod.getIo()`).

* File operations use `std.Io.Dir` and `std.Io.File`. Most methods require an `io` parameter. Everything left in `std.fs` is deprecated: use `std.Io.Dir.path` for path manipulation and `std.Io.Dir.max_path_bytes` for path buffers.

* Environment variables: use `io_mod.getenv(key)` (returns `?[]const u8`), not `std.process.getEnvVarOwned`.

* Time: use `io_mod.milliTimestamp()`, `io_mod.nanoTimestamp()`, `io_mod.sleep(ns)`.

* File reading: use `io_mod.readFileToEnd(alloc, &file, max_bytes)`.

* Realpath: use `io_mod.realpathAlloc(alloc, path)` or `io_mod.dirRealpathAlloc(alloc, dir, sub_path)`.

* Process spawning: use `std.process.spawn(io, opts)` and `std.process.run(alloc, io, opts)`.

* Mutexes: `std.Io.Mutex`, initialized with `.init`, locked with `.lockUncancelable(io)`.

* Background work runs as a `std.Io` task (`io.concurrent` or `std.Io.Group`) that its owner awaits or cancels, never with `std.Thread.spawn` or `.detach()` (`RULES.md` R3.9). `scripts/check-thread-start-boundary.sh` enforces this in CI, with the sites that predate it listed in its rule until each moves to an owned task.

* HTTP: `std.http.Client` requires `.io = io_mod.getIo()` in its initializer.

* `ArrayList(T)` initializes with `.empty` (not `.{}`).

#### Zig 0.17 Standard Library

fx does not use declarations that Zig 0.17 deprecates or removed. They can still compile, so `Build & Test` runs `python3 .fx/skills/zig/scripts/check_deprecated.py src build.zig benchmarks tests`. It fails on a std declaration it can name, such as `std.fmt.bufPrint`, and lists a match that depends on the receiver's type, such as `.getLast()`, only with `--review`. Its rule tables are the only list, and each finding names the replacement, so run it with `--review` on the files you change. fx also has its own rules:

* Decode one UTF-8 sequence with `display_width.decodeUtf8Sequence` from `src/core/shared/display_width.zig`.

* `@hasDecl` only finds `pub` declarations, so a declaration that a duck-typed caller probes for must be `pub`.

* Divide rounding up with `@divCeil`.

#### Testing

* Zig unit tests go inside the source file they test, using `test "description" { ... }` blocks.

* Run the narrowest relevant tests while developing. The complete `zig build test` suite runs in ReleaseSafe in **CI** after the feature branch is pushed, and it must pass before the draft PR is marked ready.

* In test blocks, use `std.testing.io` for the `Io` parameter. `io_mod.getIo()` automatically returns `std.testing.io` in test builds.

* A test waits on the event the code emits, never on a sleep (R7.3). CI's `python3 -m scripts.check_test_sleeps` holds the sleeps in Zig test code, in tests and in the helpers that only tests use, to the counts in `scripts/test_sleep_baseline.json`. When you remove a sleep, or move a test file, run it with `--write`.

* A new `std.testing.fuzz` test needs an entry in `tests/fuzz/targets.json` and its saved inputs passed as its corpus, as **Fuzz a parser** in `CONTRIBUTING.md` describes. The nightly Fuzz workflow fuzzes every entry.

* Use `io_mod.dirRealpathAlloc(alloc, dir, sub_path)` to resolve paths within `std.testing.tmpDir()`.

* Back `std.testing.checkAllAllocationFailures`, hand-written `FailingAllocator` sweeps, and allocation-count comparisons with `testing_allocator.no_resize` from `src/core/shared/testing_allocator.zig`. `std.testing.allocator` may grow an allocation in place on one run and not the next, which changes the allocation sequence and makes those tests flaky.
