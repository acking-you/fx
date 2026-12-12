import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { cleanupIsolatedTestHome, runFx } from "../evals/eval-helpers";
import { contentText } from "./conditional-guidance-oracle";
import { fakeGatewayFinalText, fakeGatewaySse, fakeGatewayToolCall, startDynamicFakeGateway, startFakeGateway } from "./tmux-helpers";

// The toolbox: fx sends its built-in tools as they are, plus one `toolbox`
// tool, and lists skills and custom tools in a short menu
// instead of sending all of them. The model opens an entry, or runs a tool,
// through `toolbox`; what it opens arrives at the end of the conversation, so
// no request ever changes what an earlier request sent.

const MODEL = "openai/gpt-5";
const SKILL_BODY = "TOOLBOX_SKILL_BODY: review each changed file and cite file:line.";

// The built-in tools `fx ask --no-save` sends, in order, with toolbox in the
// place of the tools it replaces. `subagent` needs a saved session.
const NO_SAVE_TOOLS = [
  "read_file",
  "glob_files",
  "grep_files",
  "edit_file",
  "write_file",
  "shell",
  "toolbox",
  "ask_user_question",
  "web_fetch",
  "exa_search",
  "read_tool_result",
  // The gateway adds fx's vision tool for models without native image input.
  "vision",
];
const REPLACED_TOOLS = ["capability_search", "skill", "install_skill"];
// How a toolbox change note opens (src/core/tooling/toolbox.zig renderChangeNote).
const TOOLBOX_CHANGE_NOTE = "The toolbox now holds something other than the toolbox menu above lists.";

type Root = { root: string; home: string; workspace: string };

const cleanupRoots: string[] = [];
let gateway: ReturnType<typeof startFakeGateway> | null = null;

afterEach(() => {
  gateway?.stop();
  gateway = null;
  for (const dir of cleanupRoots.splice(0)) cleanupIsolatedTestHome(dir);
});

function createRoot(): Root {
  const root = realpathSync(mkdtempSync(join("/tmp", "fx-toolbox-")));
  cleanupRoots.push(root);
  const home = join(root, "home");
  const workspace = join(root, "workspace");
  mkdirSync(join(home, ".fx"), { recursive: true });
  mkdirSync(workspace, { recursive: true });
  writeFileSync(join(home, ".fx", "settings.json"), JSON.stringify({}));
  writeSkill(home, "demo-review", "Review one pull request and report problems with file:line cites.", SKILL_BODY);
  writeSkill(home, "demo-release", "Cut a release from the changelog to the public download.", "Release steps.");
  return { root, home, workspace };
}

function writeSkill(home: string, name: string, description: string, skillBody: string) {
  const dir = join(home, ".fx", "skills", name);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "SKILL.md"), `---\nname: ${name}\ndescription: ${description}\n---\n\n# ${name}\n\n${skillBody}\n`);
}

// A skill whose description is a YAML block, so its lines keep their breaks.
function writeBlockSkill(home: string, name: string, lines: string[]) {
  const dir = join(home, ".fx", "skills", name);
  mkdirSync(dir, { recursive: true });
  const block = lines.map((line) => `  ${line}`).join("\n");
  writeFileSync(join(dir, "SKILL.md"), `---\nname: ${name}\ndescription: |\n${block}\n---\n\n# ${name}\n\nBody.\n`);
}

function env(root: Root, active: ReturnType<typeof startFakeGateway>) {
  return {
    HOME: root.home,
    AI_GATEWAY_API_KEY: "fake-toolbox-key",
    VERCEL_OIDC_TOKEN: undefined,
    FX_AUTO_UPGRADE: "0",
    FX_SOUND: "0",
    FX_PERMISSION_MODE: "auto",
    FX_GATEWAY_BASE_URL: active.baseUrl,
    FX_GATEWAY_CHAT_URL: active.chatUrl,
    FX_TEST_GATEWAY_CHAT_URL: active.chatUrl,
    FX_MODEL: MODEL,
  };
}

function start(steps: unknown[]) {
  gateway = startFakeGateway(steps as never, { models: [{ id: MODEL, type: "language", tags: ["tool-use"] }] });
  return gateway;
}

type Body = { prompt: Array<Record<string, unknown>>; tools?: Array<Record<string, unknown>> };

function body(raw: string): Body {
  return JSON.parse(raw) as Body;
}

function toolNames(request: Body): string[] {
  return (request.tools ?? []).map((tool) => String(tool.name ?? tool.id));
}

// The tool name a request gives the result of call `id`. Providers match it
// against the name of the call it answers, which for a run is toolbox.
function toolResultName(request: Body, id: string): string | undefined {
  for (const message of request.prompt) {
    if (message.role !== "tool" || !Array.isArray(message.content)) continue;
    for (const part of message.content as Array<Record<string, unknown>>) {
      if (part.type === "tool-result" && part.toolCallId === id) return String(part.toolName);
    }
  }
  return undefined;
}

function systemTexts(request: Body): string[] {
  return request.prompt.filter((message) => message.role === "system").map((message) => contentText(message.content));
}

// Model requests carry tools; fx's side requests, such as the session title,
// carry none.
function modelRequests(active: ReturnType<typeof startFakeGateway>): string[] {
  return active.requests.map((request) => request.body).filter((raw) => (body(raw).tools ?? []).length > 0);
}

// Cache markers sit on the newest message on purpose and move as the
// conversation grows; everything else must stay byte-for-byte the same.
function withoutCacheMarkers(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(withoutCacheMarkers);
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value)) {
      if (key === "providerOptions") continue;
      out[key] = withoutCacheMarkers(item);
    }
    return out;
  }
  return value;
}

// Every request starts with exactly what the request before it sent: the same
// tools, and its messages as a prefix of the next request's.
function expectEveryRequestExtendsThePrevious(raws: string[]) {
  for (let i = 1; i < raws.length; i++) {
    const before = body(raws[i - 1]!);
    const after = body(raws[i]!);
    expect(JSON.stringify(after.tools)).toBe(JSON.stringify(before.tools));
    const earlier = before.prompt.map((message) => JSON.stringify(withoutCacheMarkers(message)));
    const later = after.prompt.slice(0, earlier.length).map((message) => JSON.stringify(withoutCacheMarkers(message)));
    expect(later).toEqual(earlier);
  }
}

function toolResultText(request: Body, callId: string): string {
  for (const message of request.prompt) {
    if (message.role !== "tool" || !Array.isArray(message.content)) continue;
    for (const part of message.content as Array<Record<string, unknown>>) {
      if (part.toolCallId === callId) return JSON.stringify(part.output ?? part.result ?? part);
    }
  }
  return "";
}

// The text a tool result carries, as the model reads it.
function resultValue(request: Body, callId: string): string {
  const raw = toolResultText(request, callId);
  if (!raw) return "";
  const wrapped = JSON.parse(raw) as { value?: unknown };
  return typeof wrapped.value === "string" ? wrapped.value : JSON.stringify(wrapped.value ?? "");
}

type SearchRow = { name: string; arguments?: { properties?: Record<string, unknown>; required?: string[] }; open_for_arguments?: boolean };

describe("toolbox", () => {
  test("the first request sends the built-in tools, toolbox, and a short menu instead of the skill list", async () => {
    const root = createRoot();
    const active = start([fakeGatewayFinalText("TOOLBOX_MENU_DONE")]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Say hi."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const first = body(modelRequests(active)[0]!);

    expect(toolNames(first)).toEqual(NO_SAVE_TOOLS);
    for (const replaced of REPLACED_TOOLS) expect(toolNames(first)).not.toContain(replaced);

    // The toolbox tool itself names nothing from this profile, so its
    // definition is the same in every workspace.
    const toolbox = (first.tools ?? []).find((tool) => tool.name === "toolbox")!;
    expect(JSON.stringify(toolbox)).not.toContain("demo-review");
    expect(JSON.stringify(toolbox)).not.toContain("fixture");

    const system = systemTexts(first).join("\n");
    expect(system).not.toContain("<available_skills>");
    const menu = systemTexts(first).find((text) => text.includes("demo-review"));
    expect(menu).toBeDefined();
    expect(menu).toContain("demo-review: Review one pull request and report problems with file:line cites.");
    expect(menu).toContain("demo-release: Cut a release from the changelog to the public download.");
    expect(menu).toContain("install_skill");
  }, 40_000);

  test("the toolbox menu cuts a block description after a line break without the punctuation before the cut", async () => {
    const root = createRoot();
    const x96 = "x".repeat(96);
    writeBlockSkill(root.home, "cut-comma-nl", [`${"a".repeat(98)},`, "second line without a period"]);
    writeBlockSkill(root.home, "cut-semi-nl", [`${"b".repeat(98)};`, "second line without a period"]);
    writeBlockSkill(root.home, "cut-colon-nl", [`${"c".repeat(98)}:`, "second line without a period"]);
    // Longer than the catalog's 200 characters, so the catalog cut ends the
    // description at the space after ",\n", and the menu cuts that again.
    writeBlockSkill(root.home, "cut-catalog-nl", [`${x96},`, ` ${"q".repeat(300)}`]);
    const active = start([fakeGatewayFinalText("TOOLBOX_BLOCK_MENU_DONE")]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Say hi."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const first = body(modelRequests(active)[0]!);
    const menu = systemTexts(first).find((text) => text.includes("<toolbox>")) ?? "";
    const lines = menu.split("\n");
    expect(lines).toContain(`- cut-comma-nl: ${"a".repeat(98)}…`);
    expect(lines).toContain(`- cut-semi-nl: ${"b".repeat(98)}…`);
    expect(lines).toContain(`- cut-colon-nl: ${"c".repeat(98)}…`);
    expect(lines).toContain(`- cut-catalog-nl: ${x96}...`);
  }, 40_000);

  test("the toolbox menu ends a cut word at a line break, and keeps the word when the cut falls on one", async () => {
    const root = createRoot();
    // The last whitespace before the 100-byte cut is a line break past its middle.
    writeBlockSkill(root.home, "cut-at-break", ["m".repeat(60), "n".repeat(60)]);
    // The cut falls right on a line break, after a space past its middle.
    writeBlockSkill(root.home, "cut-on-break", [`${"p".repeat(60)} ${"r".repeat(39)}`, "s".repeat(60)]);
    const active = start([fakeGatewayFinalText("TOOLBOX_BREAK_MENU_DONE")]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Say hi."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const menu = systemTexts(body(modelRequests(active)[0]!)).find((text) => text.includes("<toolbox>")) ?? "";
    const lines = menu.split("\n");
    expect(lines).toContain(`- cut-at-break: ${"m".repeat(60)}…`);
    expect(lines).toContain(`- cut-on-break: ${"p".repeat(60)} ${"r".repeat(39)}…`);
  }, 40_000);

  test("with toolbox denied, the skill catalog ends a cut description at a line break", async () => {
    const root = createRoot();
    writeFileSync(join(root.home, ".fx", "settings.json"), JSON.stringify({ permission: { toolbox: "deny" } }));
    // Over the catalog's 200 characters; the last whitespace before its cut is the line break.
    writeBlockSkill(root.home, "catalog-at-break", [`${"w".repeat(120)} ${"x".repeat(60)}`, "y".repeat(100)]);
    const active = start([fakeGatewayFinalText("TOOLBOX_DENIED_CATALOG_DONE")]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Say hi."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const system = systemTexts(body(modelRequests(active)[0]!)).join("\n");
    expect(system).toContain("<available_skills>");
    expect(system).toContain(`${"w".repeat(120)} ${"x".repeat(60)}...`);
    expect(system).not.toContain(`${"w".repeat(120)}...`);
  }, 40_000);

  test("toolbox opens a skill and returns its instructions", async () => {
    const root = createRoot();
    const active = start([
      fakeGatewayToolCall("open_skill", "toolbox", { open: "demo-review" }),
      fakeGatewayFinalText("TOOLBOX_SKILL_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Review this change."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    expect(toolResultText(body(raws[1]!), "open_skill")).toContain("TOOLBOX_SKILL_BODY");
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  test("toolbox opens a built-in tool behind it and returns its definition", async () => {
    const root = createRoot();
    const active = start([
      fakeGatewayToolCall("open_builtin", "toolbox", { open: "install_skill" }),
      fakeGatewayFinalText("TOOLBOX_BUILTIN_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Install a skill."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    const opened = toolResultText(body(raws[1]!), "open_builtin");
    // The result arrives JSON-encoded, so match words rather than quoting.
    expect(opened).toContain("install_skill");
    expect(opened).toContain("inputSchema");
    expect(opened).toContain("source");
    expect(opened).toContain("Run it with toolbox run");
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  test("control characters in a toolbox target reach fx ask's progress rows as visible text", async () => {
    const root = createRoot();
    // A window title, a bell, and a clear screen, as a model could send.
    const active = start([
      fakeGatewayToolCall("open_escape", "toolbox", { open: "probe\u001b]0;owned\u0007\u001b[2J" }),
      fakeGatewayFinalText("TOOLBOX_ESCAPE_DONE"),
    ]);
    const result = await runFx(["ask", "--auto", "--no-save", "Open it."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    expect(result.stderr).toContain("probe");
    expect(result.stderr).not.toContain("\u001b");
    expect(result.stderr).not.toContain("\u0007");
  }, 40_000);

  // A person never sees the toolbox: each row says what the call searches,
  // lists, or opens, in words they know.
  test("fx ask's progress rows name what a toolbox search or open does, never the toolbox", async () => {
    const root = createRoot();
    const active = start([
      fakeGatewayToolCall("search_all", "toolbox", { search: "review" }),
      fakeGatewayToolCall("open_skill", "toolbox", { open: "demo-review" }),
      fakeGatewayToolCall("open_skill_file", "toolbox", { open: "demo-review", resource: "SKILL.md" }),
      fakeGatewayFinalText("TOOLBOX_WORDS_DONE"),
    ]);
    const result = await runFx(["ask", "--auto", "--no-save", "Look around."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const rows = result.stderr.split("\n").filter((line) => line.trim().length > 0);
    expect(rows).toEqual([
      "Searching skills and tools for review",
      "Opening demo-review",
      "Opening demo-review",
    ]);
    expect(result.stderr.toLowerCase()).not.toContain("toolbox");
  }, 40_000);

  test("a deny rule on the real tool stops toolbox run before the tool runs", async () => {
    const root = createRoot();
    writeFileSync(
      join(root.home, ".fx", "settings.json"),
      JSON.stringify({ permission: { install_skill: "deny" } }),
    );
    const source = join(root.root, "source", "denied-skill");
    mkdirSync(source, { recursive: true });
    writeFileSync(join(source, "SKILL.md"), "---\nname: denied-skill\ndescription: never installed\n---\n\nBody.\n");
    const active = start([
      fakeGatewayToolCall("run_builtin", "toolbox", { run: "install_skill", arguments: { source: join(root.root, "source") } }),
      fakeGatewayFinalText("TOOLBOX_DENIED_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Install the skill."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    const builtin = toolResultText(body(raws[1]!), "run_builtin");
    expect(builtin).not.toContain("Installed");
    expect(existsSync(join(root.home, ".fx", "skills", "denied-skill"))).toBe(false);
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  // The gateway's depth limit doesn't count brackets inside a string, so the
  // text itself must not decode deeper than tool input may be.
  test("a toolbox run whose arguments are JSON text nested too deep is refused and fx keeps running", async () => {
    const root = createRoot();
    const deep = "{\"a\":".repeat(300) + "1" + "}".repeat(300);
    const active = start([
      fakeGatewayToolCall("run_deep", "toolbox", { run: "install_skill", arguments: deep }),
      fakeGatewayFinalText("TOOLBOX_DEEP_TEXT_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Echo."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    expect(result.stdout).toContain("TOOLBOX_DEEP_TEXT_DONE");
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    expect(toolResultText(body(raws[1]!), "run_deep")).toContain("toolbox arguments must be an object");
  }, 40_000);

  test("a deny rule on the real tool stops a toolbox run whose arguments are JSON text", async () => {
    const root = createRoot();
    writeFileSync(
      join(root.home, ".fx", "settings.json"),
      JSON.stringify({ permission: { install_skill: "deny" } }),
    );
    const source = join(root.root, "source", "denied-skill");
    mkdirSync(source, { recursive: true });
    writeFileSync(join(source, "SKILL.md"), "---\nname: denied-skill\ndescription: never installed\n---\n\nBody.\n");
    const active = start([
      fakeGatewayToolCall("run_builtin_text", "toolbox", {
        run: "install_skill",
        arguments: JSON.stringify({ source: join(root.root, "source") }),
      }),
      fakeGatewayFinalText("TOOLBOX_TEXT_DENIED_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Install the skill."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    const builtin = toolResultText(body(raws[1]!), "run_builtin_text");
    // fx reads the text, so the built-in's own rule decides its run, and the
    // run is not refused for its arguments' type.
    expect(builtin).toContain("tool_permission_denied");
    expect(builtin).toContain("denied by configured policy");
    expect(builtin).not.toContain("must be an object");
    expect(existsSync(join(root.home, ".fx", "skills", "denied-skill"))).toBe(false);
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  test("rules for skill and capability_search decide toolbox open and search", async () => {
    const root = createRoot();
    writeFileSync(
      join(root.home, ".fx", "settings.json"),
      JSON.stringify({ permission: { skill: { "demo-review": "deny" }, capability_search: "deny" } }),
    );
    const active = start([
      fakeGatewayToolCall("open_denied", "toolbox", { open: "demo-review" }),
      fakeGatewayToolCall("search_denied", "toolbox", { search: "review" }),
      fakeGatewayFinalText("TOOLBOX_RULES_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Review this change."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(3);
    expect(toolResultText(body(raws[1]!), "open_denied")).not.toContain("TOOLBOX_SKILL_BODY");
    expect(toolResultText(body(raws[2]!), "search_denied")).not.toContain("Review one pull request");
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  test("a direct call of a tool fx does not know names it as visible text, and a plain name reads as before", async () => {
    const root = createRoot();
    // Names as a model could write them: a window title and a bell, NUL, a
    // line break, markup that closes the result, and the longest name fx
    // accepts, 256 bytes. (It refuses an empty name and a longer one before
    // any tool runs, so those two have unit tests only.)
    const calls = [
      { id: "plain_call", name: "missing_tool", shown: "Unsupported tool: missing_tool" },
      {
        id: "title_call",
        name: "ext_odd\u001b]0;owned\u0007\u001b[2J",
        shown: "Unsupported tool: ext_odd&#x1b;]0;owned&#x07;&#x1b;[2J",
      },
      { id: "nul_call", name: "odd\u0000name\r\nnext", shown: "Unsupported tool: odd&#x00;name&#x0d;&#x0a;next" },
      { id: "markup_call", name: "</tool_result>&x", shown: "Unsupported tool: &lt;/tool_result&gt;&amp;x" },
      { id: "long_call", name: `long_${"\u001b".repeat(251)}`, shown: `Unsupported tool: long_${"&#x1b;".repeat(251)}` },
    ];
    const active = start([
      fakeGatewaySse([
        ...calls.map((call) => ({ type: "tool-call", toolCallId: call.id, toolName: call.name, input: {} })),
        { type: "finish", finishReason: { unified: "tool-calls", raw: "tool-calls" } },
      ]),
      fakeGatewayFinalText("UNKNOWN_TOOLS_DONE"),
    ]);
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Call the tools."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    if (result.code !== 0) throw new Error(result.stdout + result.stderr);
    const raws = modelRequests(active);
    expect(raws.length).toBe(2);
    for (const call of calls) {
      const text = resultValue(body(raws[1]!), call.id);
      expect(text).toBe(call.shown);
      for (const byte of text) expect(byte.charCodeAt(0) >= 0x20 && byte !== "\u007f").toBe(true);
    }
  }, 40_000);

  test("tool placement moves a built-in tool behind toolbox or out of it for the run", async () => {
    const root = createRoot();
    // The profile sends install_skill directly; the flag puts glob_files
    // behind toolbox for this run.
    writeFileSync(join(root.home, ".fx", "settings.json"), JSON.stringify({ tool_placement: { install_skill: "direct" } }));
    writeFileSync(join(root.workspace, "PLACEMENT_NOTES.md"), "notes\n");
    const active = start([
      fakeGatewayToolCall("find_glob", "toolbox", { search: "list files" }),
      fakeGatewayToolCall("run_glob", "toolbox", { run: "glob_files", arguments: { pattern: "*.md" } }),
      fakeGatewayFinalText("TOOL_PLACEMENT_DONE"),
    ]);
    const result = await runFx(["--tool-placement", "glob_files=toolbox", "ask", "--json", "--auto", "--no-save", "List the markdown files."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    expect(result.stdout).toContain("TOOL_PLACEMENT_DONE");

    const raws = modelRequests(active);
    expect(raws.length).toBe(3);
    const first = body(raws[0]!);
    expect(toolNames(first)).not.toContain("glob_files");
    expect(toolNames(first)).toContain("install_skill");
    const menu = systemTexts(first).find((text) => text.includes("<toolbox>")) ?? "";
    expect(menu).toContain("Tools\n- glob_files:");
    expect(menu).not.toContain("install_skill");

    // A search finds the built-in tools behind toolbox too, and doesn't say
    // it found nothing.
    const wrapped = JSON.parse(toolResultText(body(raws[1]!), "find_glob")) as { value?: string };
    const found = JSON.parse(wrapped.value ?? "{}") as { tools?: Array<{ name: string }>; counts?: { tools?: number }; state?: string };
    expect((found.tools ?? []).map((tool) => tool.name)).toContain("glob_files");
    expect(found.counts?.tools).toBe(found.tools?.length);
    expect(found.state).not.toBe("no_match");

    // The run is the agent's own glob_files call, answered under toolbox.
    expect(toolResultText(body(raws[2]!), "run_glob")).toContain("PLACEMENT_NOTES.md");
    expect(toolResultName(body(raws[2]!), "run_glob")).toBe("toolbox");
    expect(toolNames(body(raws[2]!))).toEqual(toolNames(first));
    expectEveryRequestExtendsThePrevious(raws);
  }, 40_000);

  test("fx ask never lists, finds, or opens the monitor tool, even placed behind toolbox", async () => {
    const root = createRoot();
    const active = start([
      fakeGatewayToolCall("open_monitor", "toolbox", { open: "monitor" }),
      fakeGatewayToolCall("find_monitor", "toolbox", { search: "watch command output monitor" }),
      fakeGatewayFinalText("TOOLBOX_MONITOR_DONE"),
    ]);
    // fx ask has no monitors, so default toolbox placement has no effect there.
    const result = await runFx(["ask", "--json", "--auto", "--no-save", "Watch the build."], {
      cwd: root.workspace,
      env: env(root, active),
      timeoutMs: 30_000,
    });
    expect(result.code).toBe(0);
    const raws = modelRequests(active);
    expect(raws.length).toBe(3);
    const menu = systemTexts(body(raws[0]!)).find((text) => text.includes("<toolbox>")) ?? "";
    expect(menu).toContain("- install_skill:");
    expect(menu).not.toContain("- monitor:");
    const last = body(raws.at(-1)!);
    expect(resultValue(last, "open_monitor")).not.toContain("Watch CI, PRs, logs, or deploys");
    const found = JSON.parse(resultValue(last, "find_monitor") || "{}") as { tools?: Array<{ name: string }> };
    expect((found.tools ?? []).map((tool) => tool.name)).not.toContain("monitor");
  }, 40_000);

  test("a subagent's profile limits what it runs and opens through toolbox", async () => {
    const root = createRoot();
    // The profile lists capability_search, one of the tools toolbox replaced,
    // so the child gets toolbox, but not shell and not skill.
    const profileDir = join(root.home, ".fx", "agents", "limited");
    mkdirSync(profileDir, { recursive: true });
    writeFileSync(join(profileDir, "profile.json"), JSON.stringify({
      description: "Reads files and searches the toolbox",
      tools: ["read_file", "capability_search"],
    }));
    const childTask = "TOOLBOX_CHILD_TASK";
    const marker = join(root.root, "shell-ran");
    const childBodies: string[] = [];
    const latestUser = (body: string) =>
      JSON.stringify((JSON.parse(body) as Body).prompt.filter((message) => message.role === "user").at(-1) ?? "");
    gateway = startDynamicFakeGateway((body) => {
      if (latestUser(body).includes("Subagent report")) return fakeGatewayFinalText("TOOLBOX_PARENT_DONE");
      // A model request of the child's: fx's side requests carry no tools.
      if (body.includes(childTask) && !body.includes('"toolCallId":"parent_start"') && toolNames(JSON.parse(body) as Body).length > 0) {
        childBodies.push(body);
        if (!body.includes('"toolCallId":"child_run_shell"')) {
          return fakeGatewayToolCall("child_run_shell", "toolbox", {
            run: "shell",
            arguments: { action: "run", command: `touch '${marker}'` },
          });
        }
        if (!body.includes('"toolCallId":"child_open_skill"')) {
          return fakeGatewayToolCall("child_open_skill", "toolbox", { open: "demo-review" });
        }
        return fakeGatewayFinalText("TOOLBOX_CHILD_DONE");
      }
      if (body.includes('"toolCallId":"parent_start"')) return fakeGatewayFinalText("TOOLBOX_PARENT_SENT");
      return fakeGatewayToolCall("parent_start", "subagent", {
        request: { action: "message", agent: "limited-child", profile: "limited", message: childTask },
      });
    }, { models: [{ id: MODEL, type: "language", tags: ["tool-use"] }] });
    // Subagents need a saved session, so this run saves into the test home.
    const result = await runFx(["ask", "--json", "--auto", "Start the limited child."], {
      cwd: root.workspace,
      env: env(root, gateway),
      timeoutMs: 40_000,
    });
    expect(result.code).toBe(0);
    expect(childBodies.length).toBeGreaterThanOrEqual(3);
    const childTools = toolNames(body(childBodies[0]!));
    expect(childTools).toContain("toolbox");
    expect(childTools).not.toContain("shell");
    // install_skill waits behind toolbox, and the profile doesn't allow it,
    // so the child's toolbox menu doesn't list it either.
    expect(childBodies[0]!).not.toContain("Install a skill into fx's skill storage");
    // The profile refuses it as it refuses a direct call: the call isn't
    // executed. Without that, auto mode's reviewer would see the command and
    // answer with a hold instead.
    const refused = JSON.parse(toolResultText(body(childBodies[1]!), "child_run_shell")) as { value?: string };
    expect(refused.value).toBe("Not executed");
    expect(existsSync(marker)).toBe(false);
    // Opening a skill is decided as skill, which the profile doesn't list.
    const opened = toolResultText(body(childBodies[2]!), "child_open_skill");
    expect((JSON.parse(opened) as { value?: string }).value).toBe("Not executed");
    expect(opened).not.toContain("TOOLBOX_SKILL_BODY");
  }, 60_000);

  test("a subagent whose profile lists a tool placed behind toolbox keeps toolbox and runs it there", async () => {
    const root = createRoot();
    const profileDir = join(root.home, ".fx", "agents", "finder");
    mkdirSync(profileDir, { recursive: true });
    writeFileSync(join(profileDir, "profile.json"), JSON.stringify({ description: "Finds files", tools: ["glob_files"] }));
    writeFileSync(join(root.workspace, "FINDER_NOTES.md"), "notes\n");
    const childTask = "TOOLBOX_FINDER_TASK";
    const childBodies: string[] = [];
    const latestUser = (raw: string) =>
      JSON.stringify((JSON.parse(raw) as Body).prompt.filter((message) => message.role === "user").at(-1) ?? "");
    gateway = startDynamicFakeGateway((raw) => {
      if (latestUser(raw).includes("Subagent report")) return fakeGatewayFinalText("TOOLBOX_FINDER_PARENT_DONE");
      // A model request of the child's: fx's side requests carry no tools.
      if (raw.includes(childTask) && !raw.includes('"toolCallId":"parent_start"') && toolNames(JSON.parse(raw) as Body).length > 0) {
        childBodies.push(raw);
        if (!raw.includes('"toolCallId":"child_glob"')) {
          return fakeGatewayToolCall("child_glob", "toolbox", { run: "glob_files", arguments: { pattern: "*.md" } });
        }
        return fakeGatewayFinalText("TOOLBOX_FINDER_CHILD_DONE");
      }
      if (raw.includes('"toolCallId":"parent_start"')) return fakeGatewayFinalText("TOOLBOX_FINDER_SENT");
      return fakeGatewayToolCall("parent_start", "subagent", {
        request: { action: "message", agent: "finder-child", profile: "finder", message: childTask },
      });
    }, { models: [{ id: MODEL, type: "language", tags: ["tool-use"] }] });
    const result = await runFx(["--tool-placement", "glob_files=toolbox", "ask", "--json", "--auto", "Start the finder."], {
      cwd: root.workspace,
      env: env(root, gateway),
      timeoutMs: 40_000,
    });
    expect(result.code).toBe(0);
    expect(childBodies.length).toBeGreaterThanOrEqual(2);
    // glob_files sits behind toolbox for this run, so toolbox is the child's
    // way to the one tool its profile lists.
    const childTools = toolNames(body(childBodies[0]!));
    expect(childTools).toContain("toolbox");
    expect(childTools).not.toContain("glob_files");
    expect(resultValue(body(childBodies[1]!), "child_glob")).toContain("FINDER_NOTES.md");
  }, 60_000);
});
