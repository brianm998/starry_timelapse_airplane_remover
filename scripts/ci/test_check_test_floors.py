#!/usr/bin/env python3
"""Tests scripts/ci/check_test_floors.py on a fixture tree."""
import contextlib
import io
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_test_floors as floors  # noqa: E402

TOML = """[suite.test-a]
min_tests = 98 # floor
[suite.test-b]
level = "t1"
min_tests = 1
[impact]
"x/**" = []
"""
GATE = """      scripts/ci/prove-tests-ran.sh a.log 392 8 "Linux daemon"
      [ "$n" -ge 700 ] || exit 1
"""


class CheckTestFloors(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / ".mason").mkdir()
        (self.root / ".github/workflows").mkdir(parents=True)
        (self.root / ".mason/mason.toml").write_text(TOML)
        (self.root / ".github/workflows/pr-gate.yml").write_text(GATE)

    def run_script(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = floors.main(["--root", str(self.root), *args])
        return code, {line.split("  ")[0]: line for line in out.getvalue().splitlines()}

    def test_five_percent_either_way(self):
        self.assertFalse(floors.is_stale(95, 100))
        self.assertTrue(floors.is_stale(94, 100))
        self.assertFalse(floors.is_stale(100, 100))
        self.assertTrue(floors.is_stale(101, 100))
        self.assertTrue(floors.is_stale(1, 2))

    def test_marks_a_stale_floor(self):
        code, lines = self.run_script("--count", "test-a=100", "--count", "test-b=80")
        self.assertEqual(code, 1)
        self.assertNotIn("STALE", lines["test-a"])
        self.assertIn("STALE", lines["test-b"])
        self.assertIn("no count", lines["pr-gate:desktop"])

    def test_passes_when_every_counted_floor_is_close(self):
        code, lines = self.run_script("--count", "test-a=100")
        self.assertEqual(code, 0, lines)

    def test_reads_pr_gate_logs_and_takes_the_smaller_desktop_job(self):
        one, two = self.root / "1.log", self.root / "2.log"
        one.write_text('echo "desktop: $n tests"\nZ desktop: 900 tests, 0 skipped\n'
                       "Z Linux daemon: 400 tests executed, 3 skipped (floor 392, skip ceiling 8)\n")
        two.write_text("Z desktop: 710 tests, 0 skipped\n")
        code, lines = self.run_script("--log", str(two), "--log", str(one))
        self.assertEqual(code, 0, lines)
        self.assertIn("710", lines["pr-gate:desktop"])
        self.assertIn("400", lines["pr-gate:Linux daemon"])

    def test_reads_the_median_recent_green_from_mason(self):
        path = self.root / "store.db"
        db = sqlite3.connect(path)
        db.execute("create table suite_green (project text, suite text, executed int, at_ms int)")
        db.executemany("insert into suite_green values (?, 'test-a', ?, ?)",
                       [("star", 500, i) for i in range(20)] + [("star", 100, i) for i in range(20, 28)]
                       + [("star", 3, 28), ("star", 130, 29)] + [("other", 900, i) for i in range(30, 40)])
        db.commit()
        db.close()
        # the 500s are older than the last ten, the 3 is a narrowed run, the 130 a branch adding
        # tests, the 900s another project's
        self.assertEqual(floors.db_counts(path), {"test-a": 100})

    def test_refuses_an_unknown_name(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self.run_script("--count", "test-z=3")

    def test_finds_every_floor_of_this_tree(self):
        root = Path(__file__).resolve().parents[2]
        toml = (root / ".mason/mason.toml").read_text()
        self.assertEqual(len(floors.mason_floors(toml)), toml.count("\nmin_tests = "))
        gate = floors.pr_gate_floors((root / ".github/workflows/pr-gate.yml").read_text())
        self.assertEqual(sorted(gate), ["pr-gate:Linux StarCore", "pr-gate:Linux StarCpp",
                                        "pr-gate:Linux daemon", "pr-gate:desktop", "pr-gate:macOS StarCore"])
        self.assertNotIn(1, floors.mason_floors(toml).values())


if __name__ == "__main__":
    unittest.main()
