# CodeMode: call any tool from bash (design)

fork(byok). Status: stages 1 to 4 built on `feat/code-mode` (2026-12-15); `HANDOFF.md` says
what each stage added and what is left.

## The ask

The owner wants a bash-first CodeMode, on by default: from a command that `exec_command`
runs, the model can call every built-in tool of the session, and every custom tool a libfx
host registers (infx's host tools), and the result goes to the command's standard output.
MCP stays removed: fx is a library, and an MCP server is one custom tool away.

Why bash and not a JS/TS sandbox: models write bash well, the shell is already there, and it
composes with pipes, `jq`, loops, files and git. Upstream reached the same conclusion for its
`fx mcp call` ("code mode for bash"; `tests/tla/mcp_call/design/GOAL.md` in vercel-labs/fx
lists a JS/TS sandbox as a non-goal).

What it buys:

* A large result goes to a file or a pipe instead of into the model's context. A direct call's
  result is cut to 64 KiB and anything over 16 KiB becomes a 4 KiB preview plus a
  `read_tool_result` handle (`tool_result_limits.zig`, `session/result_store.zig`). Through
  bash the command gets the whole result, and the model sees only what the command prints.
  `exec_command`'s own result is at most the 16 KiB inline size and is never replaced by
  the 4 KiB preview: it starts with the command's state, and long output keeps its start
  and end around a marker that counts the bytes left out.
* Loops and fan-out in one turn: `for f in $(rg -l TODO); do fxtool read_file ...; done`.
* Composition with host tools: an infx host tool's output can be filtered with `jq` before the
  model sees it.

## What the model sees

One command on `PATH` inside every `exec_command` process, `fxtool`:

```
fxtool list                      # the tools this agent may call, one line each
fxtool help read_file            # description and JSON schema of one tool
fxtool read_file '{"path":"src/main.zig"}'
fxtool web_fetch - < args.json   # arguments from standard input
fxtool info                      # session, agent, limits, protocol version
```

* Standard output carries only the tool's result text, whole, up to 16 MiB. A larger result
  is refused as `too_large` and none of it is printed, so a redirect never holds a cut result
  (unless stdout itself fails, as on a full disk, which exits 1).
* Standard error carries errors and, when standard output is not a terminal, one line that
  describes the result's size and JSON shape (upstream's `shapeSummary`), so the model can
  filter a file without reading it first.
* Exit codes (upstream's table): 0 ok, 1 failed or connection lost, 2 usage, 3 no session to
  reach (outside fx, the command already ended, another protocol version), 4 busy (nothing
  ran), 5 denied (nothing ran: a permission denial, or the tool's own check refused the call), 6 the tool returned an error, 7 result too large.
* In an `exec_command` command without a tty, standard input is the null device
  (`exec-tools.md` §1.2). `fxtool TOOL -` with nothing piped to it reads empty arguments
  there and fails at once with exit 2.

The model is told in the last paragraph of the tool guidance, after the default-shell and
bash-first sentences (`tool_projection.codeModeGuidance`). It says that `fxtool` exists only
inside an `exec_command` command, how a call is written, when to use it in place of a direct
call, that approval is as for a direct call, and that relative paths resolve against the
workspace root. `fxtool --help` has the rest: `list`, `search`, `help`, and the exit codes.
The paragraph has three variants:

* Bash or Zsh default shell, and the host has tools a command may run again without asking
  anyone (the same tools as the hints below): it names them as the tools `fxtool` suits, says
  not to call them directly when a result may be large, when only part of it is needed, or
  when one tool runs for many inputs, and shows a `jq` filter and a `for` loop that call real
  tools. The loop fills the tool's first required argument of type string
  (`tool_bridge_agent.loopKey`), or the placeholder `KEY` when no named tool has one.
* Bash or Zsh, and no such tools (`fx ask`, the TUI, a subagent, a host without them): a
  compact text with an `rg` filter and a loop, which points to the shell's own commands for
  workspace files.
* cmd.exe or PowerShell: no shell idioms. The host's tools are named when there are any.

Naming the tools is what made a model use `fxtool` from its first step. Measured on eight
host tool tasks with the hints present: a generic text cut model requests by 45 to 55
percent, and the text that names the tools cut them by 85 percent, with every answer correct.

The paragraph stays within 1,200 bytes (`code_mode_guidance_max_bytes`). It names at most 8
tools and counts the rest ("and 3 more"), names fewer when long names would pass the limit,
and uses the variant without names when not even one fits. A tool named like one of fxtool's
verbs is written as `fxtool call NAME`.

Name: `fxtool`, not `fx`. A libfx host such as infx has no `fx` binary, and an `fx` shim on
`PATH` would shadow a user's real fx CLI inside commands.

## Just-in-time hints

The model reads the standing guidance once, at the top of its context, and can still make
dozens of direct calls where one command would do. So fx repeats the command on the result
where it pays (`agent/runtime/code_mode_hint.zig`). A hint is one paragraph that starts with
`Code mode:`, added after a blank line to the result text the model receives:

* A result too large to read whole. A direct call returned a stored preview or a cut result,
  or the host's result was refused as over the limit (`Host tool result exceeded the configured
  limit`). The hint gives `fxtool NAME '<same JSON arguments>' | jq '<filter>'`, or a pipe to
  `rg`, `wc` or `head`. A failed call gets it only for the over-limit refusal: a stored
  failure's preview is an error to read, not a result to filter.
* A third step of direct calls. The model called one tool directly in three steps of a turn.
  The first result of that tool in the third step gives
  `for x in A B C; do fxtool NAME "{\"KEY\":\"$x\"}"; done`, once for each tool in a turn.
  Calls in one step count once. Failed calls and image results do not count. A turn counts
  the steps of the first 16 hintable tools only.

Both say to run the command inside an `exec_command` call and that `fxtool` exists only there.
Without those words a model tried `fxtool` in its provider's own shell, where it does not
exist.

Which results carry a hint:

* Only a host tool's, and only when a command may run the tool again without asking anyone:
  the host declared it idempotent, and its direct call needs no approval
  (`tool_bridge_agent.rerunnableHostTools`). An infx host declares both with `read_only: true`.
  The whole-result hint runs the tool a second time, which is why the declaration is required
  (R3.3). A built-in tool's result never carries one.
* Only where the model was told about `fxtool` (the switch is on and it gets `exec_command`)
  and the host's default shell is Bash or Zsh, whose quoting and loop the hints write
  (`EffectiveToolProjection.code_mode_idioms`). With a `cmd.exe` or PowerShell default shell
  there are no hints.
* Only in a session with host tools, which today is an ACP session of a libfx or infx host
  (`acp/prompt.zig`). `codeModeTools` lists them before the tool guidance is built, so the
  guidance names the same tools, and `codeModeHintTools` keeps them for the turn when the
  projection sets `code_mode_idioms`. A subagent's turn, `fx ask` and the TUI get none, and
  run no hint code.

fx writes the tool's name into the command and nothing else. The arguments stay a placeholder:
the model holds them in the call above the result, and fx puts no text it did not write into a
command (R4.4). A host tool's name is `[A-Za-z0-9_-]{1,128}`, so it needs no quoting, and a
hint is at most 512 bytes (`hint_max_bytes`). A tool named like one of fxtool's verbs is written
as `fxtool call NAME`.

A hint is fx's words to the model, not part of the tool's result. The row a person sees shows
the result without it, and the result store keeps the result without it. The turn keeps the
text the model received, so later requests of the session send the same bytes. A session opened
again from its saved log rebuilds a stored result from the result store, without the hint.
libfx's `tool.result` observation carries the text as the model received it.

The words of both hints are two constants at the top of `code_mode_hint.zig`, apart from the
rules that decide when a hint is given, so they can be tuned after a run against a real model.

Known limits: `jq` may be missing on a host; in ask mode the hinted command asks a person, as
any `exec_command` call does.

A loop does not fill its result with summary lines. `fxtool` prints the shape summary of a
result on standard error when its standard output is not a terminal, which tells a model what
a redirected or piped call wrote. The bridge counts the results it gave each command
(`Registration.answered_calls`) and asks the client for the summary of the first three only
(`bridge.summarized_calls`, the reply header's `summary` key: absent, `"last"`, or `"none"`).
The third line is followed by `fxtool: later calls of this command print no summary.`, and
later calls print nothing after their result. Before this, a loop of 300 calls with its
output redirected filled the whole 16 KiB result with about 300 identical lines. A client
from before the key prints every summary; errors still go to standard error for every call.

## Which tools

Every tool in the calling agent's active tool set (`tool_call_presentation.activeToolSet`
in ACP, the app's set in the TUI), native and host, including tools that bash-first mode hides
from the model (`glob_files`, `grep_files`), except those that make no sense from a command:

| Excluded | Why |
|---|---|
| `exec_command`, `write_stdin` | the command already is a shell; recursion |
| `toolbox` | model-side indirection; `fxtool list`/`help` replace it |
| `read_tool_result` | reads handles of the model's own context |
| `subagent`, `ask_user_question` | need the turn's UI and transcript; later stage if wanted |
| `vision` | returns an image, which has no text form for stdout |
| provider tools (such as `exa_search`) | run by the model's provider, not by fx |

The set is defined once (`code_mode` front door, `callable(tool)`), read by `list`, `help` and
the call path.

## Permissions: no way around them

A bridge call gets exactly the check a direct call by the same agent would get at that moment:

* The bridge asks `tool_admission.requestPermissionOutcome` with the owning agent's
  `tool_runtime.Context` (mode, rules, grants, session grants, root user intent for auto review),
  through a variant of `tool_runtime.checkNestedCall` that keeps the outcome's
  `execution_authority`, then runs `tool_runtime.executeToolCallAuthorized` with it. There is no
  other path to a tool (upstream's law L4: `authorize` is the only way to `call`).
* A prompt pauses the command until the user answers, in the surface's usual way: TUI prompt,
  ACP `session/request_permission` (so libfx and infx hosts answer it like any other), or a
  subagent's parent. An "always" answer is the same grant a direct call would store.
* `web_fetch` keeps the fork's rule (no review, owner's decision 2026-12-14).
* A command's call of a host tool never gets a decision from automatic review: the review sees
  only the call, not the command or the files that fed it, so a file the command read could
  steer a call such as sending mail. Where a direct call would go to review, a person is asked
  instead (`InvalidReason.command_host_call`); when no one can be asked now, the call waits for
  a turn as it would in ask mode. Built-in tools keep their review, which reads their target.
* A subagent's command acts with that subagent's identity and limits: its live authority (its
  tools and integrations, rules, approvals and permission mode), resolved when the request opens,
  as its direct call resolves it. `fxtool list` shows only what it may call.
* A mode with a read-only tool policy (`mode_registry.readOnlyPolicy`) refuses a command's call of
  a tool outside it with the mode's own words, as a direct call is refused, and `fxtool list`
  leaves those tools out. A tool the mode does not decide on (a host's) stays callable.
* When no one can answer now (a background command between turns, where the surface prompts
  only inside a turn), the request waits up to 2 minutes for a turn of its agent, then fails
  with exit 3 and a reason (upstream's `needs_turn`). Stage 3 finds which surfaces need this.
  When a turn runs and still no one can be asked (an ACP client that takes no permission
  request), the check runs again after a pause that starts at 250 ms and doubles up to 4 s (other
  requests do not cut it short); the pauses count toward the same 2 minutes, after which the call
  is denied. Each check opens the agent anew in one of two arenas that take turns, so a request
  keeps only its last two.
* A call that waited for room (16 already running) runs the check again before it runs, asking
  no one (`Opening.ask_person = false`: no prompt, and it does not hold the command's prompt
  lock), and runs with what that check allows: an agent that ended, CodeMode turned off, or a
  changed mode, rule or grant decides it as it would a new call. A check that now would ask a
  person runs the call with the earlier allow when a person allowed this very call at its prompt
  (`Authorization.allow.person_approved`), so "Allow once" is asked once; otherwise the call
  fails (nothing a person said covers it now), and nothing runs. Automatic review, which asks no
  person, runs again in that check; a review that gives no decision there counts as a check that
  would ask a person, so a call a person allowed after such a review still runs. A saved session
  deny or allow still decides a file change in that check, though no one is asked.
* ACP: a client that answers a command's question with `cancelled` once the turn is cancelled
  refuses nothing: the call asks again in a later turn (`awaitBridgePermissionDecision`). The
  same answer in a turn that still runs, and a person's Reject, refuse it, so a client that
  always answers `cancelled` is not asked again and again.

A request's memory (the copied context with the agent's credentials, the arguments, the result)
comes from an allocator that zeroes what it gives back.

Only processes holding a token in force reach the bridge: each `exec_command` gets a fresh
32-byte token in its environment, revoked when the command ends (`Manager.stopAndJoin`, which
every end path passes). Children of the command inherit it while the command runs. The socket
lives in a private folder (0700); the socket itself takes the process umask's mode, so the
folder is what keeps other users out.

## Transport

Port upstream's bridge, generalised from MCP tools to any tool:

* `src/core/tool_bridge/` (new module, front door `tool_bridge.zig`, boundary check):
  * `core.zig`: upstream's pure state machine, nearly unchanged (it is MCP-agnostic, std only):
    admission order (closed, unauthorized, version, busy), FIFO queue, 16 calls in flight, 64
    requests in all, at most one call and one reply per request, cleanup when a client, command
    or agent goes away, every dropped reply logged with its id. Unit tests come with it; the
    TLA+ model stays upstream's (the fork does not run TLC in CI, `docs/fork-port/ci.md`).
  * `wire.zig`: one JSON request line per connection, one length-framed reply.
    `{"v":1,"token":"<hex>","op":"call","tool":"read_file","arguments":{...}}`, plus `list`,
    `help`, `info`. Reply `{"v":1,"status":"ok","bytes":N}\n<N bytes>`.
  * `bridge.zig`: the socket server and each command's registration, run as owned `std.Io`
    tasks (R3.9; no detached threads), started lazily at the first `exec_command` (R2.2), stopped
    when its last command's registration ends (the next command starts it again, in a new
    folder) or with the process. Stale socket folders of dead processes are swept (upstream `sweep.zig`).
  * `capability.zig`: what an agent lends the bridge: `authorize`, `call`, `lookup` built from
    the agent's state at each request.
* Environment: `child_env.zig` owns the new names `FX_TOOL_SOCKET`, `FX_TOOL_TOKEN` and
  `FX_TOOL_BIN` (the helper's absolute path, for a shell whose startup files reset `PATH`; the
  model guidance says to run `"$FX_TOOL_BIN"` then). Names an outer fx lent are removed from
  every program fx starts, and from what a login shell's startup files leave behind.
  Unified Exec gains an environment per command (`ExecRequest.environment`, used by both the
  pipe and the pty spawn), built from the scoped environment plus `child_env.apply` plus the two
  bridge variables and the helper's folder on `PATH` (`ExecRequest.path_folder`). In a libfx
  runtime the scoped environment is the one its programs inherit: the host's, with the host's
  `HOME` and without the runtime's own home, key and base URL or any provider-prefixed name
  (`docs/fork-port/provider.md` section 2). The shared
  folder below goes first, so no project or virtual environment folder (or an empty `PATH`
  entry, which means the working folder) that holds a `fxtool` stands in for it; a bridge's own
  folder goes last, so a folder that is gone later and made again by someone else can never stand
  in for `git` or `ls` in a program a command left running. With no `PATH` at all a command gets
  `/usr/local/bin:/usr/bin:/bin` before the folder. As a side effect `exec_command`
  children get `FX_SESSION_ID`/`FX_AGENT` as `run_command` children already do.

## The `fxtool` helper

fx is also a library, so the client cannot be `fx` itself (in libfx `self_exe` is the host's
program). The client is a small separate executable:

* `src/tool_client_main.zig` runs `tool_bridge/client.zig`. `build.zig` (`attachFxtool`) builds
  it for the target of each module that gets the cold blobs (`ReleaseSmall`, single threaded,
  stripped: about 180 KB on x86_64 Linux) and embeds it as `@import("fxtool_blob").bytes`, so
  fx, `libfx_core` and the unit tests carry the same helper. `zig build fxtool` builds it alone.
  A target where the bridge does not run (WebAssembly) gets an empty blob. On Windows it links
  no C runtime (about 480 KB), so an MSVC target builds it too.
* The bridge's own folders are `fx-tool-<16 hex>` under `$TMPDIR` (or `/tmp`); each start sweeps
  the ones a killed fx left, as upstream does. Fork: on Linux and macOS they sit in this user's
  own `fx-<uid>` folder there (0700, never removed), and each start sweeps the old place too.
  Where another user holds that name, or it is open to others, a folder `fx-<uid>-<8 hex>` of
  this user's is found or made instead, so making the name first keeps no one's code mode off;
  a base where neither can be made is skipped, and when every base is, the start is tried
  again later. The base must leave room for the socket path (103 bytes on macOS), which fits
  macOS's own `$TMPDIR`. A bridge's folder
  goes when it stops, and in `/tmp` another user could then make one at the same name, so that a
  program a command left running would run their `fxtool` or send them its token; in a folder
  only this user can write, no one else can. `fxtool` also refuses to connect unless the
  socket's folder is this user's alone, opened through no link (`sock.connect`,
  `error.BridgeNotPrivate`, exit 3), so `sudo fxtool` from a command is refused too.
* ACP: a command's host tool call stops waiting for the client once its request is cancelled
  (its command or agent ended; `awaitBridgeOutboundResponse` looks every 50 ms), takes the
  request back and tells the client, so a command's end or the session's end never waits on
  an answer that only the dispatch thread could read.
* `fxtool` whose stdout reader stops reading (`fxtool list | head -1`) ends quietly with 0.
* ACP: a command's question comes down once its request goes (its command or `fxtool` ended):
  the card reads that nothing runs, and a request that went while waiting for the prompt asks
  no one. Commands' requests use at most 24 of the 32 outbound slots, so the turn's own
  questions and host tool calls keep room.
* A host tool's result reaches a command whole up to 16 MiB, past the turn's model-facing
  limit; a larger one is too large (exit 7).
* A start skips a base or cache folder whose path holds the PATH separator, goes on to the next
  base on a full or read-only disk, and stops trying shared folders after one probe failed
  (the bridge's own folder serves), so one start waits on at most two probes.
* Known limits: an unknown tool reads as denied (exit 5); on Linux a full listen queue makes
  `fxtool` wait in `connect` rather than exit 4 (busy). Where no home cache folder or
  `XDG_RUNTIME_DIR` exists, the bridge's own `fxtool` sits under `$TMPDIR/fx-<uid>`; an
  age-based `/tmp` cleaner can remove that folder after days unused, and a program an earlier
  command left running would then find another user's `fxtool` at that path if one made it.
* The bridge reads the token at the start of each request line before it parses the line, so a
  sender with no token in force (on Windows any local user can reach the loopback port) costs
  only the line it sent.
* Tokens separate users and sessions' commands from other users, not commands of the same user
  from each other: a command can read a sibling's `FX_TOOL_TOKEN` from its environment (same
  user, as `/proc/<pid>/environ`), and call tools as that command's agent. The shell already
  runs as the user, so this gains only fx's own powers (host tools, session grants).
* Further known limits: a host tool call that finds no free outbound slot exits 6, not 4; an
  ACP "rich" host result over 8 MiB exits 6, not 7, and its images are dropped; at the end of
  `fx ask`, a request queued behind an open prompt waits until that prompt is answered; a
  closed stderr turns exits 5 and 6 into 1; one command's calls waiting on its question can
  hold all 64 requests; Windows uses `TEMP` as is, so a `TEMP` other users can write lets them
  replace a stopped bridge's `fxtool` for a program still running.
* Review round 10 limits: a subagent's command can type into a shell its parent left open
  (`write_stdin` takes a session id, and the sessions belong to the user, not to one agent);
  automatic review of a command's call reads the root request as it stood when the bridge
  opened the call, not a newer message the user sent while the command ran; and the token sits
  in the command's environment, so a command that prints its environment (`env`) shows it in
  the transcript. It stops working when the command ends.
* Review round 11 limits: an agent's end that lands during a call's permission check exits 5
  (denied, "has ended"), while one that lands while the call is queued exits 3; a registration
  that fails after the bridge started (out of memory) leaves the bridge open with no command,
  as a stop that cannot start does, for the next registration to use; in ACP an "Allow for this
  session" answer is stored through whichever turn is open when the call finishes; in the TUI a
  command's question that came while a full-screen view was open is not held back from keys
  when that view closes (the key guard covers a question that appears, takes another's place
  unanswered, or is lent to the screen).
* Review round 12 limit: a command's built-in calls that go to automatic review do not count
  against the turn's review budget (a direct call past the budget asks a person); each is still
  reviewed, so this bounds cost, not what runs.
* Review round 13 changes and limits: arguments may nest 64 levels (`json_depth.max_depth`, what
  fx takes from a model), so `fxtool` refuses deeper ones with exit 2 rather than the agent
  side refusing them later with exit 5. Numbers reach the tool as written, a leading byte
  order mark is dropped, an argument that is not UTF-8 is refused, and arguments that are not
  one object say why (a key twice, cut short, not JSON, not an object). The TUI key guard is
  stricter than it must be in a few cases: every lend and every question that takes another's
  place starts it, and a command that asks again and again keeps renewing it. `fxtool TOOL -`
  run by hand with no input waits on stdin, a folder given as stdin reads as a failed read,
  and a tool's hint on stderr may hold C1 control bytes. On Windows, Git Bash (MSYS) rewrites
  arguments that look like paths (`/x`), so pass arguments on stdin (`-`) there, or set
  `MSYS2_ARG_CONV_EXCL='*'`.
* Review round 14 changes and limits: `fxtool` writes its output and summary at the end of what
  the shell already wrote to a file (`{ echo x; fxtool ...; } > f`, loops, `> f 2>&1`) and reads
  stdin from where the shell left it, as `cat` does. A hidden agent is visited when the request
  its worker waits on differs by id from the one its prompt (or main's, while lent) shows, so a
  command's next question is shown even when it arrives as the last is answered. A question
  that shows within 700 ms of one that went unanswered starts the key guard, in a later pass
  too. Still: `fxtool help` for an unknown tool exits 1 (a call exits 5); a raw request whose
  `v` is not a plain integer is answered `unauthorized`, since the token is read first; closed
  stdin reads as `ReadFailed`.
* Review round 15 changes and limits: a lent question answered on main's screen gives the lend
  back on the next pass even when the subagent has no other work, so the tree's next item
  shows; a lent question that goes unanswered starts the key guard for the next one main's
  screen shows. `fxtool` ignores SIGPIPE, so `fxtool ... | head` exits 0 for any size of
  result, and a stdout that cannot be written says that the tool ran (exit 1). Still: where
  `$TMPDIR` is a folder others can write to without the sticky bit, another user could swap
  the bridge's folder between `fxtool`'s check of it and its connect; `/tmp` and the per-user
  folders are not open to that.
* Review round 16 changes and limits: a tool that returns an image (`read_file` on a picture)
  is a tool error (exit 6) that says to call it directly, since a command cannot take the
  image; a turn's cancel no longer declines a command's question waiting on the worker, and a
  cancelled turn's own request that waited behind one asks no one; a stdout that cannot be
  written drops the "wrote N bytes" line and says the tool ran only for a call. Still: a file
  a command changes through `fxtool` is not tracked for the TUI's `/undo`, as a change by
  `sed -i` is not, so `/undo` of an earlier direct edit to that file restores the content from
  before it and drops the command's change.
* Review round 17 changes and limits: a cancelled turn's own request waiting in line behind a
  command's open question returns at once, denied, so a stop of the turn never waits on that
  question, and one made after the cancel is registered and denied at once, as a stop's is; the route cancel of a subagent's approval leaves a command's question alone;
  `fxtool search ""` and `fxtool help ""` are usage errors. Still: a relative path in a call's
  arguments resolves against the workspace root, as for a direct call, never against the
  command's current folder (the guidance and `--help` say so); exit 5 also covers a call the
  tool's own check refused before it ran (a missing file, arguments that do not fit), not only
  a permission denial; a call still running when its command's shell ends is cancelled and its
  `fxtool` reports a lost connection (exit 1, "may have run").
* Review round 18 changes and limits: `fxtool list` or `fxtool search` followed by a JSON
  object is a usage error that points to `fxtool call NAME`, since a tool named like a verb
  runs only that way, and `list`/`search` lines mark such a tool "(run with fxtool call)"; an
  empty `list` or `search` says "no tool matches" on stderr; the summary line starts on a line
  of its own when the result does not end in a newline (round 19: only when stdout and
  stderr are one file), so a shared stdout and stderr pipe
  does not glue them. Still: `search` matches description substrings, so a short word such as
  "a" matches most tools; a subagent's commands in `fx ask` get no `fxtool` (only the TUI lends
  a subagent its tools); a parent sees a busy subagent's command question as "waiting for an
  approval" it cannot answer from its own route.
* Review round 19 changes: arguments shaped like a call's (a JSON object, with or without a
  byte order mark, or `-` for stdin) after `list`, `search`, `info`, `-h` or `--help`, and a
  JSON object after `help`, are a usage error pointing to `fxtool call NAME`; the summary's
  leading newline is written only when stdout and stderr are one file; "1 line".
* Review round 20 (no medium or high) changes and limits: ACP `initialize` advertises
  `codeMode` only where `fx/toolMode/set` can turn it on; `fxtool call '<json>'` or
  `fxtool call -` with no tool name is a usage error pointing to `fxtool call call`. Still: the
  bridge stops when its last command ends and starts again for the next, sweeping the shared
  base each time (on Windows it also writes `fxtool.exe` anew); in a process with two libfx
  runtimes, the first one's destroy marks the bridge's owner ended, so after both are destroyed
  the bridge may keep listening until the process exits; `exec_command` puts all of stderr
  after stdout, so several calls' summary lines come together at the end, in call order.
* `scripts/check-tool-bridge-boundary.sh` keeps `src/core/tool_bridge` behind its front door and
  limits what it imports, so the helper stays small.
* On Linux and macOS fx keeps one helper per user and fx build, `fx-tool-bin-<16 hex of the
  helper's SHA-256>/fxtool`, in the user's cache folder (`$XDG_CACHE_HOME/fx`, else
  `~/.cache/fx`, or `~/Library/Caches/fx` on macOS) or else in `$XDG_RUNTIME_DIR`: folders only
  this user can write, unlike a shared `/tmp`, where another user could make the folder first or
  make it again after a cleaner removed it. `~` is the home a command has (`io.childGetenv`):
  in a libfx runtime the host user's, not the runtime's `home`, because the bridge is one per
  process and user, so every runtime in the process and the fx CLI share the folder and it does
  not go away with one runtime's state folder. Every command's `PATH` names the same folder, and a
  program a command leaves running keeps a `PATH` entry that stays. A process writes and checks it
  once: the root is taken as no link names it, and every folder from `/` down to it must be a
  folder owned by root or this user that no one else may write, unless it is sticky (as `/tmp`)
  and the folder below it is this user's (`sweep.trustedAncestry`); the root, the folder and the
  file must be this user's with no group or other rights, opened through no link, and hold this
  build's bytes, or fx writes the file again under a new name and renames it in place. The
  folder comes first on commands' `PATH`, so it must hold nothing but `fxtool` (and what fx
  writes there: its `.used` marker, a `fxtool.<hex>.new` an interrupted write left); a folder
  holding anything else is not used. Every start checks this and the bytes again. The cache
  folder is used only when the nearest existing folder at or above it is this user's, so a run as
  another user that keeps the environment (`sudo -E`) makes nothing in this user's home. An
  old build's folder that no fx has started from in 30 days goes at a start (each start moves its
  own folder's time to now, so a long-running fx keeps it; a write cut short is cleaned up then
  too); a command that build's fx left running then loses `fxtool`, and
  that fx's next start writes it again. Where neither root serves (no home, a `noexec` home), and
  on Windows (no owner check there), each bridge writes its own `<bridge folder>/bin/fxtool`
  after the socket listens, removed when it stops (or by the next sweep after a kill); after
  such a failure starts try the shared folder again after 10 minutes.
* fx runs `fxtool --help` once per process for the shared folder, and once per base for a
  bridge's own folder (10 s at most): on a temporary folder mounted `noexec`
  it tries `$XDG_RUNTIME_DIR`, then `/tmp`; when no folder runs it, code mode is unavailable for
  the process and nothing is lent. Only a refusal to run the file counts as that; a probe that
  starts but exits non-zero or is killed counts as a passing failure. A start that
  fails for a passing reason (a probe that timed out, no Winsock, no room for a socket) is not
  tried again for 60 s, doubling with each failure in a row up to 30 minutes; commands meanwhile
  get no `fxtool`, while the setting and the model's guidance stay as they are, and `/code-mode
  on` says that fxtool could not start lately. Mach-O output from the Zig linker is ad-hoc signed, so it runs on arm64
  macOS.
* The napi and wasm surfaces have no Unified Exec, so they embed nothing.

## Platforms

Linux, macOS and Windows (x86_64 and aarch64). With a sandbox policy loaded `exec_command` is
not offered, so CodeMode does not apply either. `src/core/tool_bridge/sock.zig` holds what
differs:

| | Linux, macOS | Windows |
|---|---|---|
| Listener | Unix socket `s` in the private folder | TCP on `127.0.0.1`, a port the system picks, `SO_EXCLUSIVEADDRUSE`; `s` is a file holding `127.0.0.1:PORT` |
| What `FX_TOOL_SOCKET` names | the socket | that file (so the live file beside it, the sweep and `fxtool` work the same) |
| Server waits | `poll(2)` on the sockets and a wake pipe | `WSAPoll` on Winsock sockets and a wake that is a connected loopback socket pair. Winsock is loaded at run time (as `windows_clipboard.zig` loads user32), so libfx links nothing new; std's own Windows sockets are AFD handles that `WSAPoll` cannot wait on |
| Handles a command inherits | none (close-on-exec) | none (`WSA_FLAG_NO_HANDLE_INHERIT`, and accepted sockets marked so) |
| Client (`fxtool`) | `connect(2)` to the socket | reads the file, refuses any host but `127.0.0.1`, connects through `std.Io.net` |
| Base folders | `$TMPDIR` (or `/tmp`), `$XDG_RUNTIME_DIR`, `/tmp` | `%TEMP%`, then `%TMP%` |
| Helper | the shared `fx-tool-bin-<hash>/fxtool` in the user's cache folder, mode 0700 | `bin\fxtool.exe` in the bridge's folder, found on `PATH` by Git Bash (fx runs commands with Git Bash there, `docs/fork-port/windows.md`) |
| Private folder | mode 0700, owner checked by the sweep | created with a protected DACL that grants only its owner (`D:P(A;OICI;FA;;;OW)`), so a shared `TEMP` lets no one else in |

Any local program can connect to a loopback port, where only this user can reach a 0700 folder.
The 32-byte token, which only the commands fx started get, is what admits a request on both, so
a stranger's connection is refused as `unauthorized` and the bridge's 64-connection limit and its
request deadline bound what silent connections can hold. A full listen queue refuses a
connection on Windows, as on macOS, so the client tries again while the live file's lock says
fx runs.

Windows notes:

* A port outlives the fx that held it, and another user's program may take it. `fxtool` connects
  only while the live file's lock says the bridge that wrote the endpoint file still runs, so a
  stale file never sends the token to someone else's port.
* An accepted socket is marked not inheritable right after `accept`; a command started in that
  moment can hold a copy, which only delays the end of that one connection (replies are
  length-framed, so nothing is lost or mixed).
* Each admitted request holds one wake socket pair for its disconnect watch. The bridge's
  64-request limit bounds them, and a request that cannot get one runs without the watch (its
  client's leaving is then seen when the reply is written).

The Windows code is checked by cross builds here and run by the fork CI's Windows job
(`scripts/windows-ci-tests.txt` names the bridge tests and a Git Bash command that calls a tool
through `fxtool.exe`).

## On by default, and how to turn it off

One switch, `code_mode`, on unless set off. It lends the agent's tools to its commands only
where the bridge runs (Linux, macOS and Windows; not WebAssembly or the N-API kernel) and the
model gets `exec_command`. Surfaces:

* settings: `code_mode` (boolean) in the profile `settings.json`; `fx config set code_mode off`.
  An agent runs `fx config` from its shell, so it may only turn the switch off: `fx config set
  code_mode on` and `fx config unset code_mode` (absent means on) are refused, also as `--config`.
  The person turns it back on with `/code-mode on` or in `settings.json`.
* `fx ask`: follows the setting (`AskContext.code_mode`). A command's call sees none of the
  run's session grants and keeps none, so it asks even where an earlier "Allow for this session"
  covers a direct call, and that answer to a command's call covers only that call: stricter than
  a direct call, never looser.
* TUI: `/code-mode [on|off]` (no argument toggles it) for this session only; the setting
  decides where a new session starts. Every agent of the app lends its tools, subagents
  included. A command the agent left running may call a tool after the turn ended: a check
  that needs the person asks at once, with the composer idle, and the person's grant is kept
  as a direct call's would be. A chat's end (`/new`, `/clear`, a resume) ends its commands'
  calls even where the commands run on: the agent gets a new bridge id for the next chat
  (`ToolBridgeBuilds.endChat`), so an old command's call is refused as its agent's end, never
  asks in the next chat, and keeps no approval there.
* ACP: `fx/toolMode/set {"codeMode": bool}` (alone or with `mode`/`bashFirst`; the result
  carries `codeMode`), session config option `code_mode` (`true`/`false`),
  `_meta.fx.toolModes.codeMode` in `initialize` where the bridge runs. Turning it on where it
  cannot run (no bridge on this host, no native tools, the libfx minimal kernel, or no folder
  that runs `fxtool`) is refused. After `fx/toolMode/set` a client that applies config option
  updates gets the session's options again.
* libfx runtime config (`fx_runtime_create`): `code_mode` boolean; null follows the setting.

The model is told (`tool_projection.codeModeGuidance`) only when the switch is on and it
gets `exec_command`. Then `exec_command`'s own description also ends with one sentence that
is the same for every shell: a command can call the other tools, and `fxtool TOOL JSON`
prints only that tool's result, so a large result can go through a filter, or one tool can
loop over many inputs (`exec_command_code_mode_description` in `builtins/tools.zig`). The
just-in-time hints need both as well, and a Bash or Zsh default shell.

Off means: no bridge variables in commands, no `fxtool` on `PATH`, no model guidance, no
`fxtool` sentence in `exec_command`'s description, no hints, and the bridge refuses that
agent's requests at once, also those of commands started while it was on
("Code mode is off for this session now ... Nothing ran."). A question already on screen
when it goes off stays, and an allow there still runs that one call; in ACP a call that waits
for a turn learns it is off at the next turn, or exits 3 after its two-minute wait.

In the TUI a command's question is not the turn's: Esc on it refuses that call (`fxtool` exits
5) and cancels no turn. In ACP a turn's cancel does not answer a command's question for the
person: the call waits for the next turn (`needs_turn`). A command's call of a host tool acts
for the session, so a turn's cancel leaves it; the session's end takes it back.

A TUI request runs on the bridge's thread and may outlive the agent's session or profile, so
its context keeps copies of what those can replace, and none of the session's own stores:
`web_fetch` of a binary file answers without a saved copy, as a run with no saved session does.

## What shows up for the user and the host

The command's own row shows each call, because the command text names it
(`fxtool read_file '{"path":"src/main.zig"}' | wc -l`), and a call that needs the person asks
on its own prompt that names the tool and its arguments, in the TUI also between turns. A bridge
call gets no row of its own and no session log item. Upstream's `fx mcp call` works the same way,
and a row per call would repeat what the command row already says, while a loop of a hundred
calls would bury the transcript. `fxtool info` tells a command whether it reaches a session.
infx sees its own host tool calls arrive through the usual `_infx/tool/call`, so its custom
tools work from bash with no infx change.

## Tests

* `core.zig`: upstream's unit tests (admission order, queue order, cleanup, at most once).
* `wire.zig`: request and reply parsing, limits, fuzz seed.
* `bridge.zig`: real sockets with a fake capability: happy path, forged token, revoked token
  after the command ended, denial, a prompt that waits, client that leaves mid-call,
  `too_large`, busy queue.
* Unified Exec: a command's environment carries the token and `PATH`; a second command gets
  another token; the token stops working when the command ends.
* Hints: `code_mode_hint.zig` (which results earn a hint, a turn's step count, the exact
  texts), `tool_bridge_agent.zig` (which host tools may carry one), `tool_batch.zig` and
  `tests/tool_flow.zig` (a turn's results with and without hints, and the row without them).
* Guidance: `tool_projection.zig` (the three variants, their exact texts, the byte limit with
  128-byte names), `tool_bridge_agent.zig` (each tool's loop key), and `acp/prompt.zig` (the
  guidance and the hints name the same tools, never one that needs approval).
* End to end: `fx ask` against the fake gateway, where the model runs
  `fxtool read_file ... | wc -c`; ACP with a permission prompt answered by the client; infx: a
  host tool called through `fxtool` from a command.

## Stages

1. This design.
2. `tool_bridge` core and wire, the `fxtool` helper, its build and embedding, unit tests.
3. Bridge server, Unified Exec environment, ACP capability (covers libfx and infx), model
   guidance, the switches; ACP and `fx ask` end to end.
4. TUI capability and `/code-mode`. (Rows per call, a session log item and a `fx doctor`
   line were dropped; see above.)
5. infx: `code_mode` builder option, docs, a host-tool-from-bash test; pin the new fx.
6. Windows (decided 2026-12-15: in this release): loopback transport, `fxtool.exe`, Git Bash.

Each stage: commit, push, note in `HANDOFF.md`. Then review rounds until one finds nothing,
then merge into `byok` with a version bump (that releases) and move infx to it.
