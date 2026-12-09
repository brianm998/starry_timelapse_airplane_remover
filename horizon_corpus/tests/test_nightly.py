# SPDX-License-Identifier: GPL-3.0-or-later
"""horizon_corpus/nightly.py with the mason CLI and the eval stubbed: temp corpus roots and git repos only."""

from __future__ import annotations

import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import baseline
import nightly

DATE = "2026-12-01"


def row(
    sample: str,
    precision: str = "exact",
    tags: list[str] | None = None,
    path: str = "per-frame",
    **metrics: float,
) -> dict[str, Any]:
    if precision == "approximate":
        values = {"sky_miss_pct": 0.0, "ground_leak_pct": 0.0}
    else:
        values = {"mean_error_pct": 0.0, "p95_error_pct": 0.0, "signed_mean_pct": 0.0}
    values.update(metrics)
    return {
        "id": sample,
        "path": path,
        "precision": precision,
        "category": f"stationary/{path}/{precision}",
        "tags": tags or [],
        "metrics": values,
    }


def high(sample: str, error: float = 2.0, tags: list[str] | None = None) -> dict[str, Any]:
    return row(sample, tags=tags, mean_error_pct=error, p95_error_pct=error * 2, signed_mean_pct=-error)


def results(rows: list[dict[str, Any]]) -> dict[str, Any]:
    return {"schema": 1, "splits": {"dev": {"samples": rows}}}


class FirstFitTests(unittest.TestCase):
    def first_fit(self, sample: str, version: str, error: float, frames: int = 1) -> dict[str, Any]:
        r = row(sample, path="first-fit", mean_error_pct=error, p95_error_pct=error * 2, columns_off_pct=50.0)
        r.update(star_versions=[version], frame_count=frames)
        return r

    # A4
    def test_first_fit_rows_form_no_cluster(self) -> None:
        metrics = {"mean_error_pct": 9.0, "p95_error_pct": 9.0, "signed_mean_pct": -9.0}
        self.assertEqual(nightly.failure_modes("exact", metrics, "first-fit"), [])
        self.assertEqual(nightly.clusters_of(results([self.first_fit("a", "1.0.0", 9.0)])), [])

    def test_report_has_a_table_per_star_version(self) -> None:
        rows = [self.first_fit("a", "1.0.0", 2.0, 2), self.first_fit("b", "1.0.0", 4.0, 1),
                self.first_fit("c", "1.1.0", 1.0)]
        text = nightly.report_text("sha", "s", [], Path("r/2026-12-01"), results(rows))
        self.assertIn("## User correction (first fit)", text)
        self.assertIn("| 1.0.0 | 2 | 3 | 3.000 | 6.000 | 50.000 |", text)
        self.assertIn("| 1.1.0 | 1 | 1 | 1.000 | 2.000 | 50.000 |", text)

    def test_report_leaves_the_section_out_without_first_fit_rows(self) -> None:
        text = nightly.report_text("sha", "s", [], Path("r/2026-12-01"), results([high("a")]))
        self.assertNotIn("first fit", text)


class ClusterTests(unittest.TestCase):
    def test_exact_modes_and_thresholds(self) -> None:
        cases = [
            ((1.0, 3.0, -1.0), []),
            ((1.01, 0.0, -1.01), ["line-too-high"]),
            ((1.01, 0.0, 1.01), ["line-too-low"]),
            ((1.0, 3.01, -1.0), ["local-spikes"]),
            ((0.1, 9.0, 0.05), ["local-spikes"]),
            ((2.0, 9.0, 0.0), ["local-spikes"]),
        ]
        for (mean, p95, signed), expected in cases:
            metrics = {"mean_error_pct": mean, "p95_error_pct": p95, "signed_mean_pct": signed}
            self.assertEqual(nightly.failure_modes("exact", metrics), expected, metrics)

    def test_approximate_modes_and_thresholds(self) -> None:
        cases = [
            ((2.0, 2.0), []),
            ((2.01, 0.0), ["sky-miss"]),
            ((0.0, 2.01), ["ground-leak"]),
            ((5.0, 5.0), ["sky-miss", "ground-leak"]),
        ]
        for (miss, leak), expected in cases:
            metrics = {"sky_miss_pct": miss, "ground_leak_pct": leak}
            self.assertEqual(nightly.failure_modes("approximate", metrics), expected, metrics)

    def test_clusters_by_precision_mode_and_tag(self) -> None:
        document = results(
            [
                high("a", tags=["clouds", "snow"]),
                high("b", tags=["clouds"]),
                row("c", mean_error_pct=2.0, p95_error_pct=4.0, signed_mean_pct=2.0),
                row("d", "approximate", ["trees"], sky_miss_pct=3.0, ground_leak_pct=4.0),
                row("fine", mean_error_pct=0.5),
                row("new", "unreviewed", mean_error_pct=50.0, p95_error_pct=50.0),
            ]
        )
        document["splits"]["holdout"] = {"samples": [high("secret")]}
        found = {c.key: c.ids for c in nightly.clusters_of(document)}
        self.assertEqual(
            found,
            {
                "exact/line-too-high/clouds": ["a", "b"],
                "exact/line-too-high/snow": ["a"],
                "exact/line-too-low/untagged": ["c"],
                "approximate/sky-miss/trees": ["d"],
                "approximate/ground-leak/trees": ["d"],
            },
        )

    def test_order_is_distinct_samples_then_error_then_key(self) -> None:
        both_paths = [high("twice", 9.0, ["x"]), dict(high("twice", 9.0, ["x"]), path="temporal")]
        rows = both_paths + [
            high("a", 2.0, ["two"]),
            high("b", 2.0, ["two"]),
            high("c", 5.0, ["big"]),
            high("d", 5.0, ["also-big"]),
        ]
        self.assertEqual(
            [c.tag for c in nightly.clusters_of(results(rows))], ["two", "x", "also-big", "big"]
        )

    def test_another_schema_is_an_error(self) -> None:
        with self.assertRaises(nightly.Failure):
            nightly.clusters_of({"schema": 2})

    def test_globs(self) -> None:
        def selected(path: str) -> bool:
            return any(nightly.matches(g, path) for g in nightly.CODE_GLOBS)

        self.assertTrue(selected("horizon_test_bench/corpus/manifest.json"))
        self.assertTrue(selected("StarCore/Sources/StarCore/Horizon.swift"))
        self.assertTrue(selected("StarCpp/Sources/StarCpp/RandomWalkerHorizon.cpp"))
        self.assertFalse(selected("StarCore/Sources/StarCore/Config.swift"))
        self.assertFalse(selected("StarCore/Sources/StarCore/sub/Horizon.swift"))

    def test_the_detection_files_exist(self) -> None:
        for path in nightly.DETECTION_FILES:
            self.assertTrue((nightly.REPO / path).is_file(), path)


class FakeMason:
    def __init__(self) -> None:
        self.added: list[dict[str, Any]] = []
        self.states: dict[int, str] = {}
        self.fail_add_after: int | None = None

    def __call__(self, args: list[str]) -> str:
        if args[:2] == ["task", "show"]:
            assert args[3:] == ["--json"], args
            return json.dumps({"state": self.states[int(args[2])]})
        assert args[:2] == ["task", "add"], args
        if self.fail_add_after is not None and len(self.added) >= self.fail_add_after:
            raise nightly.Failure("mason task add exited 1: no daemon")
        body = Path(args[args.index("--body-file") + 1]).read_text(encoding="utf-8")
        task = 100 + len(self.added)
        self.added.append({"task": task, "title": args[2], "args": args, "body": body})
        self.states[task] = "proposed" if "--proposed" in args else "queued"
        return json.dumps({"task": task})


class RunTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        base = Path(directory.name).resolve()
        self.repo = base / "repo"
        self.root = base / "corpus"
        self.root.mkdir()
        clean = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        patched = mock.patch.dict(os.environ, clean, clear=True)
        patched.start()
        self.addCleanup(patched.stop)
        self.repo.mkdir()
        self.git("init", "-q")
        self.manifest([])
        self.first = self.commit("manifest")
        self.mason = FakeMason()
        self.seed: dict[str, list[int]] = {}
        seeded = mock.patch.object(nightly, "SEED_HISTORY", self.seed)
        seeded.start()
        self.addCleanup(seeded.stop)
        self.rows: list[dict[str, Any]] = []
        self.evaluations = 0

    def git(self, *args: str) -> str:
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
        done = subprocess.run(
            ["git", "-C", str(self.repo), *identity, *args], check=True, capture_output=True, text=True
        )
        return done.stdout.strip()

    def commit(self, name: str) -> str:
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "--no-verify", "-m", name)
        return self.git("rev-parse", "HEAD")

    def change(self, path: str) -> str:
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("changed\n")
        return self.commit(path)

    def manifest(self, ids: list[str]) -> None:
        path = self.repo / nightly.MANIFEST
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"schema": 1, "samples": [{"id": i} for i in ids]}))

    def accept(self, sample: str, kind: str = "moving") -> None:
        folder = self.root / "corpus" / kind / sample
        folder.mkdir(parents=True)
        (folder / "submission.json").write_text("{}")

    def evaluate(self, out: Path) -> None:
        self.evaluations += 1
        (out / "overlays" / "stationary_per-frame_exact").mkdir(parents=True, exist_ok=True)
        (out / "results.json").write_text(json.dumps(results(self.rows)))
        (out / "summary.md").write_text("# Horizon corpus evaluation\n")
        (out / "overlays" / "stationary_per-frame_exact" / "01-a.png").write_bytes(b"png")

    def nightly(self, env: dict[str, str], date: str, mason: Any, evaluate: Any) -> nightly.Nightly:
        return nightly.Nightly(self.repo, self.root, env, date, mason, evaluate)

    def run_eval_mode(self, base: str | None = None, last: str = "", date: str = DATE, mason: Any = None) -> None:
        env = {"MASON_BASE_SHA": base or self.first, "MASON_LAST_SUCCESS_SHA": last}
        with contextlib.redirect_stdout(io.StringIO()):
            self.nightly(env, date, mason or self.no_mason, self.evaluate).run_eval()

    def run_file_mode(self) -> None:
        def no_build(out: Path) -> None:
            raise AssertionError("file mode must not build")

        with contextlib.redirect_stdout(io.StringIO()):
            self.nightly({}, "2099-01-01", self.mason, no_build).run_file()

    @staticmethod
    def no_mason(args: list[str]) -> str:
        raise AssertionError(f"eval mode called mason {args}")

    def run_nightly(self, base: str | None = None, last: str = "", date: str = DATE) -> None:
        """Both schedules in turn: the eval on a node, then the filing on the coordinator."""
        self.run_eval_mode(base, last, date)
        self.run_file_mode()

    def filed(self) -> dict[str, int]:
        return json.loads((self.root / "reports/filed.json").read_text())

    # A2

    def test_files_the_two_largest_clusters_as_proposals(self) -> None:
        self.rows = [
            high("a", 2.0, ["big"]),
            high("b", 2.0, ["big"]),
            high("c", 9.0, ["worse"]),
            high("d", 3.0, ["third"]),
        ]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)
        self.assertEqual(
            self.filed(), {"exact/line-too-high/big": 100, "exact/line-too-high/worse": 101}
        )
        for added in self.mason.added:
            args = added["args"]
            self.assertEqual(args[:2], ["task", "add"])
            self.assertEqual(args[args.index("--project") + 1], "star")
            self.assertIn("--proposed", args)
            self.assertNotIn("--explored", args)
            self.assertIn("--json", args)
            self.assertLessEqual(len(added["title"]), 200)
            headings = [line for line in added["body"].splitlines() if line.startswith("#")]
            self.assertIn("## Acceptance criteria", headings)
            for heading in headings:
                for word in ("approach", "plan", "implementation", "how"):
                    self.assertNotIn(word, heading.lower())
            self.assertIn("test-horizon-corpus", added["body"])
            self.assertIn(nightly.DETECTION_FILES[0], added["body"])
        self.assertIn("samples: a, b.", self.mason.added[0]["body"])
        self.assertIn("mean_error_pct=2.000", self.mason.added[0]["body"])

    def test_a_cluster_with_an_open_task_gets_no_other(self) -> None:
        self.rows = [high("a", 4.0, ["one"]), high("b", 3.0, ["two"]), high("c", 2.0, ["three"])]
        self.run_nightly()
        self.run_nightly()
        # The second run passes over both open ones and files the third.
        self.assertEqual(len(self.mason.added), 3)
        self.assertEqual(self.filed()["exact/line-too-high/three"], 102)
        self.mason.states[100] = "failed"
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 3)

    def report(self) -> str:
        return (self.root / "reports" / DATE / "report.md").read_text()

    def history(self) -> dict[str, Any]:
        return json.loads((self.root / "reports/filed_history.json").read_text())

    def test_one_landed_task_may_be_refiled(self) -> None:
        self.rows = [high("a", 4.0, ["one"])]
        self.run_nightly()
        self.mason.states[100] = "landed"
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)
        entries = self.history()["signatures"]['exact/line-too-high/["a"]']
        self.assertEqual([e["task"] for e in entries], [100, 101])
        self.assertEqual(entries[0]["error"], 4.0)

    def test_two_landed_tasks_are_reported_not_filed(self) -> None:
        self.rows = [high("a", 4.0, ["one"])]
        self.run_nightly()
        self.mason.states[100] = "landed"
        self.rows = [high("a", 3.5, ["one"])]
        self.run_nightly()
        self.mason.states[101] = "landed"
        self.rows = [high("a", 3.25, ["one"])]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)
        line = next(x for x in self.report().splitlines() if "not filed" in x)
        for text in ("exact/line-too-high/one", "#100", "#101", "4.000 -> 3.500 -> now 3.250", "owner to decide"):
            self.assertIn(text, line)

    def test_a_canceled_task_is_not_refiled_but_a_new_sample_set_is(self) -> None:
        self.rows = [high("a", 4.0, ["one"])]
        self.run_nightly()
        self.mason.states[100] = "canceled"
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)
        self.assertIn("#100 canceled", self.report())
        self.rows = [high("a", 4.0, ["one"]), high("b", 4.0, ["one"])]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)

    def test_open_states_block_even_after_a_landed_task(self) -> None:
        for state in ("proposed", "queued", "deferred", "failed"):
            with self.subTest(state=state):
                self.setUp()
                self.rows = [high("a", 4.0, ["one"])]
                self.run_nightly()
                self.mason.states[100] = "landed"
                self.run_nightly()
                self.mason.states[101] = state
                self.run_nightly()
                self.assertEqual(len(self.mason.added), 2)
                self.assertIn("task #101 is still open", self.report())

    def test_blocked_clusters_do_not_use_the_quota_and_history_is_written_at_once(self) -> None:
        self.rows = [
            high("a", 5.0, ["one"]),
            high("b", 4.0, ["two"]),
            high("c", 3.0, ["three"]),
            high("d", 2.0, ["four"]),
        ]
        self.run_nightly()
        self.mason.states.update({100: "canceled", 101: "proposed"})
        self.mason.fail_add_after = 3
        with self.assertRaises(nightly.Failure):
            self.run_nightly()
        # "one" is blocked, "two" open, "three" is filed (#102) and written at once; "four" then fails.
        self.assertEqual(len(self.mason.added), 3)
        tasks = sorted(e["task"] for v in self.history()["signatures"].values() for e in v)
        self.assertEqual(tasks, [100, 101, 102])

    def seed_run(self, states: dict[int, str]) -> None:
        self.seed.update(
            {"exact/line-too-high/untagged": [1588, 1592, 1595, 1616, 1628, 1662]}
        )
        self.mason.states.update(states)
        self.rows = [high("a", 3.0)]
        self.run_nightly()

    def test_the_seeded_history_blocks_the_known_clusters(self) -> None:
        self.seed_run({n: "landed" for n in (1588, 1592, 1595, 1616, 1628, 1662)})
        self.assertEqual(self.mason.added, [])
        line = next(x for x in self.report().splitlines() if "not filed" in x)
        for n in (1588, 1592, 1595, 1616, 1628, 1662):
            self.assertIn(f"#{n}", line)
        # adopted once: another sample set is a new signature and is filed
        self.rows = [high("a", 3.0), high("b", 3.0)]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)

    def test_a_seed_with_an_open_task_blocks(self) -> None:
        states = {n: "landed" for n in (1588, 1592, 1595, 1616, 1628, 1662)}
        states[1662] = "deferred"
        self.seed_run(states)
        self.assertEqual(self.mason.added, [])
        self.assertIn("task #1662 is still open", self.report())

    def test_a_corrupt_history_is_an_error(self) -> None:
        (self.root / "reports").mkdir()
        (self.root / "reports/filed_history.json").write_text("{")
        self.rows = [high("a")]
        with self.assertRaises(baseline.Failure):
            self.run_nightly()

    def test_clusters_differing_only_by_tag_are_one_task(self) -> None:
        self.rows = [high("a", 2.0, ["clouds", "snow"]), high("b", 2.0, ["clouds", "snow"])]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)
        self.assertIn("tags clouds, snow", self.mason.added[0]["title"])
        self.assertEqual(self.filed(), {"exact/line-too-high/clouds": 100, "exact/line-too-high/snow": 100})
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)

    def test_a_merged_cluster_uses_one_place_of_the_run(self) -> None:
        self.rows = [
            high("a", 2.0, ["x", "y"]),
            high("b", 2.0, ["x", "y"]),
            high("c", 1.5, ["other"]),
            high("d", 1.4, ["third"]),
        ]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)

    def test_a_tag_added_after_filing_gets_no_second_task(self) -> None:
        self.rows = [high("a", 2.0, ["clouds"])]
        self.run_nightly()
        self.rows = [high("a", 2.0, ["clouds", "snow"])]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)
        self.assertEqual(self.filed()["exact/line-too-high/snow"], 100)
        self.rows = [high("a", 2.0, ["fog"])]
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)
        self.mason.states[100] = "landed"
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 2)

    def test_other_mode_or_samples_get_their_own_tasks(self) -> None:
        self.rows = [
            high("a", 2.0, ["t"]),
            high("b", 2.0, ["t", "u"]),
            row("c", mean_error_pct=2.0, p95_error_pct=4.0, signed_mean_pct=2.0, tags=["t"]),
        ]
        self.run_nightly()
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 3)

    def test_a_tag_cannot_add_a_heading(self) -> None:
        self.rows = [high("a", tags=["x\n## Approach"])]
        self.run_nightly()
        self.assertNotIn("\n## Approach", self.mason.added[0]["body"])

    # A3

    def test_a_first_run_evaluates_and_unchanged_inputs_skip(self) -> None:
        self.run_nightly()
        self.assertEqual(self.evaluations, 1)
        self.run_nightly(last=self.first)
        self.assertEqual(self.evaluations, 1)
        other = self.change("cli/main.swift")
        state = (self.root / "reports/state.json").read_text()
        self.run_nightly(base=other, last=self.first)
        self.assertEqual(self.evaluations, 1)
        self.assertEqual((self.root / "reports/state.json").read_text(), state)

    def test_no_last_success_evaluates(self) -> None:
        self.run_nightly()
        self.run_nightly()
        self.assertEqual(self.evaluations, 2)

    def test_a_horizon_or_manifest_change_evaluates(self) -> None:
        self.run_nightly()
        code = self.change("StarCore/Sources/StarCore/Horizon.swift")
        self.run_nightly(base=code, last=self.first)
        self.assertEqual(self.evaluations, 2)
        self.manifest(["z"])
        listed = self.commit("manifest")
        self.run_nightly(base=listed, last=code)
        self.assertEqual(self.evaluations, 3)

    def test_a_horizon_file_moved_away_evaluates(self) -> None:
        old = self.change("StarCore/Sources/StarCore/Horizon.swift")
        self.run_nightly(base=old)
        self.git("mv", "StarCore/Sources/StarCore/Horizon.swift", "StarCore/Sources/StarCore/Line.swift")
        moved = self.commit("move")
        self.run_nightly(base=moved, last=old)
        self.assertEqual(self.evaluations, 2)

    def test_a_new_corpus_folder_evaluates_once(self) -> None:
        self.run_nightly()
        self.accept("a")
        self.run_nightly(last=self.first)
        self.run_nightly(last=self.first)
        self.assertEqual(self.evaluations, 2)

    def test_a_failed_diff_evaluates(self) -> None:
        self.run_nightly()
        self.run_nightly(last="0" * 40)
        self.assertEqual(self.evaluations, 2)

    # A4

    def test_unlanded_submissions_get_exactly_one_landing_task(self) -> None:
        self.manifest(["landed"])
        self.first = self.commit("landed")
        self.accept("landed")
        self.accept("new-moving")
        self.accept("new-still", "stationary")
        (self.root / "corpus/moving/half-copied").mkdir()
        self.run_nightly()
        self.run_nightly()
        self.assertEqual(len(self.mason.added), 1)
        added = self.mason.added[0]
        self.assertEqual(added["title"], "Land horizon corpus additions: new-moving, new-still")
        self.assertNotIn("--proposed", added["args"])
        self.assertNotIn("--explored", added["args"])
        self.assertIn(str(self.repo / nightly.MANIFEST), added["body"])
        self.assertIn("horizon_corpus/update_baseline.sh", added["body"])
        self.assertEqual(self.filed(), {"landing": 100})

    def test_the_landing_body_names_the_main_checkouts_manifest(self) -> None:
        worktree = self.repo.parent / "worktree"
        self.git("worktree", "add", "-q", "--detach", str(worktree))
        main = self.repo
        self.repo = worktree
        self.accept("n" * 150)
        self.accept("m" * 150)
        self.run_nightly()
        added = self.mason.added[0]
        self.assertIn(str(main / nightly.MANIFEST), added["body"])
        self.assertEqual(len(added["title"]), 200)

    # A5

    def test_the_report_and_overlays_are_written_under_the_dated_folder(self) -> None:
        self.rows = [high("a"), high("b")]
        stale = self.root / "reports" / DATE / "overlays" / "old.png"
        stale.parent.mkdir(parents=True)
        stale.write_bytes(b"old")
        self.run_nightly()
        report = self.root / "reports" / DATE
        text = (report / "report.md").read_text()
        overlay = report / "overlays/stationary_per-frame_exact/01-a.png"
        self.assertEqual(overlay.read_bytes(), b"png")
        self.assertFalse(stale.exists())
        self.assertTrue((report / "results.json").is_file())
        for expected in (self.first, "# Horizon corpus evaluation", "exact/line-too-high/untagged", str(overlay)):
            self.assertIn(expected, text)
        self.assertIn("proposed task #100", text)
        body = self.mason.added[0]["body"]
        self.assertIn(str(overlay), body)
        self.assertTrue(re.search(r"- b \(per-frame path\).*overlay: no overlay", body))

    # A7

    def assert_main_fails(self, expected: str, mode: str = "file") -> None:
        out = io.StringIO()
        env = {"STAR_HORIZON_CORPUS": str(self.root), "MASON_BIN": "/nonexistent/mason"}
        patches = (mock.patch.dict(os.environ, env), mock.patch.object(nightly, "REPO", self.repo))
        with patches[0], patches[1], contextlib.redirect_stdout(out):
            self.assertEqual(nightly.main([mode]), 1)
        self.assertIn("HORIZON-NIGHTLY-ERROR", out.getvalue())
        self.assertIn(expected, out.getvalue())
        self.assertFalse((self.root / "reports/state.json").exists())

    def test_a_missing_corpus_root_fails(self) -> None:
        self.root = self.root / "missing"
        self.assert_main_fails("root does not exist", "eval")
        self.assert_main_fails("root does not exist", "file")
        self.assertFalse(self.root.exists())

    def test_a_failing_mason_call_fails(self) -> None:
        self.accept("a")
        self.assert_main_fails("/nonexistent/mason", "file")

    def test_an_eval_that_cannot_run_fails(self) -> None:
        # The manifest lists no samples, so the real eval stops at its preflight.
        self.assert_main_fails("lists no samples", "eval")

    def test_a_failing_eval_writes_no_state(self) -> None:
        def broken(out: Path) -> None:
            raise subprocess.CalledProcessError(1, "run_eval.sh")

        self.evaluate = broken  # type: ignore[method-assign]
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_nightly()
        self.assertFalse((self.root / "reports/state.json").exists())
        self.assertFalse((self.root / "reports" / DATE / nightly.MARKER).exists())

    def test_a_failed_filing_keeps_the_filed_ones_and_writes_no_state(self) -> None:
        self.rows = [high("a", 4.0, ["one"]), high("b", 3.0, ["two"])]
        self.mason.fail_add_after = 1
        with self.assertRaises(nightly.Failure):
            self.run_nightly()
        self.assertEqual(self.filed(), {"exact/line-too-high/one": 100})
        self.assertFalse((self.root / "reports/state.json").exists())

    def test_a_corrupt_filed_json_is_an_error(self) -> None:
        (self.root / "reports").mkdir()
        (self.root / "reports/filed.json").write_text("{")
        self.run_eval_mode()  # the eval never reads filed.json
        with self.assertRaises(baseline.Failure):
            self.run_file_mode()
        self.assertEqual(self.mason.added, [])


class ModeTests(RunTests):
    """The split: eval on a node (no mason, marker last), file on the coordinator (no build, once per eval)."""

    def marker(self, date: str = DATE) -> Path:
        return self.root / "reports" / date / nightly.MARKER

    def test_eval_makes_no_mason_call_and_writes_the_marker_last(self) -> None:
        self.accept("a")
        self.rows = [high("a")]
        self.run_eval_mode()  # no_mason raises on any call; the landing task is not its job
        marker = json.loads(self.marker().read_text())
        self.assertEqual((marker["sha"], marker["corpus_ids"], marker["date"]), (self.first, ["a"], DATE))
        self.assertIn("completed_at", marker)
        self.assertFalse((self.root / "reports/filed.json").exists())
        self.assertFalse((self.root / "reports/state.json").exists())
        self.assertFalse((self.root / "reports" / DATE / "report.md").exists())

    def test_eval_removes_a_stale_marker_first(self) -> None:
        self.run_eval_mode()
        seen: list[bool] = []
        original = self.evaluate

        def watch(out: Path) -> None:
            seen.append(self.marker().exists())
            original(out)

        self.evaluate = watch  # type: ignore[method-assign]
        self.run_eval_mode()
        self.assertEqual(seen, [False])
        self.assertTrue(self.marker().exists())

    def test_eval_fails_fast_when_reports_is_unwritable(self) -> None:
        (self.root / "reports").write_text("a file, not a folder")
        with self.assertRaises(nightly.Failure) as caught:
            self.run_eval_mode()
        self.assertIn("cannot write", str(caught.exception))
        self.assertEqual(self.evaluations, 0)
        self.assert_main_fails("cannot write", "eval")

    def test_file_mode_without_an_eval_files_nothing(self) -> None:
        self.run_file_mode()
        self.assertEqual(self.mason.added, [])
        self.assertFalse((self.root / "reports/state.json").exists())

    def test_a_half_written_report_is_ignored(self) -> None:
        self.rows = [high("a")]
        report = self.root / "reports" / DATE
        self.evaluate(report)
        report.mkdir(exist_ok=True)
        # results and summary are there, the marker is not
        self.run_file_mode()
        self.assertEqual(self.mason.added, [])
        self.marker().write_text('{"schema": 1, "sha": "x"')  # truncated
        self.run_file_mode()
        self.marker().write_text('{"schema": 1, "sha": "x"}')  # missing keys
        self.run_file_mode()
        self.assertEqual(self.mason.added, [])
        self.assertFalse((self.root / "reports/state.json").exists())

    def test_a_marker_without_its_files_is_ignored(self) -> None:
        self.rows = [high("a")]
        self.run_eval_mode()
        (self.root / "reports" / DATE / "summary.md").unlink()
        self.run_file_mode()
        self.assertEqual(self.mason.added, [])

    def test_each_completed_eval_is_processed_once(self) -> None:
        self.rows = [high("a", 4.0, ["one"])]
        self.run_eval_mode()
        self.run_file_mode()
        self.assertEqual(len(self.mason.added), 1)
        state = json.loads((self.root / "reports/state.json").read_text())
        self.assertEqual(state["eval"]["date"], DATE)
        self.assertEqual(state["sha"], self.first)
        self.mason.states[100] = "landed"  # a second filing pass would refile it
        self.run_file_mode()
        self.assertEqual(len(self.mason.added), 1)
        self.run_eval_mode()  # a rerun has a new completed_at
        self.run_file_mode()
        self.assertEqual(len(self.mason.added), 2)

    def test_the_newest_complete_eval_wins(self) -> None:
        self.rows = [high("old", 4.0, ["x"])]
        self.run_eval_mode(date="2026-11-30")
        self.rows = [high("new", 4.0, ["y"])]
        self.run_eval_mode(date="2026-12-02")
        broken = self.root / "reports" / "2026-12-03"
        broken.mkdir()
        (broken / "results.json").write_text("{}")
        self.run_file_mode()
        self.assertEqual(len(self.mason.added), 1)
        self.assertIn("samples: new.", self.mason.added[0]["body"])
        history = self.history()["signatures"]['exact/line-too-high/["new"]']
        self.assertEqual(history[0]["date"], "2026-12-02")

    def test_file_mode_never_runs_a_build(self) -> None:
        self.rows = [high("a")]
        self.run_eval_mode()
        with mock.patch.object(nightly.subprocess, "run", wraps=subprocess.run) as run:
            self.run_file_mode()
        for call in run.call_args_list:
            self.assertEqual(call.args[0][0], "git", call.args[0])
        self.assertEqual(self.evaluations, 1)

    def test_main_requires_a_mode(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            nightly.main([])


class RealCommandTests(unittest.TestCase):
    def test_the_eval_scores_the_dev_split_on_the_cpu(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory)
            (repo / nightly.MANIFEST).parent.mkdir(parents=True)
            (repo / nightly.MANIFEST).write_text('{"samples": [{"id": "a"}]}')
            corpus = mock.patch.dict(os.environ, {"STAR_HORIZON_CORPUS": directory})
            with corpus, mock.patch.object(nightly.subprocess, "run") as run:
                nightly.corpus_eval(repo, repo, {})(repo / "out")
        commands = [c.args[0] for c in run.call_args_list]
        self.assertEqual(commands[0][1:], [".mason/scripts/link-artifacts.sh"])
        self.assertEqual(commands[1][1:], [".mason/scripts/seed-swiftpm.sh", "horizon_test_bench"])
        self.assertEqual(commands[2][1:], ["horizon_corpus/run_eval.sh", str(repo / "out"), "dev"])
        self.assertEqual(run.call_args_list[2].kwargs["env"]["STAR_USE_GPU_FOR_MERGE"], "0")
        self.assertEqual(run.call_args_list[2].kwargs["env"]["STAR_HORIZON_CORPUS"], directory)


if __name__ == "__main__":
    unittest.main()
