// fx doctor through the built binary: each check against a local stand-in
// that works, fails, or hangs on purpose.
import { afterEach, describe, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, utimesSync, writeFileSync } from "node:fs";
import { writeChatGptLogin, writeGrokLogin } from "./usage-fakes";
import { createConfiguredProviderFixture } from "./fixtures/chat-completions";
import { endPending, untilStopped } from "./fixtures/held-replies";
import { join } from "node:path";
import { cleanupIsolatedTestHome, FX_BIN } from "../evals/eval-helpers";
import { answeredToolRun, TmuxSession, tmuxAvailable } from "./tmux-helpers";
import { bunSpawnFx } from "./fx-spawn";

const MODEL = "fake/doctor-model";
const TIMEOUT = 40_000;

const cleanups: Array<() => void> = [];
afterEach(() => {
  while (cleanups.length) cleanups.pop()!();
});

type Root = { root: string; home: string; workspace: string; bin: string };

function makeRoot(): Root {
  // Keep the root under /tmp so Unix socket paths stay within macOS's 103-byte address limit.
  const root = realpathSync(mkdtempSync(join("/tmp", "fx-doctor-")));
  cleanups.push(() => cleanupIsolatedTestHome(root));
  const home = join(root, "home");
  const workspace = join(root, "workspace");
  const bin = join(root, "bin");
  for (const dir of [join(home, ".fx"), workspace, bin]) mkdirSync(dir, { recursive: true, mode: 0o700 });
  return { root, home, workspace, bin };
}

/** A server whose stop at the end of the test also ends each reply still held. */
function serveUntilTestEnds(fetch: (req: Request) => Response | Promise<Response>) {
  const pending = new Set<() => void>();
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    fetch: (req) => untilStopped(pending, Promise.resolve(fetch(req)), "test ended"),
  });
  cleanups.push(() => {
    server.stop(true);
    endPending(pending);
  });
  return server;
}

/** A gateway that serves the models list, with `answer` deciding each reply. */
function gateway(answer: (req: Request) => Response | Promise<Response>) {
  const server = serveUntilTestEnds((req) => {
    if (new URL(req.url).pathname !== "/coding-agent/v1/models") return new Response("not found", { status: 404 });
    return answer(req);
  });
  const base = `http://127.0.0.1:${server.port}`;
  return { FX_GATEWAY_BASE_URL: base, FX_TEST_GATEWAY_MODELS_URL: `${base}/coding-agent/v1/models` };
}

const models = (ids: string[]) => Response.json({ data: ids.map((id) => ({ id, type: "language", tags: ["tool-use"] })) });
const acceptingGateway = () => gateway(() => models([MODEL]));

/**
 * Only the parent's locale and temp folder pass through, so no credential in
 * it, such as GH_TOKEN, GITHUB_TOKEN, or AI_GATEWAY_API_KEY, reaches doctor or
 * its children. PATH is the test's own bin folder alone, so a gh or fx the
 * machine has never runs; fixtures name every other tool by its full path.
 */
const PASSED_ENV = ["TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ"];

function env(r: Root, extra: Record<string, string | undefined> = {}): Record<string, string> {
  const merged: Record<string, string | undefined> = {
    ...Object.fromEntries(PASSED_ENV.map((k) => [k, process.env[k]])),
    HOME: r.home,
    PATH: r.bin,
    FX_SOUND: "0",
    FX_DISABLE_KEYCHAIN: "1",
    FX_MODEL: MODEL,
    ...extra,
  };
  return Object.fromEntries(Object.entries(merged).filter(([, v]) => v !== undefined)) as Record<string, string>;
}

/** doctor's text report: a check line is two spaces, its mark, its name in
 * a column, and its detail; its fix, when it has one, is the next line. */
const MARK = { ok: "\u2713", warn: "!", fail: "\u2717" } as const;
const FIX = `${" ".repeat(15)}fix: `;

/** A RegExp source for the start of a check line, up to its detail. */
function rowStart(status: keyof typeof MARK, name: string): string {
  return `^  ${MARK[status]} ${name} +`;
}

/** The warn and fail lines in text output that no `fix:` line follows. */
function problemsWithoutFix(stdout: string): string[] {
  const lines = stdout.split("\n");
  return lines.filter((line, i) => /^  (!|✗) /.test(line) && !(lines[i + 1] ?? "").startsWith(FIX));
}

async function doctor(r: Root, environment: Record<string, string>, args: string[] = [], cwd = r.workspace) {
  const started = performance.now();
  const proc = bunSpawnFx(["doctor", ...args], { env: environment, cwd, stdout: "pipe", stderr: "pipe" });
  const killer = setTimeout(() => proc.kill("SIGKILL"), 30_000);
  const [stdout, stderr, code] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
    proc.exited,
  ]);
  clearTimeout(killer);
  // Every problem doctor reports comes with a fix, in text and in JSON.
  if (code === 0 || code === 1) {
    if (args.includes("--json")) {
      const unfixed = JSON.parse(stdout).checks.filter((check: any) => check.status !== "ok" && !check.fix);
      expect(unfixed).toEqual([]);
    } else {
      expect(problemsWithoutFix(stdout)).toEqual([]);
    }
  }
  return { stdout, stderr, code, ms: performance.now() - started };
}

/** Processes whose command line contains `marker`. */
function running(marker: string): string {
  const run = spawnSync("/usr/bin/pgrep", ["-f", marker], { timeout: 10_000 });
  return answeredToolRun(run, `pgrep -f ${marker}`).stdout.toString().trim();
}

/** An fx login with no team, which loads only the public model list. */
function writeTeamlessFxLogin(home: string) {
  writeFileSync(join(home, ".fx", "auth.json"), JSON.stringify({
    version: 1, issuer: "https://vercel.com", client_id: "test-client", access_token: "doctor-teamless-token",
    refresh_token: "doctor-refresh", expires_at_ms: Date.now() + 3_600_000, scope: "openid", token_type: "Bearer",
  }) + "\n", { mode: 0o600 });
}

function writeScript(path: string, body: string) {
  writeFileSync(path, `#!/bin/sh\n${body}\n`);
  chmodSync(path, 0o755);
}

/** A git repository at the workspace, with `origin` at `url` when given. */
function gitRepo(r: Root, url: string | null = "https://github.com/example/repo.git") {
  expect(spawnSync("/usr/bin/git", ["init", "-q", r.workspace]).status).toBe(0);
  if (url) expect(spawnSync("/usr/bin/git", ["-C", r.workspace, "remote", "add", "origin", url]).status).toBe(0);
}

describe("fx doctor provider", () => {
  test("a refused key fails even when the public model list loads", async () => {
    const r = makeRoot();
    const g = gateway((req) => req.headers.get("authorization") ? new Response("unauthorized", { status: 401 }) : models([MODEL]));
    const result = await doctor(r, env(r, { ...g, AI_GATEWAY_API_KEY: "doctor-refused-key" }), ["auth"]);
    expect(result.stdout).toMatch(/^  ✗ auth +/m);
    expect(result.stdout).toContain("fx login");
    expect(result.stdout).not.toContain("doctor-refused-key");
    expect(result.code).toBe(1);
  }, TIMEOUT);

  test("a gateway error, a rate limit, and an unreadable answer each say what happened", async () => {
    const cases: Array<[() => Response, number, RegExp, string]> = [
      [() => new Response("boom", { status: 500 }), 1, /^  ✗ provider +AI Gateway answered the check with an error$/m, "run fx doctor auth again later"],
      [() => new Response("slow down", { status: 429 }), 0, /^  ! provider +AI Gateway rate-limited the check/m, "run fx doctor auth again in a minute"],
      [() => new Response("not json", { status: 200, headers: { "content-type": "application/json" } }), 1, /^  ✗ provider +AI Gateway sent a model list fx cannot read$/m, "run fx doctor auth again later"],
    ];
    for (const [answer, code, line, fix] of cases) {
      const r = makeRoot();
      const result = await doctor(r, env(r, { ...gateway(answer), AI_GATEWAY_API_KEY: "doctor-key" }), ["auth"]);
      expect(result.code).toBe(code);
      expect(result.stdout).toMatch(line);
      expect(result.stdout).toContain(`${FIX}${fix}`);
      expect(result.stdout).toMatch(/^  ! auth +.*the provider did not confirm it$/m);
    }
  }, 60_000);

  test("ChatGPT and Grok logins are checked against their own model lists", async () => {
    const codexModel = (slug: string) => ({ slug, visibility: "list", supported_in_api: true, priority: 1, supported_reasoning_levels: [{ effort: "low" }], additional_speed_tiers: [], input_modalities: ["text"], context_window: 272000 });
    const grokModel = (id: string) => ({ id, model: id, api_backend: "responses", context_window: 1000000, supports_reasoning_effort: false, reasoning_efforts: [] });
    const providers = [
      { id: "codex", label: "ChatGPT", model: "gpt-5.4-mini", login: writeChatGptLogin, list: (m: string) => Response.json({ models: [codexModel(m), codexModel("gpt-5.6-luna")] }), urls: (b: string) => ({ FX_TEST_OPENAI_CODEX_MODELS_URL: `${b}/coding-agent/v1/models` }) },
      { id: "grok", label: "Grok", model: "grok-4.20", login: writeGrokLogin, list: (m: string) => Response.json({ data: [grokModel(m)] }), urls: (b: string) => ({ FX_TEST_XAI_GROK_MODELS_URL: `${b}/coding-agent/v1/models`, FX_TEST_XAI_GROK_MODALITIES_URL: `${b}/modalities` }) },
    ];
    // ChatGPT's list must carry the permission reviewer's model to load.
    for (const p of providers) {
      for (const [answer, code, line] of [
        [() => p.list(p.model), 0, new RegExp(`${rowStart("ok", "model")}${p.model}`, "m")],
        [() => p.list("some-other-model"), 1, new RegExp(`${rowStart("fail", "model")}${p.model} `, "m")],
        [() => Response.json({ error: "no" }, { status: 401 }), 1, new RegExp(`${rowStart("fail", "auth")}${p.label} refused the credential$`, "m")],
      ] as Array<[() => Response, number, RegExp]>) {
        const r = makeRoot();
        p.login(r.home);
        const base = gateway(answer).FX_GATEWAY_BASE_URL;
        const result = await doctor(r, env(r, { FX_PROVIDER: p.id, FX_MODEL: p.model, ...p.urls(base) }), ["auth"]);
        expect(result.stdout).toMatch(line);
        expect(result.stdout).not.toMatch(/^  ✗ (provider|startup) /m);
        expect(result.code).toBe(code);
      }
    }
  }, 60_000);

  test("a model the provider does not list fails", async () => {
    const r = makeRoot();
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key", FX_MODEL: "nope/missing" }), ["auth"]);
    expect(result.stdout).toMatch(/^  ✓ auth +/m);
    expect(result.stdout).toMatch(/^  ✗ model +.*nope\/missing/m);
    expect(result.stdout).toContain("fx models");
    expect(result.code).toBe(1);
  }, TIMEOUT);

  test("a gateway that never answers fails inside the time limit", async () => {
    const r = makeRoot();
    const g = gateway(() => new Promise<Response>(() => {}));
    const result = await doctor(r, env(r, { ...g, AI_GATEWAY_API_KEY: "doctor-key", FX_TEST_DOCTOR_DEADLINE_MS: "1000" }), ["auth"]);
    expect(result.ms).toBeLessThan(4_000);
    expect(result.stdout).toMatch(/^  ✗ provider +could not reach AI Gateway in 1 s$/m);
    expect(result.code).toBe(1);
  }, TIMEOUT);

  test("an answer just inside the deadline counts and one just past it does not", async () => {
    const early = makeRoot();
    const fast = gateway(async () => {
      await Bun.sleep(200);
      return models([MODEL]);
    });
    const inside = await doctor(early, env(early, { ...fast, AI_GATEWAY_API_KEY: "doctor-key", FX_TEST_DOCTOR_DEADLINE_MS: "1500" }), ["auth"]);
    expect(inside.stdout).toMatch(/^  ✓ auth +/m);
    expect(inside.stdout).toMatch(/^  ✓ model +/m);

    const late = makeRoot();
    const slow = gateway(async () => {
      await Bun.sleep(2_500);
      return models([MODEL]);
    });
    const past = await doctor(late, env(late, { ...slow, AI_GATEWAY_API_KEY: "doctor-key", FX_TEST_DOCTOR_DEADLINE_MS: "1000" }), ["auth"]);
    expect(past.stdout).toMatch(/^  ✗ provider +.*could not reach/m);
    expect(past.stdout).not.toMatch(/^  ✓ auth +/m);
  }, TIMEOUT);

  test("a public list does not confirm the credential, and a team-less fx login is told to pick a team", async () => {
    const r = makeRoot();
    writeTeamlessFxLogin(r.home);
    let authorized = 0;
    let anonymous = 0;
    const g = gateway((req) => {
      if (req.headers.get("authorization")) authorized += 1;
      else anonymous += 1;
      return models([MODEL]);
    });
    const result = await doctor(r, env(r, g), ["auth"]);
    expect(authorized).toBe(0);
    expect(anonymous).toBe(1);
    expect(result.stdout).not.toContain("accepted the credential");
    expect(result.stdout).toMatch(/^  ! auth +AI Gateway sent only its public model list, so the credential is not confirmed\n {15}fix: fx teams$/m);
    expect(result.stdout).not.toContain("doctor-teamless-token");
  }, TIMEOUT);

  test("a configured provider is not asked, so nothing claims it accepted the credential", async () => {
    const f = createConfiguredProviderFixture();
    cleanups.push(() => f.close());
    f.settings.provider = "remote";
    f.save();
    const r: Root = { root: f.home, home: f.home, workspace: f.workspace, bin: join(f.home, "bin") };
    mkdirSync(r.bin, { mode: 0o700 });
    const result = await doctor(r, env(r, { FX_MODEL: undefined, FX_TEST_PROVIDER_TOKEN: "wrong-token" }), ["auth"]);
    expect(f.requests).toEqual([]);
    expect(result.stdout).not.toContain("accepted the credential");
    expect(result.stdout).not.toMatch(/^  [✓!✗] (provider|model) +/m);
    expect(result.stdout).toMatch(/^  ✓ auth +/m);
  }, TIMEOUT);

  test("with no credential the auth check fails without any request", async () => {
    const r = makeRoot();
    let hits = 0;
    const g = gateway(() => {
      hits += 1;
      return models([MODEL]);
    });
    const result = await doctor(r, env(r, { ...g }), ["auth"]);
    expect(result.stdout).toMatch(/^  ✗ auth +/m);
    expect(result.stdout).toContain("fx login");
    expect(hits).toBe(0);
    expect(result.code).toBe(1);
  }, TIMEOUT);
});

const AREAS = ["install", "config", "auth", "sessions", "git", "skills", "themes"];
/** The report's heading for each area, in the same order. */
const HEADINGS = ["Install", "Config", "Auth and model", "Sessions", "Git", "Skills", "Themes"];

/** A workspace where each outside check leaves a mark: the gateway counts
 * its requests, and gh writes a file when it runs. */
function markedSetup(gatewayAnswer: (req: Request) => Response | Promise<Response> = () => models([MODEL])) {
  const r = makeRoot();
  let requests = 0;
  const gw = gateway((req) => {
    requests++;
    return gatewayAnswer(req);
  });
  gitRepo(r);
  const ghMark = join(r.root, "gh-ran");
  writeScript(join(r.bin, "gh"), `: > '${ghMark}'\nexit 0`);
  return {
    r,
    environment: env(r, { ...gw, AI_GATEWAY_API_KEY: "doctor-key" }),
    requests: () => requests,
    ghRan: () => existsSync(ghMark),
  };
}

describe("fx doctor areas", () => {
  test("a bare fx doctor checks nothing, starts nothing, and lists every area, in text and JSON", async () => {
    const s = markedSetup();
    const bare = await doctor(s.r, s.environment);
    expect(bare.code).toBe(2);
    expect(bare.stdout).toBe("");
    expect(bare.stderr).toStartWith("fx doctor: name what to check, or use --all\n\n");
    for (const area of AREAS) expect(bare.stderr).toMatch(new RegExp(`^  ${area} +\\S.* (local|network)$`, "m"));
    expect(bare.stderr).toEndWith("\nExample: fx doctor auth sessions\n");

    const json = await doctor(s.r, s.environment, ["--json"]);
    expect(json.code).toBe(2);
    expect(json.stderr).toBe("");
    const failure = JSON.parse(json.stdout);
    expect(failure).toMatchObject({ kind: "doctor", code: "DoctorAreaMissing", error: "name what to check, or use --all" });
    expect(failure.areas.map((area: any) => area.name)).toEqual(AREAS);
    expect(failure.areas.find((area: any) => area.name === "auth").reaches).toBe("network");
    expect(s.requests()).toBe(0);
    expect(s.ghRan()).toBe(false);

    // The same setup does start each of them when asked, so their absence
    // above is doctor's doing.
    const all = await doctor(s.r, s.environment, ["--all"]);
    expect(all.code).toBe(0);
    expect(s.requests()).toBeGreaterThan(0);
    expect(s.ghRan()).toBe(true);
  }, TIMEOUT);

  test("each area starts only its own outside checks", async () => {
    const s = markedSetup();
    const only = async (area: string) => {
      const result = await doctor(s.r, s.environment, [area, "--json"]);
      const json = JSON.parse(result.stdout);
      expect(json.areas).toEqual([area]);
      expect(json.checks.length).toBeGreaterThan(0);
      for (const check of json.checks) expect(check.area).toBe(area);
      return json;
    };
    for (const area of ["install", "config", "sessions", "skills", "themes"]) await only(area);
    expect([s.requests(), s.ghRan()]).toEqual([0, false]);

    const auth = await only("auth");
    expect(auth.checks.find((check: any) => check.name === "auth").status).toBe("ok");
    const asked = s.requests();
    expect(asked).toBeGreaterThan(0);
    expect(s.ghRan()).toBe(false);

    await only("git");
    expect(s.ghRan()).toBe(true);
    expect(s.requests()).toBe(asked);
  }, TIMEOUT);

  test("a gateway that never answers costs nothing to a run that doesn't name auth", async () => {
    const s = markedSetup(() => new Promise<Response>(() => {}));
    const local = ["install", "config", "sessions", "git", "skills", "themes"];
    const quick = await doctor(s.r, { ...s.environment, FX_TEST_DOCTOR_DEADLINE_MS: "3000" }, local);
    expect(quick.ms).toBeLessThan(2_500);
    expect(s.requests()).toBe(0);
    // Named, the gateway holds the run to doctor's limit.
    const slow = await doctor(s.r, { ...s.environment, FX_TEST_DOCTOR_DEADLINE_MS: "3000" }, ["auth"]);
    expect(slow.ms).toBeGreaterThanOrEqual(3_000);
    expect(slow.code).toBe(1);
  }, TIMEOUT);

  test("--all checks every area, and a named area shows only its own heading", async () => {
    const r = makeRoot();
    gitRepo(r);
    writeScript(join(r.bin, "gh"), "exit 0");
    const environment = env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" });
    const all = JSON.parse((await doctor(r, environment, ["--all", "--json"])).stdout);
    expect(all.areas).toEqual(AREAS);
    expect([...new Set(all.checks.map((check: any) => check.area))].sort()).toEqual([...AREAS].sort());
    const skills = await doctor(r, environment, ["skills"]);
    expect(skills.stdout.split("\n").filter((line) => /^[A-Z]/.test(line))).toEqual(["Skills"]);
    expect(skills.stdout).toContain("  ✓ skills     every skill file loads\n");
  }, TIMEOUT);

  test("--fix and --deep check sessions alone, unless other areas are named", async () => {
    const r = makeRoot();
    const environment = env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" });
    for (const flag of ["--fix", "--deep"]) {
      expect(JSON.parse((await doctor(r, environment, [flag, "--json"])).stdout).areas).toEqual(["sessions"]);
      expect(JSON.parse((await doctor(r, environment, [flag, "git", "--json"])).stdout).areas).toEqual(["sessions", "git"]);
    }
  }, TIMEOUT);

  test("an unknown area exits 2, names the word, suggests the closest area, and checks nothing", async () => {
    const s = markedSetup();
    const typo = await doctor(s.r, s.environment, ["sesions", "git"]);
    expect(typo.code).toBe(2);
    expect(typo.stdout).toBe("");
    expect(typo.stderr).toStartWith("fx doctor: unknown area sesions (did you mean sessions?)\n\n");
    const json = await doctor(s.r, s.environment, ["--all", "nothing-like-it", "--json"]);
    expect(json.code).toBe(2);
    expect(json.stderr).toBe("");
    expect(JSON.parse(json.stdout)).toMatchObject({ kind: "doctor", code: "DoctorAreaUnknown", error: "unknown area nothing-like-it" });
    expect([s.requests(), s.ghRan()]).toEqual([0, false]);
  }, TIMEOUT);
});

describe("fx doctor exit code and output", () => {
  test("warnings alone exit 0", async () => {
    const r = makeRoot();
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["--all"]);
    expect(result.stdout).not.toMatch(/^  ✗ /m);
    expect(result.stdout).toMatch(/^  ! /m);
    expect(result.code).toBe(0);
  }, TIMEOUT);

  test("--json carries the version, each fix, and the same exit code", async () => {
    const r = makeRoot();
    const result = await doctor(r, env(r, { ...acceptingGateway() }), ["--all", "--json"]);
    const json = JSON.parse(result.stdout);
    expect(typeof json.version).toBe("string");
    const auth = json.checks.find((check: any) => check.name === "auth");
    expect(auth.status).toBe("fail");
    expect(auth.fix).toContain("fx login");
    expect(json.fail_count).toBeGreaterThan(0);
    expect(result.code).toBe(1);
    // Each check names its area.
    const areas = ["install", "config", "auth", "sessions", "git", "skills", "themes"];
    for (const check of json.checks) expect(areas).toContain(check.area);
    expect(auth.area).toBe("auth");
    expect(json.checks.find((check: any) => check.name === "install").area).toBe("install");
    expect(json.checks.find((check: any) => check.name === "sessions").area).toBe("sessions");
  }, TIMEOUT);

  test("the text report shows what doctor ran with, each check under its group, and the totals, with no color in a pipe", async () => {
    const r = makeRoot();
    gitRepo(r);
    writeScript(join(r.bin, "gh"), "exit 4");
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["--all"]);
    const out = result.stdout;
    expect(out).toMatch(/^fx doctor  fx \S+\n\n/);
    expect(out).toContain(`  Workspace    ${realpathSync(r.workspace)}\n`);
    expect(out).toContain(`  Model        ${MODEL}\n`);
    expect(out).toContain("  Auth         AI_GATEWAY_API_KEY\n");
    expect(out).toMatch(/^  Permissions  \S+$/m);
    expect(out).toMatch(/^  Step limit   \S+$/m);
    // Groups come in a fixed order, each under its own heading.
    const headings = out.split("\n").filter((line) => /^[A-Z]/.test(line));
    expect(headings).toEqual(HEADINGS);
    const git = out.slice(out.indexOf("\nGit\n"));
    expect(git).toContain(`  ! gh         gh is not signed in for this repository\n${FIX}gh auth login\n`);
    expect(out).toMatch(/\n\n\d+ ok \u00b7 \d+ warnings? \u00b7 0 failures\n$/);
    expect(out).not.toContain("[doctor]");
    expect(out).not.toContain("\x1b");
    expect(result.code).toBe(0);
  }, TIMEOUT);

  test.skipIf(!tmuxAvailable())("on a narrow terminal, a long line wraps under its own column and the groups stay whole", async () => {
    const r = makeRoot();
    // Another fx on PATH gives a long install warning and fix.
    writeScript(join(r.bin, "fx"), "exit 0");
    const cmd = `/bin/sh -c ${JSON.stringify(`${JSON.stringify(FX_BIN)} doctor --all; echo DOCTOR-ENDED`)}`;
    const session = await TmuxSession.create({ cmd, cwd: r.workspace, env: env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), remainOnExit: true, width: 60 });
    try {
      await session.waitForText("DOCTOR-ENDED", 15_000);
      const screen = await session.captureFullScrollback();
      const report = screen.slice(screen.indexOf("fx doctor"), screen.indexOf("DOCTOR-ENDED")).trimEnd().split("\n").map((line) => line.trimEnd());
      // Every line is a heading, a blank line, an indented line, or the
      // totals; none goes on at the left edge.
      const loose = report.filter((line) => line !== "" && !/^ {2}/.test(line) && !HEADINGS.includes(line) && !/^(fx doctor|\d+ ok )/.test(line));
      expect(loose).toEqual([]);
      const warning = report.findIndex((line) => line.startsWith("  ! install    another fx at"));
      expect(warning).toBeGreaterThan(-1);
      expect(report[warning + 1]).toMatch(/^ {15}\S/);
      expect(report.some((line) => line.startsWith(`${FIX}remove the copy`))).toBe(true);
      expect(report.some((line) => /^ {20}\S/.test(line))).toBe(true);
    } finally {
      await session.kill();
    }
  }, TIMEOUT);

  // From #5639's deep review (FXC-4027): a mark that the wrap left alone in a
  // header value drew a line of only its indent.
  test.skipIf(!tmuxAvailable())("a header value draws no line for a mark that the wrap leaves alone", async () => {
    const r = makeRoot();
    // The folder's name puts a mark between two spaces right where the
    // Workspace value wraps: the value's column starts at 15, and the pane is
    // as wide as the path up to the mark.
    const before = join(r.workspace, "a");
    const after = "b".repeat(before.length);
    const folder = `${before} \u0301 ${after}`;
    mkdirSync(folder);
    const cmd = `/bin/sh -c ${JSON.stringify(`${JSON.stringify(FX_BIN)} doctor config; echo DOCTOR-ENDED`)}`;
    const session = await TmuxSession.create({ cmd, cwd: folder, env: env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), remainOnExit: true, width: 15 + before.length });
    try {
      await session.waitForText("DOCTOR-ENDED", 15_000);
      const screen = await session.captureFullScrollback();
      const lines = screen.split("\n").map((line) => line.trimEnd());
      const workspace = lines.findIndex((line) => line.startsWith("  Workspace    "));
      expect(lines[workspace], screen).toBe(`  Workspace    ${before}`);
      expect(lines[workspace + 1], screen).toBe(`${" ".repeat(15)}${after}`);
    } finally {
      await session.kill();
    }
  }, TIMEOUT);

  // Needs Linux's procfs, where the kernel names a running binary whose file an update replaced.
  test.skipIf(!existsSync("/proc/self/exe"))("an fx that an update replaced on disk is named where it is installed, not as another fx on PATH", () => {
    const r = makeRoot();
    const installed = join(r.bin, "fx");
    copyFileSync(FX_BIN, installed);
    chmodSync(installed, 0o755);
    const staged = join(r.bin, "fx.new");
    copyFileSync(FX_BIN, staged);
    chmodSync(staged, 0o755);
    // The shell holds the installed fx open, renames the new fx over it as an
    // update does (`upgrade_helpers.replaceBinary`), and runs the old one
    // through the open file, which the kernel then names "<path> (deleted)":
    // as when a long fx session runs its own `$FX_BIN doctor` after an update.
    // PATH holds only the test's bin folder, so mv is named in full.
    const run = spawnSync("/bin/sh", ["-c", 'exec 3< "$1"; /bin/mv "$2" "$1"; exec /proc/self/fd/3 doctor install --json', "sh", installed, staged], {
      cwd: r.workspace,
      env: env(r),
      timeout: 30_000,
    });
    expect(run.status, run.stderr.toString()).toBe(0);
    const json = JSON.parse(run.stdout.toString());
    const install = json.checks.filter((check: any) => check.name === "install");
    expect(install.map((check: any) => check.status)).toEqual(["ok"]);
    expect(install[0].detail).toContain(` at ${installed} (`);
    expect(run.stdout.toString()).not.toContain("(deleted)");
  }, TIMEOUT);

  test.skipIf(!existsSync("/proc/self/exe"))("an fx whose own file name ends in \" (deleted)\" is named by that whole name", () => {
    const r = makeRoot();
    // No update replaced this one: the name is the file's own.
    const binary = join(r.bin, "fx (deleted)");
    copyFileSync(FX_BIN, binary);
    chmodSync(binary, 0o755);
    const run = spawnSync("/bin/sh", ["-c", 'exec "$1" doctor install --json', "sh", binary], { cwd: r.workspace, env: env(r), timeout: 30_000 });
    expect(run.status, run.stderr.toString()).toBe(0);
    const install = JSON.parse(run.stdout.toString()).checks.filter((check: any) => check.name === "install");
    expect(install.map((check: any) => check.status)).toEqual(["ok"]);
    expect(install[0].detail).toContain(` at ${binary} (`);
  }, TIMEOUT);

  test("--help names every area, --all, --fix, and --deep, and a bad flag still exits 2, named as the flag that is wrong", async () => {
    const r = makeRoot();
    const help = await doctor(r, env(r), ["--help"]);
    expect(help.stdout).toContain("fx doctor <area...|--all> [--json] [--fix] [--deep]");
    for (const area of AREAS) expect(help.stdout).toMatch(new RegExp(`^  ${area} +[A-Z]`, "m"));
    expect(help.stdout).toContain("--all");
    expect(help.stdout).toContain("--fix");
    expect(help.stdout).toContain("--deep");
    const bad = await doctor(r, env(r), ["--nope"]);
    expect(bad.code).toBe(2);
    const afterFix = await doctor(r, env(r), ["--fix", "--bogus"]);
    expect(afterFix.code).toBe(2);
    expect(afterFix.stderr).toContain("fx doctor: unknown flag --bogus");
    expect(afterFix.stderr).not.toContain("unknown flag --fix");
    const json = await doctor(r, env(r), ["--json", "--fix", "--bogus"]);
    expect(json.code).toBe(2);
    expect(JSON.parse(json.stdout).error).toBe("unknown flag --bogus");
  }, TIMEOUT);
});

describe("fx doctor local checks", () => {
  test("a malformed settings file fails with its path, and a refused env value fails with its rule", async () => {
    const r = makeRoot();
    writeFileSync(join(r.home, ".fx", "settings.json"), "{not json");
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key", FX_PERMISSION_MODE: "garbage", FX_MAX_AGENT_STEPS: "abc" }), ["config"]);
    expect(result.stdout).toMatch(/^  ✗ config +.*settings\.json/m);
    expect(result.stdout).not.toMatch(/no config files found/);
    expect(result.stdout).toMatch(/^  ✗ env +FX_PERMISSION_MODE accepts ask, auto, or full-access/m);
    expect(result.stdout).not.toContain("FX_PERMISSION_MODE=garbage");
    expect(result.stdout).toMatch(/^  ✗ env +FX_MAX_AGENT_STEPS accepts a whole number, or 0 for no limit/m);
    expect(result.stdout).not.toContain("FX_MAX_AGENT_STEPS=abc");
    expect(result.code).toBe(1);
  }, TIMEOUT);

  // fx refuses to start with such a value, so the check fails and names the
  // variable; the settings file it does not come from stays in use.
  test("a refused FX_ULTRAFAST or FX_PERMISSION_MODE fails an env check and leaves settings.json in use", async () => {
    const r = makeRoot();
    writeFileSync(join(r.home, ".fx", "settings.json"), JSON.stringify({ permission_mode: "full-access", yolo_acknowledged: true }));
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key", FX_ULTRAFAST: "maybe", FX_PERMISSION_MODE: "ful-access" }), ["config"]);
    expect(result.stdout).toMatch(/^  ✗ env +FX_ULTRAFAST accepts 1, true, on, yes, 0, false, off, or no/m);
    expect(result.stdout).toMatch(/^  ✗ env +FX_PERMISSION_MODE accepts ask, auto, or full-access/m);
    expect(result.stdout).toContain("fix or unset FX_ULTRAFAST, then run fx doctor config again");
    expect(result.stdout).toContain("fix or unset FX_PERMISSION_MODE, then run fx doctor config again");
    expect(result.stdout).not.toContain("is ignored");
    expect(result.stdout).toMatch(/^  ✓ config +/m);
    expect(result.code).toBe(1);
  }, TIMEOUT);

  test("git is found from a repository subfolder and missing outside one", async () => {
    const r = makeRoot();
    expect(spawnSync("/usr/bin/git", ["init", "-q", r.workspace]).status).toBe(0);
    const sub = join(r.workspace, "src", "deep");
    mkdirSync(sub, { recursive: true });
    const inside = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["git"], sub);
    expect(inside.stdout).toMatch(/^  ✓ git +/m);

    const outside = makeRoot();
    const away = await doctor(outside, env(outside, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["git"]);
    expect(away.stdout).toMatch(/^  ! git +/m);
  }, TIMEOUT);

  test("gh repo view's exit code says whether gh can use the repository, and gh runs only inside one", async () => {
    const outside = makeRoot();
    const away = await doctor(outside, env(outside, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["git"]);
    expect(away.stdout).not.toMatch(/^  [✓!✗] gh +/m);

    const missing = makeRoot();
    gitRepo(missing);
    const none = await doctor(missing, env(missing, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["git"]);
    expect(none.stdout).toContain("  ! gh         GitHub CLI not found on PATH; fx pr --create and fx issue --create need it\n               fix: install gh from https://cli.github.com\n");

    // gh's own exit codes (gh help exit-codes): 4 when the command needs a sign-in.
    const cases: Array<[number, string]> = [
      [0, "  ✓ gh         gh can use this repository\n"],
      [4, "  ! gh         gh is not signed in for this repository\n               fix: gh auth login\n"],
      [1, "  ! gh         gh could not use this repository\n               fix: run gh repo view to see why\n"],
    ];
    for (const [code, line] of cases) {
      const r = makeRoot();
      gitRepo(r);
      writeScript(join(r.bin, "gh"), `exit ${code}`);
      const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["git"]);
      expect(result.stdout).toContain(line);
      expect(result.code).toBe(0);
    }

    // gh's own child holds nothing doctor waits for, and dies with it.
    const hanging = makeRoot();
    gitRepo(hanging);
    const marker = "sleep 57.6543";
    writeScript(join(hanging.bin, "gh"), `/bin/${marker}\nexit 0`);
    const hungTrace = join(hanging.root, "trace.log");
    const hung = await doctor(hanging, env(hanging, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key", FX_TEST_DOCTOR_DEADLINE_MS: "1000", FX_TRACE_LOG: hungTrace, FX_TRACE_SCOPES: "doctor" }), ["git"]);
    const ended = Date.now();
    // Doctor's own time, from its first trace line to its exit, stays near
    // its 1 s limit. The startup before that line varies with the machine's
    // load, so only the whole run's loose bound includes it.
    const firstLine = Number(readFileSync(hungTrace, "utf8").split(" ", 1)[0]);
    expect(ended - firstLine).toBeLessThan(2_000);
    expect(hung.ms).toBeLessThan(10_000);
    expect(hung.stdout).toContain("  ! gh         gh repo view did not answer in 1 s\n               fix: run gh repo view to see why\n");
    expect(running(marker)).toBe("");
  }, TIMEOUT);

  test("gh resolves the repository itself, gets the person's GH_HOST with prompts and update checks off, and nothing it prints reaches doctor's output", async () => {
    const secret = "SECRET-TOKEN-1677";
    for (const url of [`https://user:${secret}@github.com/org/repo.git`, `https://user:${secret}@[::1]:8443/org/repo.git`]) {
      const r = makeRoot();
      gitRepo(r, url);
      const log = join(r.root, "gh.log");
      // Like gh, it prints the remote it read, here with its token, on both
      // streams.
      writeScript(join(r.bin, "gh"), [
        `{ echo "args=$*"; echo "cwd=$(/bin/pwd -P)"; echo "prompt=$GH_PROMPT_DISABLED"; echo "notifier=$GH_NO_UPDATE_NOTIFIER"; echo "host=$GH_HOST"; } > '${log}'`,
        `echo '{"url":"${url}"}'`,
        `echo "could not resolve ${url}" >&2`,
        "exit 1",
      ].join("\n"));
      const trace = join(r.root, "trace.log");
      const e = env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key", GH_HOST: "ghe.example.com", FX_TRACE_LOG: trace, FX_TRACE_SCOPES: "doctor" });
      const text = await doctor(r, e, ["git"]);
      expect(text.stdout).toContain("  ! gh         gh could not use this repository\n");
      const json = await doctor(r, e, ["git", "--json"]);
      for (const out of [text.stdout, text.stderr, json.stdout, json.stderr, readFileSync(trace, "utf8")]) expect(out).not.toContain(secret);
      const workspace = realpathSync(r.workspace);
      expect(readFileSync(log, "utf8")).toBe(`args=repo view --json url\ncwd=${workspace}\nprompt=1\nnotifier=1\nhost=ghe.example.com\n`);
    }
  }, TIMEOUT);

  test("a signal that ends doctor also ends the checks it started", async () => {
    const markers = { SIGINT: "sleep 56.1234", SIGTERM: "sleep 56.4321", SIGHUP: "sleep 56.5555" } as const;
    for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
      const r = makeRoot();
      gitRepo(r);
      const marker = markers[signal];
      writeScript(join(r.bin, "gh"), `/bin/${marker}\nexit 0`);
      const proc = bunSpawnFx(["doctor", "git"], { env: env(r, { FX_TEST_DOCTOR_DEADLINE_MS: "20000" }), cwd: r.workspace, stdout: "ignore", stderr: "ignore" });
      const started = performance.now();
      while (running(marker) === "" && performance.now() - started < 10_000) await Bun.sleep(50);
      expect(running(marker)).not.toBe("");
      proc.kill(signal);
      await proc.exited;
      expect(proc.signalCode).toBe(signal);
      const stopped = performance.now();
      while (running(marker) !== "" && performance.now() - stopped < 2_000) await Bun.sleep(50);
      expect(running(marker)).toBe("");
    }
  }, TIMEOUT);

  test("install shows the version and warns about another fx on PATH", async () => {
    const r = makeRoot();
    writeScript(join(r.bin, "fx"), "exit 0");
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["install"]);
    expect(result.stdout).toMatch(/^  ✓ install +fx \S+ at /m);
    expect(result.stdout).toMatch(new RegExp(`${rowStart("warn", "install")}.*${r.bin.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}/fx`, "m"));
  }, TIMEOUT);

  test("a skill file that does not load shows with its path", async () => {
    const r = makeRoot();
    const skill = join(r.workspace, ".agents", "skills", "broken");
    mkdirSync(skill, { recursive: true });
    writeFileSync(join(skill, "SKILL.md"), "---\nname: not a safe name/../x\n---\nbody\n");
    const result = await doctor(r, env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" }), ["skills"]);
    expect(result.stdout).toMatch(/^  ! skills +.*broken/m);
  }, TIMEOUT);
});

describe("fx doctor cleanup", () => {
  test("old side folders are listed without --fix and removed only with it", async () => {
    const r = makeRoot();
    const files = join(r.home, ".fx", "session-files");
    const old = join(files, "OldOrphan0001");
    const young = join(files, "NewOrphan0002");
    for (const dir of [old, young]) mkdirSync(dir, { recursive: true, mode: 0o700 });
    const twoDaysAgo = (Date.now() - 2 * 24 * 3600 * 1000) / 1000;
    utimesSync(old, twoDaysAgo, twoDaysAgo);
    const e = env(r, { ...acceptingGateway(), AI_GATEWAY_API_KEY: "doctor-key" });

    const look = await doctor(r, e, ["sessions"]);
    expect(look.stdout).toContain("fx doctor sessions --fix");
    expect(existsSync(old)).toBe(true);

    const fix = await doctor(r, e, ["--fix"]);
    expect(fix.stdout).toMatch(/removed 1 /);
    expect(existsSync(old)).toBe(false);
    expect(existsSync(young)).toBe(true);
  }, TIMEOUT);
});
