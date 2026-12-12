# Windows port (branch `rb/windows`, pushed as `wip/windows-port`)

Upstream fx dropped Windows support; the old fork branch `byok` had it. This
port brings Windows back on top of the rebuilt fork, adapting byok's fixes
(d201f82a6, 9796e84e9, aba35b6a5, 8d7653db9, fc4acc986) to upstream's code.

Targets, in priority order:

1. `zig build libfx -Doptimize=ReleaseFast -Dtarget=x86_64-windows-msvc`
   (the static library infx links)
2. `zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows` (the fx exe)
3. `zig build test -Doptimize=ReleaseSafe -Dtarget=x86_64-windows` compiles

Nothing here can run Windows binaries; everything below is compiled, and
checked by reading, not by running on Windows.

## What runs on Windows, and how

| Area | POSIX | Windows |
|---|---|---|
| File permissions (`shared/file_mode.zig`) | mode bits | read-only attribute mapped to 0o400/0o600 |
| Terminal hang-up (`shared/terminal_hangup.zig`) | pty hang-up checks | a console never hangs up; only "is a console" is checked |
| Child processes (`shared/process_group.zig`) | process groups, `kill(2)`, signal forwarding | every entry packs the child's process id; a stop is `TerminateProcess`. `run` (and any `How.windows_job` start) starts the child suspended in a kill-on-close Job object (`shared/windows_process.zig`), resumes it once it is in the job, and ends the job when the run ends, so nothing the child started outlives it. No signal forwarding (Windows has no POSIX signals). |
| Unified Exec (`exec_command`) | process group | already had a Job object per command (unchanged) |
| `web_fetch` transport (`tools/web/http_fetch.zig`) | raw non-blocking socket + poll(2) | `std.Io` sockets (AFD handles, which neither poll(2) nor WSAPoll can wait on). Connect races a `select_watch` over the cancel flag and deadline (std's Windows connect takes no timeout); reads and writes are `std.Io` operations bounded to one-second chunks with `Batch.awaitConcurrent`, cancelled and retried between chunks, so cancel and deadline behave as with poll. |
| OAuth browser callbacks (`auth/browser_callback.zig`) | poll(2) on the listener and the connection | each accept and each request read races a `select_watch` over the cancel flags and its time budget (byok 9796e84e9's approach); `SO_RCVTIMEO`/`SO_SNDTIMEO` are not set there (the watch bounds the read) |
| `realpathAlloc` / `dirRealpathAlloc` / handle paths (`shared/io.zig`) | `realpath(3)`, `/proc/self/fd`, `F_GETPATH` | `std.Io.Dir.realPathFileAlloc` / `std.Io.File.realPath` (GetFinalPathNameByHandle) |
| `HOME` | `HOME` | `getenv("HOME")` falls back to `USERPROFILE` (as byok) |
| Environment for libfx (`setLibcEnviron`) | libc `environ` | `getenv` uses the CRT's `getenv`; a full copy reads the wide environment block (`Environ.createMap(.global)`), never the CRT's ANSI `_environ` |
| Append opens (`openRegularFileForAppend`, debug trace) | `O_APPEND`, `lseek` | no `O_APPEND`: the file's position is moved to its end after open (and again under the trace lock) |
| Process id for logs and file names | `getpid()` | `GetCurrentProcessId()` (`io.currentProcessId`) |

## Stubs and no-ops, and why

Each of these has no Windows meaning, or is not reachable from libfx / the
fx exe on Windows; each fails closed or falls back to an existing path.

- **macOS keychain script store** (`hosts/native_keychain.zig`
  `storeScriptValueMacControlled`): returns `error.UnsupportedPlatform` on
  Windows. It drives macOS's `security` tool and kills it with signals.
- **Process tree signalling for hosted terminals** (`tools/shell/process_provider.zig`):
  `captureToken` returns `error.ProcessIdentityUnsupported` (as on any
  non-Linux/macOS target before), and `signalProcess` returns
  `error.Unsupported`. `process_tree.Tracker` is POSIX-only (signals,
  `/proc`, `proc_pidinfo`).
- **Hosted terminal backend** (`terminal/client.zig` `openBackend`): returns
  `error.OperationUnsupported`. Hosted terminals run in a pty under a POSIX
  launcher. The model-facing `exec_command` (Unified Exec) is unaffected.
- **Catalog wake pipe** (`acp/catalog_update.zig`): never opened on Windows,
  so `config_option_update` follows the existing "reader with no file" path
  (the catalog loads right after the setup reply, as for libfx's callback
  reader). `io.writeWakeByte` writes nothing on Windows.
- **ACP input watch** (`acp/input_watch.zig`): not started on Windows (a
  console or pipe read cannot be woken by a stop pipe), so a wait inside a
  request goes on as for a reader with no file; libfx's callback reader never
  had one.
- **Leftover process-group kill in `run_command`** (`execution/command_runner.zig`
  `terminateRemainingProcessGroup`): no-op on Windows, where children get no
  process group (`pgid` is null there).
