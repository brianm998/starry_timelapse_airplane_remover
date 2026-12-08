"""`.mason/extensions/horizon-corpus`: corpus-eval results judged against the horizon baseline (task #1407).

The parser is run as MASON runs it, a subprocess started in its own folder with no MASON_WORKTREE. It is never
imported, so no __pycache__ appears there to change the extension's approved hash.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import tomllib
from pathlib import Path
from typing import Any

import pytest

EXTENSION = Path(__file__).resolve().parents[2] / ".mason" / "extensions" / "horizon-corpus"

EXACT = "stationary/per-frame/exact"
TEMPORAL = "stationary/temporal/exact"
APPROX = "moving/per-frame/approximate"

TOLERANCES = {
    "mean_error_pct": 0.5,
    "p95_error_pct": 1.0,
    "columns_off_pct": 2.0,
    "signed_mean_pct": 0.25,
    "sky_iou": 0.01,
    "sky_miss_pct": 0.5,
    "ground_leak_pct": 0.5,
}

Doc = dict[str, Any]


def exact(**changes: float) -> dict[str, float]:
    metrics = {
        "mean_error_pct": 1.0,
        "p95_error_pct": 3.0,
        "columns_off_pct": 10.0,
        "signed_mean_pct": -0.5,
        "sky_iou": 0.95,
    }
    return metrics | changes


def row(sample: str, path: str, metrics: dict[str, float]) -> Doc:
    return {"id": sample, "path": path, "metrics": metrics, "frame_count": 3}


def split(aggregates: dict[str, dict[str, float]], samples: list[Doc] | None = None) -> Doc:
    out: Doc = {
        "aggregates": {k: {"samples": 1, "frames": 3, "metrics": v} for k, v in aggregates.items()},
        "tags": {"trees": {EXACT: {"samples": 1, "frames": 3, "metrics": exact()}}},
    }
    if samples is not None:
        out["samples"] = samples
    return out


def baseline_doc() -> Doc:
    return {
        "schema": 1,
        "tolerances": dict(TOLERANCES),
        "splits": {
            "dev": split(
                {EXACT: exact(), TEMPORAL: exact()},
                [row("a", "per-frame", exact()), row("a", "temporal", exact())],
            ),
            "holdout": split({EXACT: exact()}),
        },
    }


def results_doc() -> Doc:
    return baseline_doc() | {"star_sha": "abc"}


def exchange(requests: list[Doc]) -> list[Doc]:
    env = {k: v for k, v in os.environ.items() if k != "MASON_WORKTREE"}
    done = subprocess.run(
        [sys.executable, "parser.py"],
        cwd=EXTENSION,
        env=env | {"PYTHONDONTWRITEBYTECODE": "1"},
        input="".join(json.dumps(r) + "\n" for r in requests),
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    return [json.loads(line) for line in done.stdout.splitlines()]


def parse_text(text: str) -> Doc:
    request = {"jsonrpc": "2.0", "id": 1, "method": "parser.parse", "params": {"text": text}}
    return exchange([request])[0]


def write(tree: Path, results: Doc | None, baseline: Doc | None) -> Path:
    """A worktree with a baseline and a run's results; the folder name has a space."""
    out = tree / "work tree" / "corpus-eval-out" / "results.json"
    out.parent.mkdir(parents=True)
    if results is not None:
        out.write_text(json.dumps(results))
    if baseline is not None:
        (tree / "work tree" / "horizon_corpus").mkdir()
        (tree / "work tree" / "horizon_corpus" / "baseline.json").write_text(json.dumps(baseline))
    return out


def cases(tmp_path: Path, results: Doc, baseline: Doc | None = None) -> dict[str, Doc]:
    out = write(tmp_path, results, baseline or baseline_doc())
    reply = parse_text(f"building\nHORIZON-CORPUS-RESULTS {out}  \ndone\n")
    tests: list[Doc] = reply["result"]["tests"]
    named = {t["name"]: t for t in tests}
    assert len(named) == len(tests), "case names must be unique"
    return named


def dev(results: Doc, sample_path: int = 0) -> dict[str, float]:
    return results["splits"]["dev"]["samples"][sample_path]["metrics"]


def test_unchanged_results_pass_one_case_per_category_and_dev_sample(tmp_path: Path) -> None:
    got = cases(tmp_path, results_doc())
    assert sorted(got) == [
        f"category/dev/{EXACT}",
        f"category/dev/{TEMPORAL}",
        f"category/holdout/{EXACT}",
        "sample/a",
    ]
    assert all(c == {"name": n, "status": "pass"} for n, c in got.items())


@pytest.mark.parametrize(
    ("metric", "value", "status"),
    [
        ("mean_error_pct", 1.6, "fail"),
        ("mean_error_pct", 1.4, "pass"),
        ("mean_error_pct", 1.5, "pass"),  # exactly at the tolerance
        ("mean_error_pct", 0.0, "pass"),  # improvement
        ("p95_error_pct", 4.1, "fail"),
        ("columns_off_pct", 12.1, "fail"),
        ("columns_off_pct", 0.0, "pass"),
        ("sky_iou", 0.93, "fail"),
        ("sky_iou", 0.94, "pass"),  # exactly at the tolerance, with float noise
        ("sky_iou", 1.0, "pass"),
        ("signed_mean_pct", -0.8, "fail"),  # further below zero
        ("signed_mean_pct", 0.8, "fail"),  # further above zero
        ("signed_mean_pct", 0.5, "pass"),  # same distance, other side
        ("signed_mean_pct", 0.0, "pass"),
    ],
)
def test_tolerance_and_direction(tmp_path: Path, metric: str, value: float, status: str) -> None:
    results = results_doc()
    dev(results)[metric] = value
    results["splits"]["dev"]["aggregates"][EXACT]["metrics"][metric] = value
    got = cases(tmp_path, results)
    assert got["sample/a"]["status"] == status
    assert got[f"category/dev/{EXACT}"]["status"] == status
    assert got[f"category/holdout/{EXACT}"]["status"] == "pass"


@pytest.mark.parametrize(
    ("metric", "value", "status"),
    [
        ("sky_miss_pct", 2.6, "fail"),
        ("sky_miss_pct", 2.5, "pass"),
        ("ground_leak_pct", 2.6, "fail"),
        ("ground_leak_pct", 0.0, "pass"),
    ],
)
def test_approximate_metrics(tmp_path: Path, metric: str, value: float, status: str) -> None:
    metrics = {"sky_miss_pct": 2.0, "ground_leak_pct": 2.0}
    baseline = baseline_doc()
    baseline["splits"]["dev"] = split({APPROX: metrics}, [row("m", "per-frame", metrics)])
    changed = metrics | {metric: value}
    results = results_doc()
    results["splits"]["dev"] = split({APPROX: changed}, [row("m", "per-frame", changed)])
    got = cases(tmp_path, results, baseline)
    assert got["sample/m"]["status"] == status
    assert got[f"category/dev/{APPROX}"]["status"] == status


def test_failure_detail_names_every_regressed_metric(tmp_path: Path) -> None:
    results = results_doc()
    dev(results).update(mean_error_pct=2.0, sky_iou=0.5)
    got = cases(tmp_path, results)
    assert got["sample/a"]["detail"] == (
        "[per-frame] mean_error_pct: baseline 1, current 2, delta +1 (tolerance 0.5); "
        "[per-frame] sky_iou: baseline 0.95, current 0.5, delta -0.45 (tolerance 0.01)"
    )


def test_a_temporal_only_regression_fails_the_sample(tmp_path: Path) -> None:
    results = results_doc()
    dev(results, 1)["mean_error_pct"] = 9.0
    got = cases(tmp_path, results)
    assert got["sample/a"]["status"] == "fail"
    assert got["sample/a"]["detail"].startswith("[temporal] mean_error_pct:")


def test_a_metric_gone_from_the_results_fails(tmp_path: Path) -> None:
    results = results_doc()
    del dev(results)["sky_iou"]
    got = cases(tmp_path, results)
    assert got["sample/a"]["status"] == "fail"
    assert "sky_iou" in got["sample/a"]["detail"]


def test_new_category_sample_path_and_metric_pass_as_new(tmp_path: Path) -> None:
    results = results_doc()
    dev_split = results["splits"]["dev"]
    dev_split["aggregates"][APPROX] = {"metrics": {"sky_miss_pct": 90.0}}
    dev_split["samples"].append(row("b", "per-frame", exact(mean_error_pct=90.0)))
    baseline = baseline_doc()
    del baseline["splits"]["dev"]["samples"][1]  # a's temporal row
    del baseline["splits"]["dev"]["samples"][0]["metrics"]["sky_iou"]
    got = cases(tmp_path, results, baseline)
    assert got[f"category/dev/{APPROX}"] == {
        "name": f"category/dev/{APPROX}",
        "status": "pass",
        "detail": "new",
    }
    assert got["sample/b"] == {"name": "sample/b", "status": "pass", "detail": "new"}
    assert got["sample/a"]["status"] == "pass"
    assert got["sample/a"]["detail"] == "[per-frame] sky_iou: new; [temporal] new"


def test_an_empty_baseline_makes_everything_new(tmp_path: Path) -> None:
    got = cases(tmp_path, results_doc(), {"schema": 1, "tolerances": {}, "splits": {}})
    assert len(got) == 4
    assert all(c["status"] == "pass" and c["detail"] == "new" for c in got.values())


def test_entries_only_in_the_baseline_emit_nothing(tmp_path: Path) -> None:
    results = results_doc()
    del results["splits"]["holdout"]
    results["splits"]["dev"] = split({EXACT: exact()}, [])
    assert list(cases(tmp_path, results)) == [f"category/dev/{EXACT}"]


def test_holdout_yields_category_cases_only(tmp_path: Path) -> None:
    results = results_doc()
    baseline = baseline_doc()
    secret = row("secret", "per-frame", exact(mean_error_pct=50.0))
    results["splits"]["holdout"]["samples"] = [secret]
    baseline["splits"]["holdout"]["samples"] = [row("secret", "per-frame", exact())]
    results["splits"]["holdout"]["aggregates"][EXACT]["metrics"]["mean_error_pct"] = 9.0
    got = cases(tmp_path, results, baseline)
    assert [n for n in got if n.startswith("sample/")] == ["sample/a"]
    assert not any("secret" in json.dumps(c) for c in got.values())
    # The same category key in both splits is two cases, judged apart.
    assert got[f"category/holdout/{EXACT}"]["status"] == "fail"
    assert got[f"category/dev/{EXACT}"]["status"] == "pass"


def test_the_last_results_line_wins(tmp_path: Path) -> None:
    out = write(tmp_path, results_doc(), baseline_doc())
    reply = parse_text(f"HORIZON-CORPUS-RESULTS /nowhere/results.json\nHORIZON-CORPUS-RESULTS {out}\n")
    assert len(reply["result"]["tests"]) == 4


def error_of(reply: Doc) -> str:
    assert "result" not in reply
    assert reply["error"]["code"] == -32002
    return reply["error"]["message"]


@pytest.mark.parametrize(
    ("text", "message"),
    [
        ("all fine\n", "no `HORIZON-CORPUS-RESULTS"),
        ("", "no `HORIZON-CORPUS-RESULTS"),
        ("HORIZON-CORPUS-RESULTS corpus-eval-out/results.json\n", "must be absolute"),
    ],
)
def test_output_without_a_usable_line_is_an_error(text: str, message: str) -> None:
    assert message in error_of(parse_text(text))


def broken(tmp_path: Path, results: Doc | None, baseline: Doc | None) -> str:
    out = write(tmp_path, results, baseline)
    return error_of(parse_text(f"HORIZON-CORPUS-RESULTS {out}\n"))


def test_missing_results_is_an_error(tmp_path: Path) -> None:
    assert "cannot read" in broken(tmp_path, None, baseline_doc())


def test_missing_baseline_is_an_error(tmp_path: Path) -> None:
    assert "baseline.json in any folder above" in broken(tmp_path, results_doc(), None)


@pytest.mark.parametrize("which", ["results", "baseline"])
def test_wrong_schema_is_an_error(tmp_path: Path, which: str) -> None:
    docs = {"results": results_doc(), "baseline": baseline_doc()}
    docs[which]["schema"] = 2
    assert "schema is 2" in broken(tmp_path, docs["results"], docs["baseline"])


def test_missing_tolerance_is_an_error(tmp_path: Path) -> None:
    baseline = baseline_doc()
    del baseline["tolerances"]["sky_iou"]
    assert "no tolerance for sky_iou" in broken(tmp_path, results_doc(), baseline)


def test_unknown_metric_is_an_error(tmp_path: Path) -> None:
    results = results_doc()
    dev(results)["mystery"] = 1.0
    assert "unknown metric mystery" in broken(tmp_path, results, baseline_doc())


def test_a_metric_that_is_not_a_number_is_an_error(tmp_path: Path) -> None:
    results = results_doc()
    dev(results)["sky_iou"] = float("nan")
    assert "not a finite number" in broken(tmp_path, results, baseline_doc())


def test_results_with_nothing_evaluated_are_an_error(tmp_path: Path) -> None:
    results = results_doc()
    results["splits"] = {"dev": split({}, []), "holdout": split({})}
    assert "nothing was evaluated" in broken(tmp_path, results, baseline_doc())


def test_protocol_matches_the_manifest() -> None:
    manifest = tomllib.loads((EXTENSION / "manifest.toml").read_text())
    assert manifest["provides"] == ["parser:horizon-corpus"]
    assert manifest["name"] == EXTENSION.name
    replies = exchange(
        [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocol": 3}},
            {"jsonrpc": "2.0", "method": "step.cancel", "params": {}},
            {"jsonrpc": "2.0", "id": 2, "method": "no.such"},
            {"jsonrpc": "2.0", "id": 3, "method": "shutdown"},
        ]
    )
    assert [r["id"] for r in replies] == [1, 2, 3]
    hello = replies[0]["result"]
    assert {k: hello[k] for k in ("protocol", "name", "version", "provides")} == {
        k: manifest[k] for k in ("protocol", "name", "version", "provides")
    }
    assert replies[1]["error"]["code"] == -32601
    assert replies[2]["result"] is None


def test_a_null_tolerance_records_a_metric_without_gating_it(tmp_path: Path) -> None:
    baseline = baseline_doc()
    baseline["tolerances"]["sky_iou"] = None
    results = results_doc()
    dev(results)["sky_iou"] = 0.1
    results["splits"]["dev"]["aggregates"][EXACT]["metrics"]["sky_iou"] = 0.1
    got = cases(tmp_path, results, baseline)
    assert got["sample/a"]["status"] == "pass"
    assert got[f"category/dev/{EXACT}"]["status"] == "pass"


def test_sample_tolerances_override_samples_only(tmp_path: Path) -> None:
    baseline = baseline_doc()
    baseline["sample_tolerances"] = {"mean_error_pct": 2.0, "p95_error_pct": None}
    results = results_doc()
    for metrics in (dev(results), results["splits"]["dev"]["aggregates"][EXACT]["metrics"]):
        metrics.update(mean_error_pct=2.0, p95_error_pct=30.0)
    got = cases(tmp_path, results, baseline)
    assert got["sample/a"]["status"] == "pass"
    assert got[f"category/dev/{EXACT}"]["status"] == "fail"
    assert "p95_error_pct" in got[f"category/dev/{EXACT}"]["detail"]


def test_a_metric_without_a_sample_override_uses_the_category_tolerance(tmp_path: Path) -> None:
    baseline = baseline_doc()
    baseline["sample_tolerances"] = {"mean_error_pct": 2.0}
    results = results_doc()
    dev(results)["sky_iou"] = 0.5
    assert cases(tmp_path, results, baseline)["sample/a"]["status"] == "fail"


def test_an_error_line_is_the_error_even_beside_results(tmp_path: Path) -> None:
    out = write(tmp_path, results_doc(), baseline_doc())
    reply = parse_text(f"HORIZON-CORPUS-RESULTS {out}\nHORIZON-CORPUS-ERROR the baseline is stale\n")
    assert error_of(reply) == "horizon-corpus: the baseline is stale"


BAND = "moving/band-guided/exact"


def with_band(doc: Doc, metrics: dict[str, float]) -> Doc:
    dev_split = doc["splits"]["dev"]
    dev_split["aggregates"][BAND] = {"samples": 1, "frames": 1, "metrics": metrics}
    dev_split["samples"].append({"id": "b", "path": "band-guided", "metrics": metrics, "frame_count": 1})
    return doc


@pytest.mark.parametrize(("value", "status"), [(1.6, "fail"), (1.4, "pass")])
def test_band_guided_regression_is_judged_like_any_path(tmp_path: Path, value: float, status: str) -> None:
    base = with_band(baseline_doc(), exact())
    results = with_band(results_doc(), exact(mean_error_pct=value))
    got = cases(tmp_path, results, base)
    assert got[f"category/dev/{BAND}"]["status"] == status
    assert got["sample/b"]["status"] == status


def test_band_guided_missing_from_the_baseline_is_new(tmp_path: Path) -> None:
    got = cases(tmp_path, with_band(results_doc(), exact(mean_error_pct=9.0)))
    assert got[f"category/dev/{BAND}"]["status"] == "pass"
    assert got["sample/b"]["status"] == "pass"


def call(method: str, params: Doc, env: dict[str, str]) -> Doc:
    full = (
        {k: v for k, v in os.environ.items() if k != "MASON_WORKTREE"}
        | env
        | {"PYTHONDONTWRITEBYTECODE": "1"}
    )
    done = subprocess.run(
        [sys.executable, "parser.py"],
        cwd=EXTENSION,
        env=full,
        input=json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n",
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    reply: Doc = json.loads(done.stdout.splitlines()[0])
    reply["stderr"] = done.stderr
    return reply


def submit(root: Path, name: str, created: str = "", sub: bool = True) -> None:
    folder = root / "incoming" / name
    folder.mkdir(parents=True)
    if sub:
        (folder / "submission.json").write_text(json.dumps({"created": created}))


def test_notice_check_counts_only_pending_submissions(tmp_path: Path) -> None:
    root = tmp_path / "corpus"
    submit(root, "b" * 16, "2026-02-01")
    submit(root, "a" * 16, "2026-03-01")
    submit(root, "c" * 16, "2026-01-01")
    submit(root, "d" * 16, "2026-01-01", sub=False)  # no submission.json
    submit(root, "not-hex", "2026-01-01")
    (root / "corpus" / "moving" / f"upload-{'c' * 16}").mkdir(parents=True)  # already in the corpus
    (root / "incoming" / ("e" * 16)).symlink_to(root / "incoming" / ("a" * 16))
    result = call("notice.check", {}, {"STAR_HORIZON_CORPUS": str(root)})["result"]
    assert result == {
        "show": True,
        "text": "2 horizon submissions to review",
        "detail": f"{'b' * 16}, {'a' * 16}",
        "action_label": "Review",
    }


def test_notice_check_singular(tmp_path: Path) -> None:
    submit(tmp_path, "a" * 16)
    result = call("notice.check", {}, {"STAR_HORIZON_CORPUS": str(tmp_path)})["result"]
    assert result["text"] == "1 horizon submission to review"


def test_notice_check_hides_for_none_and_for_a_missing_root(tmp_path: Path) -> None:
    (tmp_path / "empty" / "incoming").mkdir(parents=True)
    assert call("notice.check", {}, {"STAR_HORIZON_CORPUS": str(tmp_path / "empty")})["result"] == {
        "show": False
    }
    gone = call("notice.check", {}, {"STAR_HORIZON_CORPUS": str(tmp_path / "gone")})
    assert gone["result"] == {"show": False}
    assert "gone" in gone["stderr"]


def test_notice_act_starts_review_open_and_refuses_without_it(tmp_path: Path) -> None:
    project = tmp_path / "project"
    (project / "horizon_corpus").mkdir(parents=True)
    marker = tmp_path / "marker"
    (project / "horizon_corpus" / "review.py").write_text(
        "import os, sys\nopen(os.environ['MARKER'], 'w').write(' '.join(sys.argv[1:]) + '|' + os.getcwd())\n"
    )
    env = {
        "MARKER": str(marker),
        "STAR_HORIZON_NOTICE_LOG": str(tmp_path / "log"),
        "STAR_HORIZON_REVIEW_PYTHON": sys.executable,
    }
    reply = call("notice.act", {"project": "star", "project_dir": str(project)}, env)
    assert reply["result"] == {"ok": True, "message": "Opening the review page"}
    for _ in range(100):
        if marker.exists() and marker.read_text():
            break
        time.sleep(0.1)
    assert marker.read_text() == f"--open|{project}"
    refused = call("notice.act", {"project": "star", "project_dir": str(tmp_path)}, env)
    assert refused["error"]["code"] == -32002


def inline_text(results: Doc, baseline: Doc, path: str = "/nonexistent/node/work/results.json") -> str:
    return (
        f"HORIZON-CORPUS-RESULTS {path}\n"
        f"HORIZON-CORPUS-RESULTS-JSON {json.dumps(results)}\n"
        f"HORIZON-CORPUS-BASELINE-JSON {json.dumps(baseline)}\n"
    )


def inline_cases(text: str) -> dict[str, Doc]:
    reply = parse_text(text)
    return {t["name"]: t for t in reply["result"]["tests"]}


def test_inline_records_judge_like_the_file_route_without_the_named_file(tmp_path: Path) -> None:
    results = results_doc()
    dev(results)["mean_error_pct"] = 9.0
    results["splits"]["dev"]["aggregates"][EXACT]["metrics"]["mean_error_pct"] = 9.0
    via_inline = inline_cases(inline_text(results, baseline_doc()))
    assert via_inline == cases(tmp_path, results)
    assert via_inline["sample/a"]["status"] == "fail"
    assert inline_cases(inline_text(results_doc(), baseline_doc()))["sample/a"]["status"] == "pass"


@pytest.mark.parametrize(
    "text",
    [
        "HORIZON-CORPUS-RESULTS-JSON {}\n",
        "HORIZON-CORPUS-BASELINE-JSON {}\n",
        'HORIZON-CORPUS-RESULTS-JSON {"schema": 2}\nHORIZON-CORPUS-BASELINE-JSON {"schema": 1}\n',
        'HORIZON-CORPUS-RESULTS-JSON {"schema": 1}\nHORIZON-CORPUS-BASELINE-JSON {"schema": 3}\n',
        'HORIZON-CORPUS-RESULTS-JSON not json\nHORIZON-CORPUS-BASELINE-JSON {"schema": 1}\n',
    ],
)
def test_one_inline_record_or_a_bad_schema_is_red_with_a_reason(text: str) -> None:
    reply = parse_text(text)
    assert reply["error"]["code"] == -32002
    assert reply["error"]["message"].startswith("horizon-corpus: ")


def test_an_error_line_wins_over_inline_records() -> None:
    reply = parse_text(inline_text(results_doc(), baseline_doc()) + "HORIZON-CORPUS-ERROR no corpus\n")
    assert "no corpus" in reply["error"]["message"]
