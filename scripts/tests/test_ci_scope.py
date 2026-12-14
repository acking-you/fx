"""Tests for scripts/ci_scope.py and `zig_platform_code.py --platform windows`.

Run: python3 -m unittest -v scripts.tests.test_ci_scope
"""

from __future__ import annotations

import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

from scripts import ci_scope, zig_platform_code

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
CI_YML = REPO_ROOT / ".github" / "workflows" / "ci.yml"


def scope_for(changed, macos=False, windows=()):
    return ci_scope.decide(list(changed), macos, list(windows), ci_scope.Scope())


class ClassifyTest(unittest.TestCase):
    def test_kinds(self):
        cases = {
            "docs/fork-port/ci.md": "inert",
            "README.md": "inert",
            "HANDOFF.md": "inert",
            "CHANGELOG.md": "inert",
            "examples/node-chat/index.ts": "inert",
            "LICENSE": "inert",
            "src/main.zig": "code",
            "src/core/prompts/system.md": "code",
            "tests/fixtures/a.json": "code",
            "tests/AGENTS.md": "code",
            "include/fx.h": "native",
            "scripts/package-native.py": "native",
            "benchmarks/grep_bench.zig": "code",
            "benchmarks/approval_review.zig": "code",
            "scripts/tests/test_ci_scope.py": "scripts",
            "scripts/unit_test_times.py": "scripts",
            "scripts/check-public-surface.sh": "checks",
            ".github/workflows/ci.yml": "full",
            ".github/workflows/release.yml": "full",
            "build.zig": "full",
            "build.zig.zon": "full",
            "scripts/ci_scope.py": "full",
            "scripts/zig_platform_code.py": "full",
            "scripts/detect-macos-need.sh": "full",
            "scripts/windows-ci-tests.txt": "full",
            "scripts/unit_test_shards.py": "full",
            "something/new.txt": "full",
            "Makefile": "full",
            ".gitattributes": "full",
        }
        for path, kind in cases.items():
            with self.subTest(path=path):
                self.assertEqual(ci_scope.classify(path), kind)

    def test_every_tracked_path_has_a_kind(self):
        # A new top-level folder lands in "full" until someone files it.
        out = subprocess.run(["git", "ls-files", "-z"], cwd=REPO_ROOT, capture_output=True, check=True).stdout
        kinds = {ci_scope.classify(path) for path in out.decode("utf-8", "surrogateescape").split("\0") if path}
        self.assertLessEqual(kinds, {"full", "inert", "code", "native", "scripts", "checks"})


class DecideTest(unittest.TestCase):
    def test_docs_only_runs_only_the_checks(self):
        # check-public-surface.sh scans every tracked file, docs included.
        scope = scope_for(["docs/a.md", "README.md"])
        self.assertEqual(
            {key: value for key, value in scope.outputs().items() if value == "true"},
            {"checks": "true"},
        )
        self.assertEqual(json.loads(scope.outputs()["unit_platforms"]), [])

    def test_code_runs_linux_and_cross_but_not_macos_or_windows(self):
        scope = scope_for(["src/core/agent/loop.zig"])
        out = scope.outputs()
        self.assertEqual(out["code"], "true")
        self.assertEqual(out["checks"], "true")
        self.assertEqual(out["benchmarks"], "true")
        self.assertEqual(out["macos"], "false")
        self.assertEqual(out["windows"], "false")
        self.assertEqual([p["name"] for p in json.loads(out["unit_platforms"])], ["linux-x86_64", "linux-aarch64"])
        self.assertEqual(
            [entry["target"] for entry in json.loads(out["native_matrix"])["include"]],
            ["x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu"],
        )

    def test_platform_detectors_add_their_jobs(self):
        scope = scope_for(["src/a.zig"], macos=True, windows=["src/a.zig: Windows"])
        out = scope.outputs()
        self.assertEqual(out["macos"], "true")
        self.assertEqual(out["windows"], "true")
        self.assertIn("macos-aarch64", [p["name"] for p in json.loads(out["unit_platforms"])])
        self.assertEqual(len(json.loads(out["native_matrix"])["include"]), 5)

    def test_script_tests_also_run_the_checks(self):
        out = scope_for(["scripts/tests/test_ci_scope.py"]).outputs()
        self.assertEqual({key for key, value in out.items() if value == "true"}, {"scripts", "checks"})

    def test_platform_detectors_need_code(self):
        # The detectors only run for code; a stray answer for a docs change adds no platform.
        scope = scope_for(["docs/a.md"], macos=True, windows=["x"])
        self.assertFalse(scope.macos or scope.windows)

    def test_full_paths_run_everything(self):
        scope = scope_for(["docs/a.md", ".github/workflows/ci.yml", "src/a.zig"])
        out = scope.outputs()
        self.assertEqual(out["full"], "true")
        for key in ("checks", "code", "macos", "windows", "native", "benchmarks", "scripts"):
            self.assertEqual(out[key], "true", key)
        self.assertEqual(len(json.loads(out["unit_platforms"])), 3)

    def test_native_packaging_builds_every_target(self):
        scope = scope_for(["include/fx.h"])
        out = scope.outputs()
        self.assertEqual(out["code"], "false")
        self.assertEqual(len(json.loads(out["native_matrix"])["include"]), 5)

    def test_benchmarks_run_the_unit_tests(self):
        # `zig build test` (unit shard 0) runs the benchmarks' own tests.
        out = scope_for(["benchmarks/approval_review.zig"]).outputs()
        self.assertEqual(out["benchmarks"], "true")
        self.assertEqual(out["code"], "true")

    def test_events_other_than_push_and_pull_request_run_everything(self):
        env = {"GITHUB_EVENT_NAME": "workflow_dispatch", "CI_SCOPE_FULL": ""}
        with _environ(env):
            self.assertTrue(ci_scope.run().full)
        with _environ({"GITHUB_EVENT_NAME": "push", "CI_SCOPE_FULL": "release.yml runs the full suite"}):
            self.assertTrue(ci_scope.run().full)

    def test_an_unreadable_base_runs_everything(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as event:
            json.dump({"pull_request": {"base": {"sha": "0" * 40}}}, event)
        try:
            env = {"GITHUB_EVENT_NAME": "pull_request", "CI_SCOPE_FULL": "", "GITHUB_EVENT_PATH": event.name, "GITHUB_REPOSITORY": "x/y"}
            with _environ(env):
                scope = ci_scope.run()
            self.assertTrue(scope.full)
            self.assertIn("cannot decide", scope.reasons["code"][0])
        finally:
            os.unlink(event.name)


class VerifiedGreenTest(unittest.TestCase):
    """`verified_green` with the GitHub API answered from a table."""

    def check(self, answers):
        calls = []

        def api(path):
            calls.append(path)
            for prefix, answer in answers.items():
                if path.startswith(prefix):
                    return answer
            raise AssertionError(f"unexpected call {path}")

        saved = ci_scope.api
        ci_scope.api = api
        try:
            return ci_scope.verified_green("o/fx", "a" * 40), calls
        finally:
            ci_scope.api = saved

    CI = "/repos/o/fx/actions/workflows/ci.yml/runs"
    RELEASE = "/repos/o/fx/actions/workflows/release.yml/runs"
    JOBS = "/repos/o/fx/actions/runs/7/jobs"

    def test_a_push_run_of_ci_counts(self):
        green, calls = self.check({self.CI: {"workflow_runs": [{"event": "push"}]}})
        self.assertTrue(green)
        self.assertIn("head_sha=" + "a" * 40, calls[0])
        self.assertIn("status=success", calls[0])

    def test_a_pull_request_run_does_not_count(self):
        green, _ = self.check({self.CI: {"workflow_runs": [{"event": "pull_request"}]}, self.RELEASE: {"workflow_runs": []}})
        self.assertFalse(green)

    def release(self, steps):
        jobs = {"jobs": [{"name": "tests / CI result", "conclusion": "success", "steps": steps}]}
        return self.check({self.CI: {"workflow_runs": []}, self.RELEASE: {"workflow_runs": [{"id": 7}]}, self.JOBS: jobs})[0]

    def test_a_release_counts_only_with_its_full_suite(self):
        self.assertTrue(self.release([{"name": "Full suite passed", "conclusion": "success"}]))
        self.assertFalse(self.release([{"name": "Full suite passed", "conclusion": "skipped"}]))
        self.assertFalse(self.release([]))

    def test_an_unverified_base_runs_everything(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as event:
            json.dump({"pull_request": {"base": {"sha": "b" * 40}}}, event)
        saved = ci_scope.api
        ci_scope.api = lambda path: {"workflow_runs": []}
        try:
            env = {"GITHUB_EVENT_NAME": "pull_request", "CI_SCOPE_FULL": "", "GITHUB_EVENT_PATH": event.name, "GITHUB_REPOSITORY": "o/fx"}
            with _environ(env):
                scope = ci_scope.run()
        finally:
            ci_scope.api = saved
            os.unlink(event.name)
        self.assertTrue(scope.full)
        self.assertIn("has not passed", scope.reasons["code"][0])


class WindowsPathsTest(unittest.TestCase):
    def test_smoke_and_session_store_paths_run_windows(self):
        for path in ("src/main.zig", "src/acp/server.zig", "src/core/execution/a.zig", "tests/tla/session_manager/trace/hooks_surface_test.zig", "tests/fuzz/targets.json"):
            with self.subTest(path=path):
                self.assertTrue(ci_scope._matches(path, ci_scope.WINDOWS_PATHS))
        self.assertFalse(ci_scope._matches("src/ui/chat.zig", ci_scope.WINDOWS_PATHS))

    def test_non_zig_paths_need_no_detector(self):
        reasons = ci_scope.windows_reasons("x", "y", ["tests/fuzz/corpus/a/1", "docs/a.md"])
        self.assertEqual(len(reasons), 1)
        self.assertIn("tests/fuzz/corpus/a/1", reasons[0])


class WindowsTestsFileTest(unittest.TestCase):
    def test_every_filter_names_a_test(self):
        lines = (REPO_ROOT / ci_scope.WINDOWS_TESTS).read_text(encoding="utf-8").splitlines()
        filters = [line.strip() for line in lines if line.strip() and not line.startswith("#")]
        self.assertTrue(filters)
        names = []
        test_line = re.compile(r'^\s*test\s+"((?:[^"\\]|\\.)*)"', re.MULTILINE)
        for path in (REPO_ROOT / "src").rglob("*.zig"):
            names += test_line.findall(path.read_text(encoding="utf-8", errors="surrogateescape"))
        for flt in filters:
            with self.subTest(filter=flt):
                self.assertTrue(any(flt in name for name in names), f"{flt!r} matches no test")

    def test_files_found(self):
        found = ci_scope.windows_test_files()
        self.assertIn("src/core/execution/unified_exec.zig", found)
        self.assertIn("src/core/auth/provider_setup.zig", found)


class WorkflowTest(unittest.TestCase):
    def jobs(self):
        text = CI_YML.read_text(encoding="utf-8")
        body = text[text.index("\njobs:\n") :]
        return re.findall(r"^  ([A-Za-z][\w-]*):\n", body, re.MULTILINE), text

    def test_every_job_is_gated_by_the_scope_and_counted_in_the_result(self):
        jobs, text = self.jobs()
        self.assertIn("scope", jobs)
        self.assertIn("result", jobs)
        result = re.search(r"^  result:\n(?:    .*\n)*?    needs: \[([^\]]*)\]", text, re.MULTILINE)
        self.assertIsNotNone(result)
        needed = {name.strip() for name in result.group(1).split(",")}
        for job in jobs:
            if job in ("scope", "result"):
                continue
            with self.subTest(job=job):
                self.assertIn(job, needed, "the CI result job must wait for every job")
                block = re.search(rf"^  {re.escape(job)}:\n((?:(?:    .*)?\n)*)", text, re.MULTILINE).group(1)
                self.assertRegex(block, r"(?m)^    if: needs\.scope\.outputs\.\w+ == 'true'$")

    def test_scope_outputs_are_the_scripts_outputs(self):
        _, text = self.jobs()
        block = text[text.index("  scope:\n") : text.index("\n  checks:\n")]
        declared = set(re.findall(r"^      (\w+): \$\{\{ steps\.scope\.outputs\.(\w+) \}\}$", block, re.MULTILINE))
        self.assertEqual({a for a, b in declared if a == b}, {a for a, _ in declared})
        self.assertEqual({a for a, _ in declared}, set(ci_scope.Scope().outputs()) - {"base"})


def _git(repo, *args):
    subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True, env={**os.environ, **GIT_ENV})


GIT_ENV = {
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@example.com",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@example.com",
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_SYSTEM": os.devnull,
}


class _environ:
    def __init__(self, values):
        self.values = values

    def __enter__(self):
        self.saved = {key: os.environ.get(key) for key in self.values}
        os.environ.update(self.values)

    def __exit__(self, *exc):
        for key, value in self.saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


class WindowsPlatformCodeTest(unittest.TestCase):
    """`zig_platform_code.decide` with the Windows platform, on a real diff."""

    def change(self, before, after, name="src/a.zig"):
        with tempfile.TemporaryDirectory() as repo:
            _git(repo, "init", "-q")
            path = pathlib.Path(repo) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(before)
            _git(repo, "add", "-A")
            _git(repo, "commit", "-q", "-m", "a")
            path.write_text(after)
            _git(repo, "commit", "-q", "-am", "b")
            cwd = os.getcwd()
            os.chdir(repo)
            try:
                return (
                    zig_platform_code.decide("HEAD~1", "HEAD", name, zig_platform_code.WINDOWS),
                    zig_platform_code.decide("HEAD~1", "HEAD", name, zig_platform_code.MACOS),
                )
            finally:
                os.chdir(cwd)

    def test_windows_branch_counts_for_windows_only(self):
        before = 'const builtin = @import("builtin");\nfn f() u8 {\n    if (builtin.os.tag == .windows) return 1;\n    return 2;\n}\n'
        after = before.replace("return 1", "return 3")
        windows, macos = self.change(before, after)
        self.assertIsNotNone(windows)
        self.assertIsNone(macos)

    def test_macos_branch_counts_for_macos_only(self):
        before = 'const builtin = @import("builtin");\nfn f() u8 {\n    if (builtin.os.tag == .macos) return 1;\n    return 2;\n}\n'
        after = before.replace("return 1", "return 3")
        windows, macos = self.change(before, after)
        self.assertIsNone(windows)
        self.assertIsNotNone(macos)

    def test_linux_branch_counts_for_both(self):
        before = 'const builtin = @import("builtin");\nfn f() u8 {\n    if (builtin.os.tag == .linux) return 1;\n    return 2;\n}\n'
        after = before.replace("return 1", "return 3")
        windows, macos = self.change(before, after)
        self.assertIsNotNone(windows)
        self.assertIsNotNone(macos)

    def test_windows_api_and_names(self):
        before = 'const std = @import("std");\nfn f() void {}\n'
        after = 'const std = @import("std");\nfn f() void {\n    _ = std.os.windows.kernel32;\n}\n'
        windows, _ = self.change(before, after)
        self.assertIsNotNone(windows)
        after = 'const std = @import("std");\nfn f() void {\n    windowsConsole();\n}\n'
        windows, _ = self.change(before, after)
        self.assertIsNotNone(windows)

    def test_plain_code_and_window_words_do_not_count(self):
        before = 'fn f() u8 {\n    return 1;\n}\nfn windowSize() u8 {\n    return 1;\n}\n'
        after = 'fn f() u8 {\n    return 2;\n}\nfn windowSize() u8 {\n    return 2;\n}\n'
        windows, macos = self.change(before, after)
        self.assertIsNone(windows)
        self.assertIsNone(macos)

    def test_a_tag_passed_as_data_does_not_count(self):
        before = 'fn f() void {\n    g(.windows);\n}\n'
        after = 'fn f() void {\n    g(.windows);\n    g(.windows);\n}\n'
        windows, _ = self.change(before, after)
        self.assertIsNone(windows)

    def test_windows_named_file_counts_whole(self):
        windows, macos = self.change("fn f() void {}\n", "fn f() void {}\nfn g() void {}\n", name="src/windows_console.zig")
        self.assertIsNotNone(windows)
        self.assertIsNone(macos)

    def test_cli_platform_flag(self):
        result = subprocess.run(
            [sys.executable, "-m", "scripts.zig_platform_code", "--platform", "bogus", "a", "b"],
            cwd=REPO_ROOT,
            input=b"",
            capture_output=True,
        )
        self.assertEqual(result.returncode, 2)


if __name__ == "__main__":
    unittest.main()
