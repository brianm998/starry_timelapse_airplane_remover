# SPDX-License-Identifier: GPL-3.0-or-later
"""The horizon corpus gate's own checks and the writer of baseline.json (docs/stages/s1425.md).

    baseline.py preflight           the corpus root exists and the manifest lists samples
    baseline.py check               preflight, and baseline.json was made from this manifest
    baseline.py make <results.json> rewrite baseline.json from a whole corpus-eval run, keeping its tolerances
    baseline.py inline <results.json> print the results and the baseline as two one-line JSON records

A failure prints `HORIZON-CORPUS-ERROR <why>`, which parser:horizon-corpus reports as the suite's red.
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
BASELINE = HERE / "baseline.json"
MANIFEST = HERE.parent / "horizon_test_bench" / "corpus" / "manifest.json"
# CorpusLoader.swift's default and variable.
DEFAULT_ROOT = "/mammoth/star_horizon_test_data"
ROOT_VARIABLE = "STAR_HORIZON_CORPUS"
UPDATE_HINT = "run horizon_corpus/update_baseline.sh"

# How much worse each metric may get, in percentage points; None is recorded but not gated.
# Only used when there is no baseline yet: afterwards the file's own tables are kept.
TOLERANCES: dict[str, float | None] = {
    "mean_error_pct": 0.05,
    "p95_error_pct": 0.2,
    "columns_off_pct": None,
    "signed_mean_pct": None,
    "sky_iou": None,
    "sky_miss_pct": 0.2,
    "ground_leak_pct": 0.2,
}
# Overrides of the above for a single dev sample.
SAMPLE_TOLERANCES: dict[str, float | None] = {
    "mean_error_pct": 0.5,
    "p95_error_pct": None,
    "sky_miss_pct": 1.0,
    "ground_leak_pct": 1.0,
}

Doc = dict[str, Any]


class Failure(Exception):
    pass


def load(path: Path) -> Doc:
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise Failure(f"cannot read {path}: {e}") from e
    if not isinstance(document, dict):
        raise Failure(f"{path} is not a JSON object")
    return document


def manifest_hash(manifest: Path) -> str:
    return hashlib.sha256(manifest.read_bytes()).hexdigest()


def preflight(manifest: Path) -> None:
    root = os.environ.get(ROOT_VARIABLE) or DEFAULT_ROOT
    if not os.path.isdir(root):
        raise Failure(
            f"horizon corpus root does not exist: {root} (set {ROOT_VARIABLE}; "
            f"the corpus is on the owner's Mac, {DEFAULT_ROOT})"
        )
    if not load(manifest).get("samples"):
        raise Failure(f"{manifest} lists no samples: accept submissions with `horizon_test_bench ingest accept`")


def check(manifest: Path, baseline: Path) -> None:
    preflight(manifest)
    if not baseline.is_file():
        raise Failure(f"there is no {baseline}: {UPDATE_HINT}")
    recorded = load(baseline).get("manifest_sha256")
    current = manifest_hash(manifest)
    if recorded != current:
        raise Failure(
            f"stale baseline: it was made from manifest {str(recorded)[:12]}, the manifest is now "
            f"{current[:12]}: {UPDATE_HINT}"
        )


def entry(row: Doc, keys: tuple[str, ...]) -> Doc:
    return {key: row[key] for key in keys}


def baseline_of(results: Doc, previous: Doc) -> Doc:
    """results.json reduced to what the parser judges. Holdout sample rows are never copied."""
    if results.get("schema") != 1:
        raise Failure(f"results schema is {results.get('schema')!r}, not 1")
    if results.get("requested_split") != "all" or results.get("only") is not None:
        raise Failure("a baseline needs a whole `corpus-eval --split all` run")
    if results.get("input_mode") != "reduced":
        raise Failure("a baseline is made on the default (reduced) inputs, as the gate runs")
    splits: Doc = {}
    for name, split in results["splits"].items():
        out: Doc = {
            "aggregates": {
                category: entry(a, ("samples", "frames", "metrics")) for category, a in split["aggregates"].items()
            }
        }
        if name == "dev":
            rows = [entry(r, ("id", "path", "category", "metrics")) for r in split["samples"]]
            out["samples"] = sorted(rows, key=lambda r: (r["id"], r["path"]))
        splits[name] = out
    if not any(s["aggregates"] for s in splits.values()):
        raise Failure("the run evaluated nothing")
    return {
        "schema": 1,
        "star_sha": results["star_sha"],
        "manifest_sha256": results["manifest_sha256"],
        "input_mode": results["input_mode"],
        "tolerances": previous.get("tolerances", TOLERANCES),
        "sample_tolerances": previous.get("sample_tolerances", SAMPLE_TOLERANCES),
        "splits": splits,
    }


RESULTS_JSON = "HORIZON-CORPUS-RESULTS-JSON"
BASELINE_JSON = "HORIZON-CORPUS-BASELINE-JSON"


def compact(document: Doc) -> str:
    return json.dumps(document, separators=(",", ":"), sort_keys=True)


def reduced_results(results: Doc) -> Doc:
    """results.json as the parser judges it: aggregates, and dev sample metrics. No frames, no holdout rows."""
    if results.get("schema") != 1:
        raise Failure(f"results schema is {results.get('schema')!r}, not 1")
    splits: Doc = {}
    for name, split in results["splits"].items():
        out: Doc = {
            "aggregates": {
                category: entry(a, ("samples", "frames", "metrics")) for category, a in split["aggregates"].items()
            }
        }
        if name == "dev":
            out["samples"] = [entry(r, ("id", "path", "category", "metrics")) for r in split["samples"]]
        splits[name] = out
    return {"schema": 1, "star_sha": results.get("star_sha"), "splits": splits}


def inline(results: Path, baseline: Path) -> None:
    """The records parser:horizon-corpus reads from the suite's output, so it needs no file from a node."""
    print(f"{RESULTS_JSON} {compact(reduced_results(load(results)))}")
    print(f"{BASELINE_JSON} {compact(load(baseline))}", flush=True)


def make(results: Path, manifest: Path, baseline: Path) -> None:
    previous = load(baseline) if baseline.is_file() else {}
    document = baseline_of(load(results), previous)
    if document["manifest_sha256"] != manifest_hash(manifest):
        raise Failure(f"{results} was made from another manifest than {manifest}")
    baseline.write_text(json.dumps(document, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {baseline} from star {document['star_sha']}")


def main(argv: list[str]) -> int:
    try:
        command, rest = (argv[0], argv[1:]) if argv else ("", [])
        if command == "preflight" and not rest:
            preflight(MANIFEST)
        elif command == "check" and not rest:
            check(MANIFEST, BASELINE)
        elif command == "make" and len(rest) == 1:
            make(Path(rest[0]), MANIFEST, BASELINE)
        elif command == "inline" and len(rest) == 1:
            inline(Path(rest[0]), BASELINE)
        else:
            raise Failure("usage: baseline.py preflight | check | make <results.json> | inline <results.json>")
    except (Failure, OSError, KeyError) as e:
        print(f"HORIZON-CORPUS-ERROR {e}", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
