"""`starpipe land <branch>`: land a finished branch on develop from a throwaway worktree.

The main checkout usually has develop checked out with uncommitted work, so `git merge --ff-only` there is unsafe. This
merges in a detached worktree cut from origin/develop, runs the checks the change needs, and publishes only a fast-forward
of develop. No other working tree or index is ever touched; a local develop that is checked out somewhere is left alone.
"""

from __future__ import annotations

import shutil
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from . import adapter_star as star
from . import gitutil, worktrees
from .checks import impact, runner
from .config import Config


class LandError(Exception):
    """A refusal: the message says why and nothing was published."""


@dataclass
class Landed:
    sha: str
    old: str
    notes: list[str]
    published: bool = True


def _fetch(root: Path, cfg: Config, base: str) -> str:
    if cfg.remote == "https":
        gitutil.remote_fetch(root, cfg.owner, cfg.repo, base)
    else:
        gitutil.git(root, "fetch", "--quiet", "origin", f"+refs/heads/{base}:refs/remotes/origin/{base}")
    tip = gitutil.rev_parse(root, f"refs/remotes/origin/{base}")
    if not tip:
        raise LandError(f"origin/{base} not found")
    return tip


def _publish(root: Path, cfg: Config, sha: str, base: str) -> None:
    try:
        if cfg.remote == "https":
            gitutil.remote_push_ref(root, cfg.owner, cfg.repo, sha, base)
        else:
            gitutil.git(root, "push", "--quiet", "origin", f"{sha}:refs/heads/{base}")
    except RuntimeError as exc:
        raise LandError(f"{base} was not advanced (not a fast-forward, or the push failed): {exc}") from exc
    gitutil.git(root, "update-ref", f"refs/remotes/origin/{base}", sha)


def _main_checkout(root: Path) -> Path:
    """The checkout that holds the build artifacts: `root` may itself be a worktree, whose copies are links."""
    return Path(gitutil.git(root, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()).parent


def land(root: Path, cfg: Config, branch: str, *, base: str = "develop", run_checks: bool = True, dry_run: bool = False,
         say: Callable[[str], None] = lambda _m: None,
         before_publish: Callable[[], None] | None = None) -> Landed:
    sha = (gitutil.rev_parse(root, f"refs/heads/{branch}") or gitutil.rev_parse(root, f"refs/remotes/origin/{branch}")
           or gitutil.rev_parse(root, branch))
    if not sha:
        raise LandError(f"branch {branch!r} not found (looked for a local branch, origin/{branch}, and a commit)")
    tip = _fetch(root, cfg, base)
    if gitutil.is_ancestor(root, sha, tip):
        raise LandError(f"nothing to land: {branch} is already in {base}")

    tmp = Path(tempfile.mkdtemp(prefix="starpipe-land-"))
    wt = tmp / "wt"
    try:
        gitutil.git(root, "worktree", "add", "--quiet", "--detach", str(wt), tip)
        ident: list[str] = []
        if not gitutil.run(wt, "config", "user.email")[1].strip():
            ident = ["-c", "user.name=starpipe", "-c", "user.email=starpipe@localhost"]
        ff = gitutil.is_ancestor(root, tip, sha)
        code, out = gitutil.run(wt, *ident, "merge", "--quiet", "--no-edit", "--ff-only" if ff else "--no-ff", sha)
        if code != 0:
            gitutil.run(wt, "merge", "--abort")
            raise LandError(f"{branch} conflicts with {base}: rebase the branch onto origin/{base}.\n{out.strip()[-400:]}")
        merged = gitutil.head_sha(wt)
        # The T1 builds need the gitignored build inputs (OpenCV, StarDecisionTrees, ...), as a ticket worktree does.
        worktrees.link_artifacts(_main_checkout(root), wt)

        base_ref = tip
        changed = gitutil.changed_paths(wt, base_ref)
        plan = impact.plan_for(changed)
        if run_checks:
            tiers = {"t0", "t1"}
        else:
            tiers = {"t0"}
        say(f"{len(changed)} changed path(s); checks: {', '.join(plan.t0 + (plan.t1() if 't1' in tiers else [])) or 'none'}")
        results = runner.run_plan(plan, wt, base_ref, tiers, say=say)
        expected = [*plan.t0] + (plan.t1() if "t1" in tiers else [])
        bad = [r for r in results if not r.green]
        if bad or len(results) != len(expected):
            names = ", ".join(f"{r.check} ({r.status}; log {r.log})" for r in bad) or "a check did not run"
            raise LandError(f"checks are not green, nothing published: {names}")

        if dry_run:
            return Landed(merged, tip, [f"dry run: would advance {base} {tip[:10]} -> {merged[:10]}"], published=False)
        if before_publish:
            before_publish()
        now = _fetch(root, cfg, base)
        if now != tip and not gitutil.is_ancestor(root, now, merged):
            raise LandError(f"{base} moved during the checks ({tip[:10]} -> {now[:10]}); rerun `starpipe land {branch}`")
        _publish(root, cfg, merged, base)
    finally:
        for rel in star.ARTIFACT_LINKS:  # links first, so nothing below can follow one into the main checkout
            if (wt / rel).is_symlink():
                (wt / rel).unlink()
        gitutil.run(root, "worktree", "remove", "--force", str(wt))
        shutil.rmtree(tmp, ignore_errors=True)
        gitutil.run(root, "worktree", "prune")

    notes = [f"{base} advanced {tip[:10]} -> {merged[:10]} on origin"]
    holder = gitutil.worktree_branches(root).get(base)
    local = gitutil.rev_parse(root, f"refs/heads/{base}")
    if holder is not None:
        notes.append(f"{base} is checked out at {holder}; origin/{base} is now {merged[:10]}. "
                     f"There run `git merge --ff-only origin/{base}` when its tree allows.")
    elif local and gitutil.is_ancestor(root, local, merged):
        gitutil.git(root, "update-ref", f"refs/heads/{base}", merged, local)
        notes.append(f"local {base} fast-forwarded to {merged[:10]}")
    elif local:
        notes.append(f"local {base} is not an ancestor of the result and was left alone")
    return Landed(merged, tip, notes)
