"""The decision_tree_generator suites set up their own worktree and need no network (task #1543)."""

import json
import tomllib
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[2]
PREFIX = (
    "bash .mason/scripts/link-artifacts.sh; "
    "bash .mason/scripts/seed-swiftpm.sh decision_tree_generator && "
)
BUILD, TEST = "build-decision_tree_generator", "test-decision_tree_generator"


def _config() -> dict[str, Any]:
    return tomllib.loads((ROOT / ".mason/mason.toml").read_text())


@pytest.mark.parametrize("name", [BUILD, TEST])
def test_suite_links_then_seeds_and_runs_offline(name: str) -> None:
    config = _config()
    assert name in config["step"]["test"]["suites"]
    suite = config["suite"][name]
    # Placeable: a node (marmot) seeds SwiftPM from the artifacts cache, a GitHub runner fetches.
    assert suite.get("remote", True) is not False
    command = suite["command"]
    # `;` after the link script: a missing artifact this package does not need must not fail it.
    assert command.startswith(PREFIX)
    assert "STAR_USE_GPU_FOR_MERGE=0" in command
    assert "--disable-build-manifest-caching" in command
    assert "--skip-update" in command
    assert "--package-path decision_tree_generator" in command


def test_resolved_file_pins_the_remote_dependencies() -> None:
    resolved = json.loads((ROOT / "decision_tree_generator/Package.resolved").read_text())
    assert {pin["identity"] for pin in resolved["pins"]} == {"semaphore", "swift-argument-parser"}
