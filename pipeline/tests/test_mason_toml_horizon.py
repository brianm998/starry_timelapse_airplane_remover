"""horizon_test_bench's tests run in the pipeline (task #1430)."""

import tomllib
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
SUITES = ("build-horizon_test_bench", "test-horizon_test_bench")


def _mason() -> dict[str, Any]:
    return tomllib.loads((ROOT / ".mason/mason.toml").read_text())


def test_the_suites_run_in_the_test_step_with_the_cpu_merge() -> None:
    mason = _mason()
    for name in SUITES:
        suite = mason["suite"][name]
        assert name in mason["step"]["test"]["suites"]
        assert suite.get("remote", True) is not False  # a node or a runner may take them (decision 1129)
        assert "--package-path horizon_test_bench" in suite["command"]
        assert "STAR_USE_GPU_FOR_MERGE=0" in suite["command"]


def test_the_test_suite_proves_the_tests_ran() -> None:
    suite = _mason()["suite"]["test-horizon_test_bench"]
    assert suite["parser"] == "xctest"
    assert suite["min_tests"] >= 47


def test_a_change_to_the_package_selects_both_suites() -> None:
    assert set(SUITES) <= set(_mason()["impact"]["horizon_test_bench/**"])
