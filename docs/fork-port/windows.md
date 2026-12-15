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
| Console (`shared/windows_console.zig`) | termios raw mode, `poll(2)` on stdin | raw mode is console modes (no line/echo/processed input, VT input; VT output, UTF-8 code pages), restored on exit. Input is read with `ReadConsoleW` and turned into UTF-8 (surrogate pairs kept whole); a wait is `WaitForSingleObject` on the input handle, dropping console records that carry no byte (focus, mouse, key-up). Pipes fall back to `PeekNamedPipe` and plain reads. VT output is also turned on for stdout and stderr at startup, so `fx ask` and other CLI output keep their colors. |
| TUI terminal (`ui/shell_runtime.zig`) | termios, SIGWINCH + wake pipe | the console above. Resizes come from the existing polling path (`supports_resize_signal` is false), so a resize wakes the loop as an empty read. Writes never "would block", so no frame bytes are owed. |
| Terminal size (`terminal_env.zig`, `ui/terminal/terminal.zig`) | `TIOCGWINSZ` | `GetConsoleScreenBufferInfo` (the window, not the buffer), trying stdout then stderr |
| Masked key entry and yes/no prompts (`cli/cli_surface.zig`), team picker and Enter waits (`auth/login_flow.zig`), OAuth paste-back (`auth/google_oauth.zig`, `auth/grok_oauth.zig`) | termios raw mode, `poll(2)` | the console's raw mode, `readKey`, `readLine` and `waitForEnter` |
| Close and Ctrl+C (`agent/runtime/closer.zig`, `shared/console_ctrl.zig`) | SIGTERM/SIGHUP/SIGINT handlers + a wake pipe | `SetConsoleCtrlHandler`: Ctrl+C is SIGINT, Ctrl+Break SIGBREAK, closing the console window / logoff / shutdown is SIGTERM. The closer thread waits on an auto-reset event instead of a pipe. For SIGTERM the console routine does not return (Windows would end fx at once); the closer saves and exits within its budget. |
| Abnormal exit (`app/app_lifecycle.zig`, `shared/exit_signals.zig`) | re-raise the signal with its default action | restores the console and exits with `128 + signal`, since Windows has no default signal action to re-raise into. A hang-up is SIGTERM's closing of the console window, so `terminal_hung_up_exit_code` is 129 there as elsewhere. |
| Crash records (`app/crash_panic.zig`) | `rename(2)` over a temp file | the same, through `std.Io` (temp file + rename) |
| Process wait with a deadline (`shared/child_wait.zig`) | `waitpid(WNOHANG)` polling + SIGKILL | `WaitForSingleObject` on the process handle for the time left, then `TerminateProcess` |
| `fx doctor` process checks (`cli/doctor_probes.zig`) | own process group, SIGSTOP the tree, kill it | each check runs in a kill-on-close Job object (`How.windows_job`); stopping it ends the job, which ends the check and everything it started at once. Ctrl+C and friends come through `console_ctrl` and are handed back on return. |
| Local time zone (`shared/local_time.zig`) | `localtime_r` | `SystemTimeToTzSpecificLocalTime` gives the offset at that instant; Windows names zones in full, so readings show a numeric offset instead of an abbreviation |
| Clipboard (`hosts/windows_clipboard.zig`) | `pbcopy`/`wl-copy`/`xclip` | `OpenClipboard`/`SetClipboardData(CF_UNICODETEXT)` and `GetClipboardData`; user32 is loaded at run time, so libfx still links with only kernel32/ntdll/crypt32/ucrt |
| CodeMode tool bridge (`core/tool_bridge/sock.zig`) | Unix socket in a 0700 folder, `poll(2)`, wake pipe | TCP on 127.0.0.1 (Winsock loaded at run time, `WSAPoll`, `SO_EXCLUSIVEADDRUSE`, no inherited handles); the socket path is a file holding `127.0.0.1:PORT` that `fxtool.exe` reads; wakes are loopback socket pairs; folders under `%TEMP%`/`%TMP%`. Details: `docs/fork-port/code-mode.md`. |
| Host name (`io.hostName`) | `gethostname` | `COMPUTERNAME` |
| Command line and environment (`main.zig`) | `argv`/`envp` | the PEB's UTF-16 command line and environment block (as byok), so non-ASCII arguments survive |
| Login shell (`terminal/shell_resolver.zig`) | the passwd entry's shell | Git Bash's `bash.exe`, found under Program Files (and `ProgramW6432`, `ProgramFiles(x86)`), `%LOCALAPPDATA%\Programs\Git`, or next to a Git found on `PATH` (only a directory holding Git's own `git.exe` counts, so WSL's `System32\bash.exe` is never picked). Shell names match without regard to case and with `.exe`. Without Git Bash there is no login shell and shell commands fail with fx's usual missing-shell error. byok also drove cmd and PowerShell; this port does not, because upstream's shell layer now writes POSIX shell scripts (environment snapshots, bootstrap, zsh/bash preludes) that neither can run. |

## The v2 session store (`core/session_manager`)

Windows will not rename or remove a folder while any handle to it or to a
file inside it is open, keeps a lock as a byte-range lock that other handles
cannot read through, and has no mode bits. The store does this there:

| What | POSIX | Windows |
|---|---|---|
| Publish (`stage`, first turn, fork, import) | rename `.tmp/{id}` into place with the log, lock and folder open | the staged folder's handles close for the rename and open again in place (the log is synced, so its counts hold) |
| Delete (`trashSession`) | rename the session to `.trash/{id}` while holding its lock | the lock (and folder) close just before the rename; a session another open holds still answers Busy, and an open that slips in between makes the rename fail rather than move a session in use |
| Lock file PID (`writeLockPid`, `readLockPid`) | the PID at byte 0 | the PID after a space: the lock covers byte 0, which no other handle may read while it is held, so `lockStatus` and Busy answers could not name the holder |
| Read-only blobs (D49) | created `0400` | created writable, then marked read-only through their own handle (`Storage.sealReadOnly`) once they have their name; a read-only file cannot be renamed there (std's rename opens it for writing). Deletes ignore the attribute. |
| Fork blob links (D6) | `linkat` | `FileLinkInformation` on the existing file (`Storage.link`), as `CreateHardLinkW` does; std's `hardLink` is unsupported there |
| Folder sync (`syncDir`) | `fsync` the folder | nothing (NTFS journals names; a folder opened for reading cannot be flushed) |
| Fault injector (`-Dhooks`, tests only) | a duplicate handle per written file, for a later power loss to cut | the file's path, moved along with renames: a duplicate handle would keep every session folder from being renamed. A power loss that undoes a rename while the process still holds that folder open cannot undo it there, so the name stays, as if durable. |

Session store tests that skip on Windows, and why:

- `storage` "folders are 0700 and files are 0600": Windows has no mode bits
  (any writable entry reads as 0o600).
- `storage` "openRoot creates the root 0700 and refuses a symlinked root":
  mode bits, and making a symlink there needs a privilege.
- `storage` "symlinks under the root are refused": making a symlink needs a
  privilege, and an open that does not follow one opens the link itself (a
  reparse point) instead of failing.
- `storage` "a FIFO opens as Refused ...", "a Unix socket opens as Refused
  ...", "a failed open keeps its cause: EROFS ...": FIFOs, Unix sockets and
  errno values are POSIX.
- `session` "Lifecycle trace: planted bug, rename before the log sync": the
  planted rename runs while the staged folder's log is open, which Windows
  refuses, so the bug cannot happen there.

Checks narrowed on Windows: std's `stat` reports no read-only attribute
there, so the blob tests (D44, D49, `storage` "a read-only file is written
through its own handle ...") check a blob's mode only on POSIX and check on
every platform that it cannot be opened for writing. The tests make a file
read-only with `storage.setFileModeForTest` (std has no
`Dir.setFilePermissions` on Windows).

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
- **`--control-dir`** (`app/app_control_runtime.zig`): refused on Windows. It
  hands the terminal over through a Unix socket with `SCM_RIGHTS` and checks
  owner uids and modes, none of which exist there.
- **Self-relaunch** (`app/app_entry_runtime.zig` `replaceProcessDefault`):
  `error.OperationUnsupported`; Windows cannot replace a running process
  image (`std.process.can_replace` is false). Callers already treat a failed
  relaunch as "stay in this process".
- **Self-upgrade and auto-upgrade** (`upgrade/*`): off on Windows
  (`upgrade_helpers.can_upgrade`). There is no Windows release artifact to
  fetch, and a running `.exe` cannot be replaced in place.
- **rex rename/rule integration** (`rex_rename`, `rex_rule`): the gates find
  no `rex` on Windows; their kill paths use `TerminateProcess` if ever reached.
- **herdr pane reports** (`builtins/hooks/herdr.zig`): never sent on Windows.
  herdr is a POSIX terminal multiplexer reached over a Unix socket.
- **Process memory in crash and trace reports** (`app/trace_report.zig`):
  recorded as unavailable on Windows (there is no `ps`); open fd counts were
  already Linux/macOS-only.
- **Terminal suspend (Ctrl+Z) and SIGWINCH**: not on Windows; already gated by
  `supports_resize_signal`. `fx ask`'s Ctrl+C cancel was already off there
  upstream (`supports_headless_interrupt`).
- **Clipboard file copy**: stays macOS-only, as upstream.
- **HTTPS through a proxy (CONNECT tunnels)** (`shared/net_proxy.zig`): not
  on Windows, as upstream (`net_connect.tunnels_supported` is Linux/macOS
  only); a tunnel fails with `ProxyConnectFailed`. The CONNECT reply wait
  (`ByteWait.wait`) fails closed there, so the reply-head parser and its
  tests still build.

## Tests on Windows

`zig build test -Doptimize=ReleaseSafe -Dtarget=x86_64-windows` compiles every
test binary; the run step then stops only because a Linux host cannot spawn a
Windows `.exe` ("unable to spawn foreign binary"). None has been run on
Windows.

- Tests that drive pipes, ptys, fifos, signals, process groups, termios,
  `poll(2)` on sockets, POSIX fds, uids, hard links, `setenv` or `mprotect`
  return `error.SkipZigTest` on Windows
  (`if (builtin.target.os.tag == .windows) return error.SkipZigTest;`). None
  is deleted, and POSIX behaviour is unchanged. Where a test-only helper is
  the POSIX part (`gateway/client.zig` `UnpooledOpenFixture.lateConnection`,
  `tools/web/http_fetch.zig` `pipeBackedTlsBoundaryReader`), the helper
  returns `error.SkipZigTest` there, so every test that calls it skips.
  Some skips are broad (for example the coordinator tests in
  `app/app_render_runtime.zig`, whose fixtures write frames to `/dev/null`
  or a pipe); they can be narrowed once someone can run tests on Windows.
- Test HTTP servers (`shared/testing_listener.zig`) accept on Windows by
  racing a blocking accept against a watch over their stop flag
  (`select_watch`, as `auth/browser_callback.zig` does), since `poll(2)`
  cannot wait on the listener there. This needs a concurrent `std.Io`; a
  fixture on a single-threaded backend would fail with
  `ConcurrencyUnavailable` there.
- Test fixtures that reset a connection with `SO_LINGER`
  (`gateway/client.zig` `LoopbackGatewayFixture`,
  `gateway/xai_grok_models.zig` `CatalogBodyFixture`) close it plainly on
  Windows.

## Verification (2026-12-13, at the commit that adds this section)

All of these pass: `zig build`, `zig build libfx -Doptimize=ReleaseFast`,
`zig build -Dwasm-surface=core -Doptimize=ReleaseSmall`,
`zig build -Dwasm-surface=term -Doptimize=ReleaseSmall`,
`zig build -Dnapi-surface=core`, `zig build -Dtarget=aarch64-macos`,
`zig build -Dtarget=x86_64-macos`, `zig build -Dtarget=aarch64-linux`,
`zig build libfx -Doptimize=ReleaseFast -Dtarget=x86_64-windows-msvc`,
`zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows`,
`zig fmt --check src/`. `zig build test -Doptimize=ReleaseSafe
-Dtarget=x86_64-windows` compiles all 10 test binaries (its 10 failures are
"unable to spawn foreign binary"). Its compile needs most of this machine's
15 GB: run it alone, not beside another build.

The Linux `zig build test -Doptimize=ReleaseSafe` (run as root) fails every
test in the upstream baseline's list, plus these, each of which fails the
same way when run alone at 9e763041e, the commit before the Windows port, so
none comes from this branch:

- `acp.server` "ACP prompt's Token Pass wait ends as soon as session/cancel
  arrives..." and "...as soon as the client's input ends...": hang (one
  thread spins in `sched_yield`); the full run only goes on once the test
  process is killed.
- `core.app.app_session_runtime` "a resumed cancelled command row has the
  live row's command metadata, for its short form": panics on a null value.
- `acp.history_pages` "a load without history pages sends what fx sent
  before pages, line for line", `acp.prompt` "ACP unanswered approval,
  approve path, direct call, and nested toolbox keep identical session
  grants" and "B2118 T3: live_authority != null never merges main
  session.session_grants", `core.agent.runtime.tool_presentation`
  "read_tool_result rows name the earlier call whose output they read",
  `core.subagent.agent_adapter` "a yielded command that prints after its
  subagent's run returns never reaches the run's context",
  `core.tooling.tool_presentation` "a started command's row reads the call's
  own command, and a call that acts on a session names the session",
  `ui.transcript.tool_group_projection` "a toolbox open of a skill counts as
  a skill in its group's header": a shell call's row reads "shell" where the
  test expects its command.
- `core.tooling.command_policy` "command notes read a deep nest of su -c,
  sudo, and doas on a 1 MiB stack" aborts, as it does in the upstream
  baseline run.
