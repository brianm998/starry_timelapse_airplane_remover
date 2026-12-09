from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from starpipe import land as land_mod
from starpipe.checks import runner
from starpipe.config import Config

from .fakes import sh


def fake_plan(t0: list[str]) -> Callable[[list[str]], SimpleNamespace]:
    def plan(_paths: list[str]) -> SimpleNamespace:
        return SimpleNamespace(t0=t0, t1=list, reasons={})
    return plan


def fake_run(results: list[Any]) -> Callable[..., list[Any]]:
    def run(*_a: Any, **_k: Any) -> list[Any]:
        return results
    return run


@pytest.fixture
def rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    bare, repo = tmp_path / "remote.git", tmp_path / "clone"
    sh(tmp_path, "git", "init", "-q", "--bare", "-b", "develop", str(bare))
    sh(tmp_path, "git", "clone", "-q", str(bare), str(repo))
    for k, v in (("user.email", "t@t"), ("user.name", "t")):
        sh(repo, "git", "config", k, v)
    sh(repo, "git", "checkout", "-q", "-b", "develop")
    (repo / "a.txt").write_text("a\n")
    (repo / "dirty.txt").write_text("clean\n")
    sh(repo, "git", "add", "-A")
    sh(repo, "git", "commit", "-q", "-m", "base")
    sh(repo, "git", "push", "-q", "origin", "develop")
    sh(repo, "git", "checkout", "-q", "-b", "feature")
    (repo / "wf.yml").write_text("fix\n")
    sh(repo, "git", "add", "-A")
    sh(repo, "git", "commit", "-q", "-m", "feature")
    sh(repo, "git", "checkout", "-q", "develop")
    monkeypatch.setattr(runner, "run_plan", fake_run([]))
    monkeypatch.setattr("starpipe.land.impact.plan_for", fake_plan([]))
    return SimpleNamespace(bare=bare, repo=repo, cfg=Config(remote="origin"), tmp=tmp_path)


def remote_develop(rig: SimpleNamespace) -> str:
    return sh(rig.bare, "git", "rev-parse", "develop").strip()


def worktrees(rig: SimpleNamespace) -> int:
    return len(sh(rig.repo, "git", "worktree", "list").strip().splitlines())


def snapshot(repo: Path) -> tuple[str, str, bytes, bytes, str]:
    return (sh(repo, "git", "status", "--porcelain"), sh(repo, "git", "rev-parse", "HEAD"),
            (repo / "dirty.txt").read_bytes(), (repo / "wf.yml").read_bytes(), sh(repo, "git", "diff", "HEAD"))


def test_land_leaves_dirty_main_checkout_untouched(rig: SimpleNamespace) -> None:
    (rig.repo / "dirty.txt").write_text("edited\n")
    (rig.repo / "wf.yml").write_text("untracked and conflicting\n")
    before, old = snapshot(rig.repo), remote_develop(rig)
    done = land_mod.land(rig.repo, rig.cfg, "feature")
    assert snapshot(rig.repo) == before
    assert remote_develop(rig) == done.sha != old
    assert any("checked out at" in n for n in done.notes)
    assert worktrees(rig) == 1


def test_unchecked_out_develop_advanced(rig: SimpleNamespace) -> None:
    sh(rig.repo, "git", "checkout", "-q", "feature")
    done = land_mod.land(rig.repo, rig.cfg, "feature")
    assert sh(rig.repo, "git", "rev-parse", "develop").strip() == done.sha == remote_develop(rig)


def test_refuses_when_develop_moved(rig: SimpleNamespace) -> None:
    def move() -> None:
        sh(rig.repo, "git", "commit", "-q", "--allow-empty", "-m", "other")
        sh(rig.repo, "git", "push", "-q", "origin", "develop")

    with pytest.raises(land_mod.LandError, match="moved"):
        land_mod.land(rig.repo, rig.cfg, "feature", before_publish=move)
    assert "feature" not in sh(rig.bare, "git", "log", "--format=%s", "develop")
    assert worktrees(rig) == 1


def test_refuses_on_red_check(rig: SimpleNamespace, monkeypatch: pytest.MonkeyPatch) -> None:
    red = SimpleNamespace(green=False, check="t1:x", status="fail", log="/l")
    monkeypatch.setattr(runner, "run_plan", fake_run([red]))
    monkeypatch.setattr("starpipe.land.impact.plan_for", fake_plan(["t1:x"]))
    old = remote_develop(rig)
    with pytest.raises(land_mod.LandError, match="t1:x"):
        land_mod.land(rig.repo, rig.cfg, "feature")
    assert remote_develop(rig) == old
    assert worktrees(rig) == 1


def test_refuses_on_conflict(rig: SimpleNamespace) -> None:
    sh(rig.repo, "git", "checkout", "-q", "-b", "other", "develop")
    (rig.repo / "wf.yml").write_text("different\n")
    sh(rig.repo, "git", "add", "-A")
    sh(rig.repo, "git", "commit", "-q", "-m", "other")
    sh(rig.repo, "git", "push", "-q", "origin", "other:develop")
    sh(rig.repo, "git", "checkout", "-q", "develop")
    old = remote_develop(rig)
    with pytest.raises(land_mod.LandError, match="conflicts"):
        land_mod.land(rig.repo, rig.cfg, "feature")
    assert remote_develop(rig) == old
    assert worktrees(rig) == 1


def test_checked_out_develop_reported(rig: SimpleNamespace) -> None:
    local = sh(rig.repo, "git", "rev-parse", "develop").strip()
    done = land_mod.land(rig.repo, rig.cfg, "feature")
    assert sh(rig.repo, "git", "rev-parse", "develop").strip() == local != done.sha


def test_missing_branch_refuses(rig: SimpleNamespace) -> None:
    with pytest.raises(land_mod.LandError, match="not found"):
        land_mod.land(rig.repo, rig.cfg, "nope")
    assert worktrees(rig) == 1


def test_checks_see_the_build_artifacts_and_the_originals_survive(rig: SimpleNamespace, monkeypatch: pytest.MonkeyPatch) -> None:
    """The throwaway worktree gets the gitignored build inputs (without them every T1 build fails on a missing OpenCV
    header), and removing the worktree afterwards leaves the main checkout's copies alone."""
    header = rig.repo / "opencv" / "include" / "opencv2" / "core.hpp"
    header.parent.mkdir(parents=True)
    header.write_text("// opencv\n")
    (rig.repo / ".git" / "info" / "exclude").write_text("opencv/\n")
    seen: list[tuple[bool, bool]] = []

    def run(_plan: Any, wt: Path, *_a: Any, **_k: Any) -> list[Any]:
        link = wt / "opencv" / "include"
        seen.append((link.is_symlink(), (link / "opencv2" / "core.hpp").is_file()))
        return []

    monkeypatch.setattr(runner, "run_plan", run)
    land_mod.land(rig.repo, rig.cfg, "feature")
    assert seen == [(True, True)]
    assert header.read_text() == "// opencv\n"
    assert worktrees(rig) == 1
