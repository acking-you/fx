"""Tests for the weighted unit test shards (fork(byok)).

Run: python3 -m unittest -v scripts.tests.test_unit_test_weights
"""

from __future__ import annotations

import json
import pathlib
import tempfile
import unittest

from scripts import unit_test_shards as shards
from scripts import unit_test_times


class WeightsFileTest(unittest.TestCase):
    def test_the_weights_file_names_groups_that_exist(self):
        seconds = shards.load_weights()
        self.assertTrue(seconds)
        # A group that no longer exists weighs nothing; most should exist,
        # or the file was written for another grouping.
        groups = {shards.group_of(namespace) for namespace in shards.test_files()}
        self.assertGreater(len(set(seconds) & groups), len(seconds) // 2, "regenerate scripts/unit_test_weights.json")

    def test_the_real_split_is_valid(self):
        files = shards.test_files()
        self.assertEqual(shards.problems(files, 4, None, shards.load_weights()), [])

    def test_a_missing_file_weighs_nothing(self):
        self.assertEqual(shards.load_weights(pathlib.Path("/nonexistent/weights.json")), {})

    def test_a_bad_file_is_refused(self):
        for content in ('{"seconds": {"a/b": -1}}', '{"seconds": []}', '{"seconds": {"a/b": "1"}}', "[]"):
            with self.subTest(content=content), tempfile.TemporaryDirectory() as folder:
                path = pathlib.Path(folder) / "w.json"
                path.write_text(content)
                with self.assertRaises(ValueError):
                    shards.load_weights(path)


class WeightedPlanTest(unittest.TestCase):
    files = {"ui/slow": 10, "ui/a": 100, "ui/b": 100, "ui/c": 100, "ui/d": 100}

    def test_without_seconds_the_split_counts_tests(self):
        plan = shards.plan(self.files, 2)
        self.assertEqual(sorted(len(shard) for shard in plan), [2, 3])

    def test_a_slow_group_gets_a_shard_to_itself(self):
        plan = shards.plan(self.files, 4, {"ui/slow": 1000})
        self.assertIn(["ui/slow"], plan)
        self.assertNotEqual(plan[0], ["ui/slow"], "shard 0 starts with the session manager's share")

    def test_shard_zero_starts_heavier(self):
        plan = shards.plan({"ui/a": 1, "ui/b": 1}, 2, {})
        self.assertEqual(plan[0], [])
        self.assertEqual(plan[1], ["ui/a", "ui/b"])


class TimesTest(unittest.TestCase):
    def test_weights_add_up_by_group_and_drop_small_groups(self):
        files = shards.test_files()
        namespace = next(ns for ns in sorted(files) if ns.startswith("core/workspace/"))
        prefix = shards.test_name_prefix(namespace)
        with tempfile.NamedTemporaryFile("w", suffix=".tsv", delete=False) as times:
            times.write(f"2.5\tpass\t{prefix}one\n1.5\tskip\t{prefix}two\n0.2\tpass\tmain.test.fast\n")
        try:
            result = unit_test_times.weights(times.name)
        finally:
            pathlib.Path(times.name).unlink()
        self.assertEqual(result["seconds"], {shards.group_of(namespace): 4.0})
        json.dumps(result)


if __name__ == "__main__":
    unittest.main()
