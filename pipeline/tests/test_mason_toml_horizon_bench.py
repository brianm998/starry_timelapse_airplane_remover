"""horizon_test_bench has MASON suites that run before landing and need no network (task #1429)."""

import json
import os
import subprocess
import tomllib
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[2]
SEED = ROOT / ".mason/scripts/seed-swiftpm.sh"
BUILD, TEST = "build-horizon_test_bench", "test-horizon_test_bench"


def _toml(name: str) -> dict[str, Any]:
    return tomllib.loads((ROOT / ".mason" / name).read_text())


@pytest.mark.parametrize("name", [BUILD, TEST])
def test_suite_runs_in_the_test_step_offline(name: str) -> None:
    config = _toml("mason.toml")
    assert name in config["step"]["test"]["suites"]
    suite = config["suite"][name]
    # Placeable: a node (marmot) seeds SwiftPM from the artifacts cache, a GitHub runner fetches.
    assert suite.get("remote", True) is not False
    command = suite["command"]
    assert command.startswith("bash .mason/scripts/link-artifacts.sh; bash .mason/scripts/seed-swiftpm.sh horizon_test_bench && ")
    assert "STAR_USE_GPU_FOR_MERGE=0" in command
    assert "--skip-update" in command
    assert "--package-path horizon_test_bench" in command


def test_build_suite_compiles_the_test_code() -> None:
    assert "--build-tests" in _toml("mason.toml")["suite"][BUILD]["command"]


def test_impact_selects_the_bench_suites() -> None:
    impact = _toml("mason.toml")["impact"]
    # Other gates may select the bench paths too (the horizon corpus gate), so only membership is pinned.
    assert {BUILD, TEST} <= set(impact["horizon_test_bench/**"])
    for upstream in ("logging/**", "StarCpp/**", "StarCore/**"):
        assert BUILD in impact[upstream], upstream


def test_the_landing_batch_runs_the_bench_tests() -> None:
    tiers = {t["name"]: t["suites"] for t in _toml("landing.toml")["tier"]}
    assert TEST in tiers["batch"]


def test_resolved_file_pins_the_remote_dependencies() -> None:
    resolved = json.loads((ROOT / "horizon_test_bench/Package.resolved").read_text())
    assert {pin["identity"] for pin in resolved["pins"]} == {"semaphore", "swift-argument-parser"}


ARGS_URL = "https://github.com/apple/swift-argument-parser"
OTHER_URL = "https://github.com/example/unrelated.git"


def _bare_repo(cache: Path, name: str, url: str) -> None:
    repo = cache / name
    repo.mkdir(parents=True)
    (repo / "config").write_text(f'[remote "origin"]\n\turl = {url}\n')
    (repo / "HEAD").write_text("ref: refs/heads/main\n")


def _package(tmp_path: Path) -> Path:
    package = tmp_path / "pkg"
    package.mkdir()
    (package / "Package.resolved").write_text(json.dumps({"pins": [{"location": ARGS_URL}], "version": 3}))
    return package


def _seed(cache: Path, *args: Path, artifacts: Path | None = None) -> subprocess.CompletedProcess[str]:
    # The artifacts directory defaults to one beside the cache that the tests leave empty unless they fill it.
    node = artifacts if artifacts is not None else cache.parent / "artifacts"
    env = {**os.environ, "STAR_SWIFTPM_CACHE": str(cache), "STAR_ARTIFACTS": str(node)}
    command = ["bash", str(SEED), *map(str, args)]
    return subprocess.run(command, env=env, capture_output=True, text=True, check=False)


def test_seed_copies_only_the_pinned_repository(tmp_path: Path) -> None:
    cache = tmp_path / "cache"
    _bare_repo(cache, "swift-argument-parser-abc", ARGS_URL)
    _bare_repo(cache, "unrelated-def", OTHER_URL)
    package = _package(tmp_path)
    run = _seed(cache, package)
    assert run.returncode == 0, run.stderr
    repositories = package / ".build/repositories"
    assert [p.name for p in repositories.iterdir()] == ["swift-argument-parser-abc"]
    assert (repositories / "swift-argument-parser-abc/HEAD").read_text() == "ref: refs/heads/main\n"


def test_seed_falls_back_to_the_node_artifacts_cache(tmp_path: Path) -> None:
    # A MASON node's user has no SwiftPM cache of its own; the pins live under the artifacts directory.
    artifacts = tmp_path / "artifacts"
    _bare_repo(artifacts / "swiftpm/repositories", "swift-argument-parser-node", ARGS_URL)
    package = _package(tmp_path)
    run = _seed(tmp_path / "no-cache", package, artifacts=artifacts)
    assert run.returncode == 0, run.stderr
    assert [p.name for p in (package / ".build/repositories").iterdir()] == ["swift-argument-parser-node"]


def test_seed_prefers_the_users_own_cache(tmp_path: Path) -> None:
    cache = tmp_path / "cache"
    _bare_repo(cache, "swift-argument-parser-own", ARGS_URL)
    artifacts = tmp_path / "artifacts"
    _bare_repo(artifacts / "swiftpm/repositories", "swift-argument-parser-node", ARGS_URL)
    package = _package(tmp_path)
    run = _seed(cache, package, artifacts=artifacts)
    assert run.returncode == 0, run.stderr
    assert [p.name for p in (package / ".build/repositories").iterdir()] == ["swift-argument-parser-own"]


def test_seed_leaves_an_existing_repository_alone(tmp_path: Path) -> None:
    cache = tmp_path / "cache"
    _bare_repo(cache, "swift-argument-parser-abc", ARGS_URL)
    scratch = tmp_path / "scratch"
    existing = scratch / "repositories/swift-argument-parser-abc"
    existing.mkdir(parents=True)
    (existing / "mine").write_text("kept")
    run = _seed(cache, _package(tmp_path), scratch)
    assert run.returncode == 0, run.stderr
    assert [p.name for p in existing.iterdir()] == ["mine"]


@pytest.mark.parametrize("make_cache", [False, True])
def test_seed_succeeds_without_a_cached_repository(tmp_path: Path, make_cache: bool) -> None:
    cache = tmp_path / "cache"
    if make_cache:
        cache.mkdir()
    package = _package(tmp_path)
    run = _seed(cache, package)
    assert run.returncode == 0, run.stderr
    assert ARGS_URL in run.stdout
    assert not (package / ".build/repositories").exists()


def test_seed_fails_without_a_resolved_file(tmp_path: Path) -> None:
    run = _seed(tmp_path / "cache", tmp_path)
    assert run.returncode != 0
    assert "Package.resolved does not exist" in run.stderr
