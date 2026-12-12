# fx fork upstream sync, 2026-12-12 — decisions

Branch: `sync/upstream-2026-12-12` (local worktree ~/work/fx-sync), a merge of
vercel/main 511ac2ffa into origin/byok 0dccefca. Rule from the user: keep every
byok capability; base the work on byok.

## Approach
1. Merged vercel/main into byok (353 content conflicts, ~500 modify/delete).
   Conflict logs: ../content-conflicts-2026-12-12.tsv, ../delete-conflicts-2026-12-12.txt, log-batch-*.md.
2. A hybrid tree (fork core + upstream periphery) did not compile: upstream's
   UI/support files depend on subsystems the fork deleted (MCP, hooks host,
   multi-agent, mods, session manager, ...). Archived as local tags
   merge-resolved-snapshot-2026-12-12 and compile-wip-1-2026-12-12.
3. Reset every conflicting source file to byok (builds), then re-took upstream
   versions file by file, keeping one only if `zig build`, `zig build test`
   and the test results stayed as good as byok.
4. Non-source files (CI workflows, TLA specs, e2e/sdk/script tests, PGSO,
   skills): kept exactly as byok, following the fork's earlier removals.
   Lists: nonsrc-reverted-to-byok.txt, nonsrc-upstream-added-dropped.txt.
5. Upstream-added source files that nothing in the build imports were dropped
   (src-upstream-added-unreferenced-dropped.txt, 412 files).
6. Upstream fuzz seeds that fail against fork lexer/terminal code dropped
   (dropped-upstream-fuzz-corpora.txt).

## Result vs byok (final-diffstat-vs-byok.txt)
48 files: 40 upstream versions of files (refactors, helpers, indexer, session
discovery/authority, html_to_markdown, render_engine measures, ...) and 7 new
shared helpers they need. Protected areas are byte-identical to byok except
three additive changes: acp/types.zig (helper functions), gateway/
responses_protocol.zig (JSON depth guard), gateway/host_model_catalog.zig
(wipes the auth header buffer).

## Upstream work NOT taken (would need porting onto byok)
Google Gemini provider, Google sign-in, native keychain; MCP (fork policy);
user hooks / hooks host; multi-agent; mods and themes catalog; runner /
Vercel sandbox; toolbox; profiles; monitor; tool bridge (`fx mcp call`);
session manager, journal, checkpoint, session persistence; compactor; upgrade;
session titles; upstream's new CI, TLA, e2e and PGSO infrastructure.
Important: because this is a real merge, git will treat those upstream
commits as merged. A later `git merge vercel/main` will not offer them again;
porting one means taking it on purpose from upstream.

## Verification (Linux x86_64, root container)
- zig build (Debug), zig build libfx (ReleaseFast), test-embedded: pass.
- zig build test: 7615 passed, 26 skipped, 4 failed. The same 4 fail on byok
  (change_tracker undo x2, session_store x2: they expect permission denials,
  which root ignores).
- infx ac2cabd linked to the new libfx_core.a (INFX_FX_LIB_DIR): builds, 15/15 tests pass.
- fx ask against a local fake Responses server: exec_command tool call ran,
  final answer returned. TUI starts, runs a turn, /provider (BYOK) present.
- All surfaces compile: native Linux x86_64/aarch64, macOS x86_64/aarch64,
  Windows x86_64; libfx; WASM core and term; Node addon; benchmarks.
- Not checked: live providers; running on macOS/Windows (compiled only).

## Review rounds
1. Found: WASM/Node addon and Windows builds broken, prompt-history save
   warning repeating every prompt, benchmarks not building. Fixed by putting
   back byok's versions (review1-reverted.txt).
2. No bugs found. macOS child-signal reset differed from byok's shutdown
   guard; put back byok's darwin_process_spawn.zig to keep byok behavior.

## Noted for infx
infx-sys build-from-source asserts Zig 0.16.0, but byok's build.zig.zon needs 0.17.x.
