"""The horizon corpus gate (task #1408) and nightly (#1409): suites, impact entries and horizon_corpus/'s
own checks."""

import hashlib
import json
import os
import re
import shutil
import subprocess
import tomllib
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[2]
SUITE = "test-horizon-corpus"
TOOLS = "t0-horizon-corpus-tools"


def _mason() -> dict[str, Any]:
    return tomllib.loads((ROOT / ".mason/mason.toml").read_text())


def _matches(glob: list[str], path: list[str]) -> bool:
    """MASON's globs (crates/testing/src/glob.rs): `*` within one path segment, `**` across segments."""
    if not glob:
        return not path
    head, rest = glob[0], glob[1:]
    if head == "**":
        return any(_matches(rest, path[n:]) for n in range(len(path) + 1))
    if not path:
        return False
    pattern = "".join(".*" if c == "*" else "." if c == "?" else re.escape(c) for c in head)
    return re.fullmatch(pattern, path[0]) is not None and _matches(rest, path[1:])


def _selected(path: str) -> set[str]:
    impact: dict[str, list[str]] = _mason()["impact"]
    return {
        s for glob, suites in impact.items() if _matches(glob.split("/"), path.split("/")) for s in suites
    }


def test_the_suite_is_local_exclusive_and_in_the_test_step() -> None:
    mason = _mason()
    suite = mason["suite"][SUITE]
    assert suite["remote"] is False
    assert suite["uses"] == {"exclusive": 1}
    assert suite["parser"] == "plugin:horizon-corpus"
    assert suite["level"] == "t1"
    assert "horizon_corpus/gate.sh" in suite["command"]
    assert "STAR_USE_GPU_FOR_MERGE=0" in suite["command"]
    assert SUITE in mason["step"]["test"]["suites"]


def test_the_eval_builds_release_without_manifest_caching() -> None:
    script = (ROOT / "horizon_corpus/run_eval.sh").read_text()
    assert (
        "swift build -c release --disable-build-manifest-caching --package-path horizon_test_bench" in script
    )
    assert 'split="${2:-all}"' in script and 'corpus-eval --split "$split"' in script


@pytest.mark.parametrize("name", ["gate.sh", "update_baseline.sh"])
def test_the_gate_still_evaluates_all_splits(name: str) -> None:
    assert 'horizon_corpus/run_eval.sh "$out"\n' in (ROOT / "horizon_corpus" / name).read_text()


def test_the_tools_suite_is_in_the_test_step_and_selected_by_horizon_corpus() -> None:
    mason = _mason()
    suite = mason["suite"][TOOLS]
    assert suite["level"] == "t0"
    assert "python3 -m unittest discover horizon_corpus/tests" in suite["command"]
    assert "STAR_USE_GPU_FOR_MERGE=0" in suite["command"]
    assert TOOLS in mason["step"]["test"]["suites"]
    for path in ("horizon_corpus/nightly.py", "horizon_corpus/tests/test_nightly.py"):
        assert TOOLS in _selected(path)


def test_the_nightly_watches_the_paths_that_select_the_gate() -> None:
    script = (ROOT / "horizon_corpus/nightly.py").read_text()
    block = re.search(r"^CODE_GLOBS = \((.*?)^\)", script, re.MULTILINE | re.DOTALL)
    assert block is not None
    gate = {glob for glob, suites in _mason()["impact"].items() if SUITE in suites}
    assert set(re.findall(r'"([^"]+)"', block.group(1))) == gate


@pytest.mark.parametrize(
    "path",
    [
        "horizon_corpus/baseline.json",
        "horizon_corpus/run_eval.sh",
        "horizon_corpus/gate.sh",
        "horizon_test_bench/Package.swift",
        "horizon_test_bench/corpus/manifest.json",
        "horizon_test_bench/Sources/CorpusEval.swift",
        "StarCore/Sources/StarCore/CombinedHorizonDetector.swift",
        "StarCore/Sources/StarCore/Horizon.swift",
        "StarCpp/Sources/StarCpp/SkyTrackingHorizon.cpp",
        "StarCpp/Sources/StarCpp/RandomWalkerHorizon.cpp",
    ],
)
def test_a_horizon_file_selects_the_suite(path: str) -> None:
    assert SUITE in _selected(path)


@pytest.mark.parametrize(
    "path",
    [
        "horizon_corpus/README.md",
        "horizon_corpus/tests/test_drain.py",
        "horizon_corpus/nightly.py",
        "horizon_corpus/drain.py",
        "horizon_test_bench/Tests/HorizonTestBenchTests/IngestTests.swift",
        "horizon_test_bench/Makefile",
        "horizon_test_bench/relay/server.js",
    ],
)
def test_a_file_the_gate_does_not_read_runs_only_its_own_suites(path: str) -> None:
    selected = _selected(path)
    assert SUITE not in selected
    assert selected & {TOOLS, "test-horizon_test_bench"}


def test_the_entries_are_added_to_the_existing_ones() -> None:
    assert {"test-StarCore", "build-gui"} <= _selected("StarCore/Sources/StarCore/Horizon.swift")
    assert {"test-StarCpp", "build-cli"} <= _selected("StarCpp/Sources/StarCpp/RandomWalkerHorizon.cpp")


@pytest.mark.parametrize(
    "path",
    [
        "StarCore/Sources/StarCore/Config.swift",
        "StarCore/Tests/StarCoreTests/HorizonConsensusTests.swift",
        "StarCpp/Sources/StarCpp/MedianMerge.cpp",
        "cli/Sources/star/main.swift",
    ],
)
def test_an_unrelated_file_does_not_select_the_suite(path: str) -> None:
    selected = _selected(path)
    assert selected and SUITE not in selected


# ---- horizon_corpus/baseline.py, run on a scratch copy as the scripts run it ----

SAMPLES = {"schema": 1, "samples": [{"id": "a"}]}


def _tree(tmp_path: Path, manifest: dict[str, Any] = SAMPLES) -> Path:
    (tmp_path / "horizon_corpus").mkdir()
    shutil.copy(ROOT / "horizon_corpus/baseline.py", tmp_path / "horizon_corpus")
    (tmp_path / "horizon_test_bench/corpus").mkdir(parents=True)
    (tmp_path / "horizon_test_bench/corpus/manifest.json").write_text(json.dumps(manifest))
    return tmp_path


def _run(tree: Path, *args: str, corpus: str | None = None) -> subprocess.CompletedProcess[str]:
    env = os.environ | {"STAR_HORIZON_CORPUS": corpus or str(tree), "PYTHONDONTWRITEBYTECODE": "1"}
    script = str(tree / "horizon_corpus/baseline.py")
    command = ["python3", script, *args]
    return subprocess.run(command, check=False, capture_output=True, text=True, env=env, timeout=60)


def _hash(tree: Path) -> str:
    return hashlib.sha256((tree / "horizon_test_bench/corpus/manifest.json").read_bytes()).hexdigest()


def _results(tree: Path, **changes: Any) -> Path:
    metrics = {"mean_error_pct": 1.0}
    row = {"id": "a", "path": "per-frame", "category": "c", "metrics": metrics, "frames": [], "tags": ["t"]}
    aggregate = {"c": {"samples": 1, "frames": 1, "metrics": metrics}}
    document = {
        "schema": 1,
        "star_sha": "abc",
        "manifest_sha256": _hash(tree),
        "input_mode": "reduced",
        "requested_split": "all",
        "splits": {
            "dev": {"aggregates": aggregate, "tags": {}, "samples": [row]},
            "holdout": {"aggregates": aggregate, "tags": {}, "samples": [row | {"id": "secret"}]},
        },
    } | changes
    path = tree / "results.json"
    path.write_text(json.dumps(document))
    return path


def _failed(done: subprocess.CompletedProcess[str]) -> str:
    assert done.returncode == 1
    assert done.stdout.startswith("HORIZON-CORPUS-ERROR ")
    return done.stdout


def test_a_made_baseline_passes_the_check_and_keeps_holdout_to_aggregates(tmp_path: Path) -> None:
    tree = _tree(tmp_path)
    assert _run(tree, "make", str(_results(tree))).returncode == 0
    assert _run(tree, "check").returncode == 0
    text = (tree / "horizon_corpus/baseline.json").read_text()
    baseline = json.loads(text)
    assert baseline["star_sha"] == "abc" and baseline["manifest_sha256"] == _hash(tree)
    assert baseline["tolerances"]["mean_error_pct"] == 0.05
    assert baseline["tolerances"]["p95_error_pct"] == 0.2
    assert baseline["tolerances"]["sky_miss_pct"] == baseline["tolerances"]["ground_leak_pct"] == 0.2
    assert baseline["sample_tolerances"]["mean_error_pct"] == 0.5
    assert (
        baseline["sample_tolerances"]["sky_miss_pct"]
        == baseline["sample_tolerances"]["ground_leak_pct"]
        == 1.0
    )
    assert "secret" not in text and "frames" not in baseline["splits"]["dev"]["samples"][0]


def test_an_update_keeps_the_tolerances(tmp_path: Path) -> None:
    tree = _tree(tmp_path)
    path = tree / "horizon_corpus/baseline.json"
    path.write_text(json.dumps({"tolerances": {"mean_error_pct": 7}, "sample_tolerances": {}}))
    assert _run(tree, "make", str(_results(tree))).returncode == 0
    baseline = json.loads(path.read_text())
    assert baseline["tolerances"] == {"mean_error_pct": 7} and baseline["sample_tolerances"] == {}


def test_a_changed_manifest_makes_the_baseline_stale(tmp_path: Path) -> None:
    tree = _tree(tmp_path)
    assert _run(tree, "make", str(_results(tree))).returncode == 0
    (tree / "horizon_test_bench/corpus/manifest.json").write_text(json.dumps(SAMPLES, indent=2))
    message = _failed(_run(tree, "check"))
    assert "stale baseline" in message and "run horizon_corpus/update_baseline.sh" in message


def test_a_missing_baseline_fails_with_the_update_hint(tmp_path: Path) -> None:
    assert "run horizon_corpus/update_baseline.sh" in _failed(_run(_tree(tmp_path), "check"))


def test_a_missing_corpus_root_fails(tmp_path: Path) -> None:
    tree = _tree(tmp_path)
    for command in ("check", "preflight"):
        assert "root does not exist: /nonexistent" in _failed(_run(tree, command, corpus="/nonexistent"))


def test_a_manifest_without_samples_fails(tmp_path: Path) -> None:
    tree = _tree(tmp_path, {"schema": 1, "samples": []})
    assert "lists no samples" in _failed(_run(tree, "preflight"))


@pytest.mark.parametrize(
    "changes",
    [{"requested_split": "dev"}, {"only": "a"}, {"input_mode": "full"}, {"manifest_sha256": "0" * 64}],
)
def test_a_partial_or_foreign_run_makes_no_baseline(tmp_path: Path, changes: dict[str, Any]) -> None:
    tree = _tree(tmp_path)
    _failed(_run(tree, "make", str(_results(tree, **changes))))
    assert not (tree / "horizon_corpus/baseline.json").exists()


def test_the_gate_script_fails_on_a_missing_corpus_before_building() -> None:
    env = os.environ | {"STAR_HORIZON_CORPUS": "/nonexistent", "PYTHONDONTWRITEBYTECODE": "1"}
    done = subprocess.run(
        ["bash", str(ROOT / "horizon_corpus/gate.sh")],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        timeout=60,
    )
    assert done.returncode != 0
    assert "root does not exist: /nonexistent" in done.stdout
    assert "HORIZON-CORPUS-RESULTS" not in done.stdout


def test_inline_prints_compact_records_without_frames_or_holdout_samples(tmp_path: Path) -> None:
    tree = _tree(tmp_path)
    assert _run(tree, "make", str(_results(tree))).returncode == 0
    results = _results(tree)
    document = json.loads(results.read_text())
    document["splits"]["dev"]["samples"][0]["frames"] = [{"big": 1}]
    results.write_text(json.dumps(document))
    done = _run(tree, "inline", str(results))
    assert done.returncode == 0
    lines = done.stdout.splitlines()
    assert len(lines) == 2
    assert lines[0].startswith("HORIZON-CORPUS-RESULTS-JSON ")
    assert lines[1].startswith("HORIZON-CORPUS-BASELINE-JSON ")
    got = json.loads(lines[0].split(" ", 1)[1])
    assert "frames" not in got["splits"]["dev"]["samples"][0]
    assert "samples" not in got["splits"]["holdout"] and "secret" not in lines[0]
    assert json.loads(lines[1].split(" ", 1)[1]) == json.loads(
        (tree / "horizon_corpus/baseline.json").read_text()
    )


def test_inline_fails_on_a_missing_results_file(tmp_path: Path) -> None:
    _failed(_run(_tree(tmp_path), "inline", str(tmp_path / "nope.json")))


def test_the_gate_script_prints_the_inline_records() -> None:
    text = (ROOT / "horizon_corpus/gate.sh").read_text()
    assert 'baseline.py inline "$out/results.json"' in text
