# SPDX-License-Identifier: GPL-3.0-or-later
"""The band-guided corpus path through the gate's parser, the baseline ratchet and the nightly clusters."""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))

import baseline
import nightly

PARSER = HERE.parent / ".mason" / "extensions" / "horizon-corpus" / "parser.py"
spec = importlib.util.spec_from_file_location("horizon_corpus_parser", PARSER)
assert spec is not None and spec.loader is not None
parser = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(parser)

BAND = "moving/band-guided/exact"
GOOD = {"mean_error_pct": 1.0, "p95_error_pct": 3.0, "columns_off_pct": 10.0, "signed_mean_pct": -0.5, "sky_iou": 0.95}


def split(metrics: dict[str, float], with_band: bool = True) -> dict[str, Any]:
    aggregates = {"moving/per-frame/exact": {"samples": 1, "frames": 2, "metrics": GOOD}}
    rows = [{"id": "a", "path": "per-frame", "category": "moving/per-frame/exact", "metrics": GOOD}]
    if with_band:
        aggregates[BAND] = {"samples": 1, "frames": 1, "metrics": metrics}
        rows.append({"id": "a", "path": "band-guided", "category": BAND, "metrics": metrics})
    return {"aggregates": aggregates, "tags": {}, "samples": rows}


def doc(metrics: dict[str, float], with_band: bool = True) -> dict[str, Any]:
    return {"schema": 1, "tolerances": parser_tolerances(), "splits": {"dev": split(metrics, with_band)}}


def parser_tolerances() -> dict[str, float]:
    return {
        "mean_error_pct": 0.5,
        "p95_error_pct": 1.0,
        "columns_off_pct": 2.0,
        "signed_mean_pct": 0.25,
        "sky_iou": 0.01,
        "sky_miss_pct": 0.5,
        "ground_leak_pct": 0.5,
    }


def judge(results: dict[str, Any], base: dict[str, Any]) -> dict[str, str]:
    return {c["name"]: c["status"] for c in parser.judge(results, base)}


class GateTests(unittest.TestCase):
    def test_regression_fails_within_tolerance_passes_missing_is_new(self) -> None:
        base = doc(GOOD)
        worse = judge(doc(GOOD | {"mean_error_pct": 2.0}), base)
        self.assertEqual(worse[f"category/dev/{BAND}"], "fail")
        self.assertEqual(worse["sample/a"], "fail")
        fine = judge(doc(GOOD | {"mean_error_pct": 1.4}), base)
        self.assertEqual(fine[f"category/dev/{BAND}"], "pass")
        self.assertEqual(fine["sample/a"], "pass")
        new = judge(doc(GOOD), doc(GOOD, with_band=False))
        self.assertEqual(new[f"category/dev/{BAND}"], "pass")
        self.assertEqual(new["sample/a"], "pass")


class BaselineTests(unittest.TestCase):
    def test_baseline_keeps_band_guided_rows(self) -> None:
        results = doc(GOOD) | {
            "star_sha": "abc",
            "manifest_sha256": "def",
            "input_mode": "reduced",
            "requested_split": "all",
            "only": None,
        }
        made = baseline.baseline_of(results, {})
        self.assertIn(BAND, made["splits"]["dev"]["aggregates"])
        self.assertIn(("a", "band-guided"), [(r["id"], r["path"]) for r in made["splits"]["dev"]["samples"]])


def band_row(sample: str, **metrics: float) -> dict[str, Any]:
    values = {"mean_error_pct": 0.0, "p95_error_pct": 0.0, "signed_mean_pct": 0.0} | metrics
    return {
        "id": sample,
        "path": "band-guided",
        "precision": "exact",
        "category": BAND,
        "tags": ["trees"],
        "metrics": values,
    }


class NightlyTests(unittest.TestCase):
    def test_band_modes(self) -> None:
        cases = [
            ({"mean_error_pct": 2.0, "p95_error_pct": 2.0, "signed_mean_pct": -2.0}, ["band-line-too-high"]),
            ({"mean_error_pct": 2.0, "p95_error_pct": 2.0, "signed_mean_pct": 2.0}, ["band-line-too-low"]),
            ({"mean_error_pct": 0.5, "p95_error_pct": 9.0, "signed_mean_pct": 0.1}, ["band-local-spikes"]),
            ({"mean_error_pct": 1.0, "p95_error_pct": 3.0, "signed_mean_pct": 5.0}, []),
        ]
        for metrics, expected in cases:
            self.assertEqual(nightly.failure_modes("exact", metrics, "band-guided"), expected)
        self.assertEqual(
            nightly.failure_modes("approximate", {"sky_miss_pct": 3.0, "ground_leak_pct": 3.0}, "band-guided"),
            ["band-sky-miss", "band-ground-leak"],
        )
        # the default path is untouched
        self.assertEqual(
            nightly.failure_modes("exact", {"mean_error_pct": 2.0, "p95_error_pct": 2.0, "signed_mean_pct": -2.0}),
            ["line-too-high"],
        )

    def test_clusters_apart_from_per_frame(self) -> None:
        per_frame = dict(band_row("a", mean_error_pct=2.0, p95_error_pct=2.0, signed_mean_pct=-2.0), path="per-frame")
        banded = band_row("a", mean_error_pct=2.0, p95_error_pct=2.0, signed_mean_pct=-2.0)
        found = {
            c.key: c.ids
            for c in nightly.clusters_of({"schema": 1, "splits": {"dev": {"samples": [per_frame, banded]}}})
        }
        self.assertEqual(found, {"exact/line-too-high/trees": ["a"], "exact/band-line-too-high/trees": ["a"]})

    def test_simulated_band_is_band_family(self) -> None:
        high = {"mean_error_pct": 2.0, "p95_error_pct": 2.0, "signed_mean_pct": -2.0}
        self.assertEqual(nightly.failure_modes("exact", high, "band-simulated"), ["band-line-too-high"])
        self.assertEqual(nightly.failure_modes("exact", high, "band-simulated/exact"), ["band-line-too-high"])
        guided = band_row("a", mean_error_pct=2.0, p95_error_pct=2.0, signed_mean_pct=-2.0)
        worse = dict(band_row("a", mean_error_pct=4.0, p95_error_pct=4.0, signed_mean_pct=-4.0), path="band-simulated")
        for rows in ([guided, worse], [worse, guided]):
            (cluster,) = nightly.clusters_of({"schema": 1, "splits": {"dev": {"samples": rows}}})
            self.assertEqual(cluster.key, "exact/band-line-too-high/trees")
            self.assertEqual(cluster.rows, [worse])
            self.assertEqual(cluster.error, 4.0)

    def test_a_new_simulated_category_passes_as_new(self) -> None:
        results = doc(GOOD)
        results["splits"]["dev"]["aggregates"]["moving/band-simulated/exact"] = {"metrics": GOOD}
        results["splits"]["dev"]["samples"].append({"id": "a", "path": "band-simulated", "metrics": GOOD})
        judged = judge(results, doc(GOOD))
        self.assertEqual(judged["category/dev/moving/band-simulated/exact"], "pass")
        self.assertEqual(judged["sample/a"], "pass")

    def test_every_mode_has_a_metric_and_the_band_files_exist(self) -> None:
        self.assertEqual(set(nightly.MODES), set(nightly.MODE_METRIC))
        for path in nightly.BAND_FILES:
            self.assertTrue((nightly.REPO / path).is_file(), path)


EXACT_PATH = "per-frame/exact"


def mixed_doc(exact: dict[str, float]) -> dict[str, Any]:
    """One sample with an approximate row on the plain path and an exact one on the suffixed path."""
    rough = {"sky_miss_pct": 3.0, "ground_leak_pct": 0.0}
    out = doc(GOOD, with_band=False)
    out["splits"]["dev"] = {
        "aggregates": {
            "moving/per-frame/approximate": {"samples": 1, "frames": 2, "metrics": rough},
            "moving/per-frame/exact": {"samples": 1, "frames": 1, "metrics": exact},
        },
        "tags": {},
        "samples": [
            {"id": "a", "path": "per-frame", "category": "moving/per-frame/approximate", "metrics": rough},
            {"id": "a", "path": EXACT_PATH, "category": "moving/per-frame/exact", "metrics": exact},
        ],
    }
    return out


class MixedSampleTests(unittest.TestCase):
    def test_the_gate_judges_both_rows(self) -> None:
        base = mixed_doc(GOOD)
        self.assertEqual(judge(mixed_doc(GOOD), base)["sample/a"], "pass")
        self.assertEqual(judge(mixed_doc(GOOD | {"mean_error_pct": 2.0}), base)["sample/a"], "fail")

    def test_the_baseline_keeps_both_rows(self) -> None:
        results = mixed_doc(GOOD) | {
            "star_sha": "abc",
            "manifest_sha256": "def",
            "input_mode": "reduced",
            "requested_split": "all",
            "only": None,
        }
        made = baseline.baseline_of(results, {})
        self.assertEqual(
            [(r["id"], r["path"]) for r in made["splits"]["dev"]["samples"]],
            [("a", "per-frame"), ("a", EXACT_PATH)],
        )

    def test_nightly_reads_the_path_before_the_suffix(self) -> None:
        high = {"mean_error_pct": 2.0, "p95_error_pct": 2.0, "signed_mean_pct": -2.0}
        self.assertEqual(nightly.failure_modes("exact", high, EXACT_PATH), ["line-too-high"])
        self.assertEqual(nightly.failure_modes("exact", high, "band-guided/exact"), ["band-line-too-high"])
        self.assertEqual(nightly.failure_modes("exact", high, "first-fit/exact"), [])

    def test_the_first_fit_table_takes_the_suffixed_row(self) -> None:
        row = {"id": "a", "path": "first-fit/exact", "star_versions": ["1.0"], "frame_count": 1, "metrics": GOOD}
        lines = nightly.first_fit_lines({"splits": {"dev": {"samples": [row]}}})
        self.assertIn("| 1.0 | 1 | 1 | 1.000 | 3.000 | 10.000 |", lines)


if __name__ == "__main__":
    unittest.main()
