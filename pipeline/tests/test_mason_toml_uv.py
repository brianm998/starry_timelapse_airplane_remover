"""Every suite in .mason/mason.toml that runs uv goes only where uv is: local, or a node that reports it (task #1159;
docs/decisions/1129, "SwiftPM on a node")."""

import re
import tomllib
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
UV = re.compile(r"\buv\b")


def _uv_suites() -> dict[str, dict[str, Any]]:
    suites: dict[str, dict[str, Any]] = tomllib.loads((ROOT / ".mason/mason.toml").read_text())["suite"]
    return {
        name: suite
        for name, suite in suites.items()
        if any(UV.search(suite.get(k, "")) for k in ("command", "narrow_command"))
    }


def test_mason_toml_has_uv_suites() -> None:
    assert {"t0-pipeline-static", "test-pipeline"} <= _uv_suites().keys()


def test_every_uv_suite_stays_local_or_needs_uv() -> None:
    loose = [
        name
        for name, suite in _uv_suites().items()
        if suite.get("remote") is not False and "uv" not in suite.get("needs", [])
    ]
    assert not loose, f"uv suites with neither `remote = false` nor `needs = [\"uv\"]`: {loose}"
