"""Decide which of CI's jobs a change needs (.github/workflows/ci.yml).

The fork runs CI on every push to a branch other than byok and main, on pull
requests, by hand, and from release.yml before a release. A push or a pull
request runs only the jobs its change can affect; a run by hand, a run from
release.yml, and a change to CI or to the build itself run everything, so the
full suite still guards every release.

Which change a run checks:

- a push: the change since the newest commit of the same branch that a CI
  push run passed on and that the pushed commit descends from (GitHub's
  compare API decides), so a push after a cancelled or failed run still
  checks what that run did not; with no such commit, the change from byok's
  tip;
- a pull request: the change from the pull request's base commit (GitHub
  tests the merge of the two).

byok's tip and a pull request's base count as a base only when CI is known
to have passed on that very commit: a push or manual run of ci.yml, or a
release run whose suite ran in full (see `verified_green`). byok itself runs
no CI on a push, so a merge into it that was not a fast-forward, or a commit
pushed to it directly, leaves its tip unchecked, and the next run checks
everything. A commit's tree is compared with the base's tree, so no history
needs fetching. When the base cannot be found or read, everything runs.

What each changed path needs (the first match wins, see `classify`):

- docs/, Markdown files outside src/ and tests/, LICENSE, examples/: the
  source checks only (the public-surface audit scans every tracked file);
- CI itself (.github/, this script and its helpers, build.zig and the other
  build files, the smoke and shard scripts): everything;
- src/, tests/, benchmarks/ (whose tests run in the unit suite): the Zig
  code jobs; include/ and the C ABI's smoke scripts: the native libraries;
- scripts/tests/: the CI script tests and the source checks; other scripts:
  the source checks.
- any other path: everything.

macOS runs when scripts/detect-macos-need.sh finds a change that can behave
differently there. Windows runs when a changed Zig line is Windows or Linux
code (scripts/zig_platform_code.py --platform windows), or the change touches
the session store or a file that holds a test the Windows job runs
(scripts/windows-ci-tests.txt), or code that the Windows job's CLI and ACP
smoke runs (`WINDOWS_PATHS`). The cross builds of every release target, fx
and libfx both, run for every Zig change, so a change that does not run
macOS or Windows still has to compile there.

Usage: python3 -m scripts.ci_scope  (in a GitHub Actions job)

Reads GITHUB_EVENT_NAME, GITHUB_EVENT_PATH, GITHUB_REF_NAME, GITHUB_SHA,
GITHUB_REPOSITORY, GITHUB_API_URL, GITHUB_TOKEN, and CI_SCOPE_FULL (a reason
to run everything, or empty). Writes the outputs listed in `Scope.outputs` to
GITHUB_OUTPUT and a summary to GITHUB_STEP_SUMMARY.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BRANCH = "byok"
WORKFLOW_FILE = "ci.yml"
WINDOWS_TESTS = "scripts/windows-ci-tests.txt"
RELEASE_FILE = "release.yml"
# The job and step of a full suite inside a release run (release.yml calls
# ci.yml as its `tests` job).
RELEASE_RESULT_JOB = "tests / CI result"
FULL_SUITE_STEP = "Full suite passed"
# How many green runs of the branch to try as the base, newest first.
GREEN_CANDIDATES = 10
GIT_SECONDS = 120
API_SECONDS = 30

# libfx's targets: (runner, Rust target triple, platform that must run natively).
NATIVE_TARGETS = (
    ("ubuntu-24.04", "x86_64-unknown-linux-gnu", "linux"),
    ("ubuntu-24.04-arm", "aarch64-unknown-linux-gnu", "linux"),
    ("macos-15-intel", "x86_64-apple-darwin", "macos"),
    ("macos-15", "aarch64-apple-darwin", "macos"),
    ("windows-2025", "x86_64-pc-windows-msvc", "windows"),
)

# The unit test platforms: (name, runner, platform that must run natively).
UNIT_PLATFORMS = (
    ("linux-x86_64", "ubuntu-24.04", "linux"),
    ("linux-aarch64", "ubuntu-24.04-arm", "linux"),
    ("macos-aarch64", "macos-15", "macos"),
)

# Paths whose change runs everything: CI's own workflows and scripts, and
# the build. A pattern ending in / matches the folder.
FULL_PATHS = (
    ".github/",
    "build.zig",
    "build.zig.zon",
    "build_cold_blobs.zig",
    "build_test_env.zig",
    "scripts/ci_scope.py",
    "scripts/detect-macos-need.sh",
    "scripts/zig_platform_code.py",
    "scripts/zig_facts.py",
    "scripts/zig_facts.zig",
    "scripts/zig_imports.py",
    "scripts/zig_text.py",
    "scripts/child_process.py",
    "scripts/unit_test_shards.py",
    "scripts/unit_test_weights.json",
    "scripts/smoke-binary.sh",
    WINDOWS_TESTS,
    "tests/e2e/macos-platform-tests.json",
)
# The native library job's own scripts.
NATIVE_PATHS = (
    "include/",
    "scripts/package-native.py",
    "scripts/native-smoke.c",
    "scripts/smoke-native-cancel.py",
    "scripts/smoke-native-reexec.py",
    "scripts/smoke-native-retry-budget.py",
)
INERT_PREFIXES = ("docs/", "examples/")
INERT_FILES = frozenset({"LICENSE", ".gitignore"})
# Code whose change runs the Windows job even without a Windows line: the
# session store (the job runs its tests and its trace and fuzz corpora), and
# what the job's fx.exe CLI and ACP smoke runs, much of which differs on
# Windows only inside Zig's standard library (paths, processes, files).
WINDOWS_PATHS = (
    "src/core/session_manager/",
    "tests/tla/session_manager/",
    "tests/fuzz/",
    "src/main.zig",
    "src/acp/",
    "src/core/auth/",
    "src/core/execution/",
    "src/core/shared/",
)


@dataclass
class Scope:
    """What a run checks. `reasons` explains each job that runs."""

    full: bool = False
    checks: bool = False
    code: bool = False
    macos: bool = False
    windows: bool = False
    native: bool = False
    benchmarks: bool = False
    scripts: bool = False
    base: str = ""
    reasons: dict[str, list[str]] = field(default_factory=dict)

    def need(self, job: str, reason: str) -> None:
        setattr(self, job, True)
        self.reasons.setdefault(job, []).append(reason)

    def everything(self, reason: str) -> None:
        self.full = True
        for job in ("checks", "code", "macos", "windows", "native", "benchmarks", "scripts"):
            self.need(job, reason)

    def native_matrix(self) -> list[dict[str, str]]:
        platforms = {"linux"} if self.code or self.native else set()
        if self.macos or self.native:
            platforms.add("macos")
        if self.windows or self.native:
            platforms.add("windows")
        return [{"runner": runner, "target": target} for runner, target, platform in NATIVE_TARGETS if platform in platforms]

    def outputs(self) -> dict[str, str]:
        flag = lambda value: "true" if value else "false"  # noqa: E731
        matrix = self.native_matrix()
        unit = [
            {"name": name, "runner": runner}
            for name, runner, platform in UNIT_PLATFORMS
            if self.code and (platform == "linux" or getattr(self, platform))
        ]
        return {
            "full": flag(self.full),
            "unit_platforms": json.dumps(unit, separators=(",", ":")),
            "base": self.base,
            "checks": flag(self.checks),
            "code": flag(self.code),
            "macos": flag(self.macos),
            "windows": flag(self.windows),
            "benchmarks": flag(self.benchmarks),
            "scripts": flag(self.scripts),
            "native": flag(bool(matrix)),
            "native_matrix": json.dumps({"include": matrix}, separators=(",", ":")),
        }


def _matches(path: str, patterns: tuple[str, ...]) -> bool:
    return any(path.startswith(pattern) if pattern.endswith("/") else path == pattern for pattern in patterns)


def classify(path: str) -> str:
    """The kind of change a path is: full, inert, code, native, scripts, or
    checks."""
    if _matches(path, FULL_PATHS):
        return "full"
    if path in INERT_FILES or path.startswith(INERT_PREFIXES):
        return "inert"
    if path.endswith(".md") and not path.startswith(("src/", "tests/", "include/")):
        return "inert"
    if _matches(path, NATIVE_PATHS):
        return "native"
    if path.startswith(("src/", "tests/", "benchmarks/")):
        return "code"
    if path.startswith("scripts/tests/") or path == "scripts/unit_test_times.py":
        return "scripts"
    if path.startswith("scripts/"):
        return "checks"
    return "full"


def windows_test_files(root: Path = REPO_ROOT) -> set[str]:
    """The files under src/ that hold a test the Windows job runs: each line
    of scripts/windows-ci-tests.txt is a test-name filter, matched as Zig
    matches it, against `test "..."` names (a filter can also match the
    file's own path in the name, so a filter that names no test description
    keeps every file whose path it names)."""
    filters = [line.strip() for line in (root / WINDOWS_TESTS).read_text(encoding="utf-8").splitlines()]
    filters = [line for line in filters if line and not line.startswith("#")]
    found: set[str] = set()
    test_line = re.compile(r'^\s*test\s+"((?:[^"\\]|\\.)*)"', re.MULTILINE)
    for path in sorted((root / "src").rglob("*.zig")):
        relative = path.relative_to(root).as_posix()
        module = relative.removeprefix("src/").removesuffix(".zig").replace("/", ".")
        text = path.read_text(encoding="utf-8", errors="surrogateescape")
        names = [f"{module}.test.{name}" for name in test_line.findall(text)]
        if any(flt in name for flt in filters for name in names):
            found.add(relative)
    return found


def decide(changed: list[str], macos_needed: bool, windows_reasons: list[str], scope: Scope) -> Scope:
    """Fills `scope` from the changed paths and the platform detectors."""
    for path in changed:
        kind = classify(path)
        if kind == "full":
            scope.everything(f"{path}: CI or the build changed")
            return scope
        if kind == "inert":
            # check-public-surface.sh scans every tracked file, docs too.
            scope.need("checks", f"{path}: public-surface audit")
            continue
        if kind == "code":
            scope.need("checks", f"{path}: code changed")
            scope.need("code", f"{path}: code changed")
            scope.need("benchmarks", f"{path}: code changed")
        elif kind == "native":
            scope.need("checks", f"{path}: libfx packaging changed")
            scope.need("native", f"{path}: libfx packaging changed")
        elif kind == "scripts":
            scope.need("scripts", f"{path}: CI script test changed")
            scope.need("checks", f"{path}: public-surface audit")
        elif kind == "checks":
            scope.need("checks", f"{path}: script changed")
    if scope.code and macos_needed:
        scope.need("macos", "scripts/detect-macos-need.sh found a change that can behave differently on macOS")
    if scope.code:
        for reason in windows_reasons:
            scope.need("windows", reason)
    return scope


def git(*args: str) -> str:
    result = subprocess.run(["git", *args], cwd=REPO_ROOT, capture_output=True, timeout=GIT_SECONDS)
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {result.stderr.decode('utf-8', 'replace').strip()}")
    return result.stdout.decode("utf-8", "surrogateescape")


def api(path: str) -> object:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    request = urllib.request.Request(f"{base}{path}")
    request.add_header("Accept", "application/vnd.github+json")
    request.add_header("X-GitHub-Api-Version", "2022-11-28")
    token = os.environ.get("GITHUB_TOKEN", "")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=API_SECONDS) as response:
        return json.load(response)


SHA = re.compile(r"\A[0-9a-f]{40}\Z")


def last_green(repository: str, branch: str, head: str) -> str | None:
    """The head commit of the newest CI run of `branch` that passed and that
    `head` descends from, other than `head` itself."""
    # Only push runs: a pull request run tests the merge with its base, not
    # the branch's own commit.
    query = urllib.parse.urlencode(
        {"branch": branch, "event": "push", "status": "success", "per_page": GREEN_CANDIDATES}
    )
    runs = api(f"/repos/{repository}/actions/workflows/{WORKFLOW_FILE}/runs?{query}")
    seen: set[str] = set()
    for run in runs.get("workflow_runs", []):
        sha = run.get("head_sha", "")
        if not SHA.match(sha) or sha == head or sha in seen:
            continue
        seen.add(sha)
        compare = api(f"/repos/{repository}/compare/{sha}...{head}")
        if compare.get("status") in ("ahead", "identical"):
            return sha
    return None


def verified_green(repository: str, sha: str) -> bool:
    """Whether CI passed on commit `sha` itself: a push or manual run of
    ci.yml, or a release run whose suite ran in full. (A pull request run
    tests a merge commit, so it does not count.)"""
    query = urllib.parse.urlencode({"head_sha": sha, "status": "success", "per_page": GREEN_CANDIDATES})
    runs = api(f"/repos/{repository}/actions/workflows/{WORKFLOW_FILE}/runs?{query}")
    if any(run.get("event") in ("push", "workflow_dispatch") for run in runs.get("workflow_runs", [])):
        return True
    runs = api(f"/repos/{repository}/actions/workflows/{RELEASE_FILE}/runs?{query}")
    for run in runs.get("workflow_runs", []):
        jobs = api(f"/repos/{repository}/actions/runs/{int(run['id'])}/jobs?per_page=100")
        for job in jobs.get("jobs", []):
            if job.get("name") == RELEASE_RESULT_JOB and job.get("conclusion") == "success":
                if any(step.get("name") == FULL_SUITE_STEP and step.get("conclusion") == "success" for step in job.get("steps", [])):
                    return True
    return False


def find_base(event_name: str, event: dict, repository: str, ref_name: str, head: str) -> tuple[str, str]:
    """The base commit and why it was picked."""
    if event_name == "pull_request":
        sha = event.get("pull_request", {}).get("base", {}).get("sha", "")
        if not SHA.match(sha):
            raise RuntimeError("the pull_request event has no base sha")
        if not verified_green(repository, sha):
            raise RuntimeError(f"CI has not passed on the pull request's base {sha[:12]}")
        return sha, "the pull request's base"
    try:
        green = last_green(repository, ref_name, head)
    except (OSError, ValueError, urllib.error.URLError) as error:
        print(f"Cannot list earlier CI runs ({error}); diffing against {DEFAULT_BRANCH}.", file=sys.stderr)
        green = None
    if green:
        return green, f"the last commit of {ref_name} that CI passed"
    branch = api(f"/repos/{repository}/branches/{DEFAULT_BRANCH}")
    sha = branch.get("commit", {}).get("sha", "")
    if not SHA.match(sha):
        raise RuntimeError(f"cannot read {DEFAULT_BRANCH}'s tip")
    if not verified_green(repository, sha):
        raise RuntimeError(f"CI has not passed on {DEFAULT_BRANCH}'s tip {sha[:12]}")
    return sha, f"{DEFAULT_BRANCH}'s tip (no earlier passing run of {ref_name})"


def changed_paths(base: str, head: str) -> list[str]:
    try:
        git("cat-file", "-e", f"{base}^{{commit}}")
    except RuntimeError:
        git("fetch", "--quiet", "--no-tags", "--depth=1", "origin", base)
    out = git("-c", "core.quotePath=false", "diff", "--no-renames", "--name-only", "-z", base, head, "--")
    return [path for path in out.split("\0") if path]


def macos_needed(base: str, head: str) -> bool:
    result = subprocess.run(
        ["bash", str(REPO_ROOT / "scripts" / "detect-macos-need.sh"), base, head],
        cwd=REPO_ROOT,
        capture_output=True,
        timeout=600,
        env={**os.environ, "GITHUB_OUTPUT": "", "GITHUB_STEP_SUMMARY": ""},
    )
    sys.stderr.write(result.stdout.decode("utf-8", "replace"))
    if result.returncode != 0:
        raise RuntimeError("scripts/detect-macos-need.sh failed: " + result.stderr.decode("utf-8", "replace").strip())
    return "macOS arm64 checks needed" in result.stdout.decode("utf-8", "replace")


def windows_reasons(base: str, head: str, changed: list[str]) -> list[str]:
    reasons = []
    tests = windows_test_files()
    for path in changed:
        if _matches(path, WINDOWS_PATHS):
            reasons.append(f"{path}: the Windows job's tests or smoke run this code")
        elif path in tests:
            reasons.append(f"{path}: holds a test the Windows job runs ({WINDOWS_TESTS})")
    zig = [path for path in changed if path.endswith(".zig")]
    if zig:
        result = subprocess.run(
            [sys.executable, "-m", "scripts.zig_platform_code", "--platform", "windows", base, head],
            cwd=REPO_ROOT,
            input=b"".join(path.encode("utf-8", "surrogateescape") + b"\0" for path in zig),
            capture_output=True,
            timeout=600,
            env={**os.environ, "PYTHONSAFEPATH": "1", "PYTHONPATH": str(REPO_ROOT)},
        )
        if result.returncode != 0:
            raise RuntimeError("scripts/zig_platform_code.py failed: " + result.stderr.decode("utf-8", "replace").strip())
        parts = result.stdout.decode("utf-8", "surrogateescape").split("\0")
        for path, reason in zip(parts[0::2], parts[1::2]):
            reasons.append(f"{path}: changes Windows or Linux code ({reason})")
    return reasons


def summary(scope: Scope, base_reason: str) -> str:
    lines = ["### CI scope", ""]
    if scope.full:
        lines.append(f"Full run: {scope.reasons['code'][0]}")
    else:
        lines.append(f"Changes since `{scope.base[:12]}`, {base_reason}.")
        lines.append("")
        for job in ("checks", "code", "macos", "windows", "native", "benchmarks", "scripts"):
            if getattr(scope, job):
                first = scope.reasons[job][:3]
                more = len(scope.reasons[job]) - len(first)
                lines.append(f"- **{job}** runs: " + "; ".join(first) + (f" (and {more} more)" if more else ""))
            else:
                lines.append(f"- {job} skipped")
    return "\n".join(lines) + "\n"


def run() -> Scope:
    scope = Scope()
    full = os.environ.get("CI_SCOPE_FULL", "").strip()
    event_name = os.environ.get("GITHUB_EVENT_NAME", "")
    if full:
        scope.everything(full)
        return scope
    if event_name not in ("push", "pull_request"):
        scope.everything(f"a {event_name or 'manual'} run checks everything")
        return scope
    try:
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
        head = git("rev-parse", "HEAD").strip()
        base, base_reason = find_base(event_name, event, os.environ["GITHUB_REPOSITORY"], os.environ.get("GITHUB_REF_NAME", ""), head)
        changed = changed_paths(base, head)
        scope.base = base
        print(f"Base {base} ({base_reason}); {len(changed)} changed paths", file=sys.stderr)
        for path in changed:
            print(f"Changed: {path!r} -> {classify(path)}", file=sys.stderr)
        has_code = any(classify(path) in ("code", "full") for path in changed)
        mac = macos_needed(base, head) if has_code else False
        win = windows_reasons(base, head, changed) if has_code else []
        decide(changed, mac, win, scope)
        scope.reasons.setdefault("_base", [base_reason])
    except (KeyError, OSError, ValueError, RuntimeError, subprocess.TimeoutExpired, urllib.error.URLError) as error:
        scope = Scope()
        scope.everything(f"cannot decide what the change needs ({error})")
    return scope


def main() -> int:
    scope = run()
    outputs = scope.outputs()
    for key, value in outputs.items():
        print(f"{key}={value}")
    base_reason = scope.reasons.get("_base", [""])[0]
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            for key, value in outputs.items():
                out.write(f"{key}={value}\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            out.write(summary(scope, base_reason))
    else:
        sys.stderr.write(summary(scope, base_reason))
    return 0


if __name__ == "__main__":
    sys.exit(main())
