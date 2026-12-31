#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""release-guard: refuse a release/* tag whose commit develop's checks did not pass.

Runs as the first job of cli.yml and kotlin-client.yml; every signing, TestFlight and release job needs it.
Input (env): GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY, GH_TOKEN, GITHUB_EVENT_NAME.

On a tag `refs/tags/release/<version>` or `refs/tags/release/<version>-<build>` (MASON; build is all digits) all four conditions are checked (every failure is reported, not just the first):
  1. <version> equals the output of `perl version.pl` in StarCore/ (latestVersion in Config.swift);
  2. the gated commit is an ancestor of origin/develop or origin/main;
  3. a pr-gate run succeeded for the gated commit;
  4. Gherkin passed, by the first of these that holds:
     a. a `Gherkin: full` run on the gated commit (or the tagged one) succeeded. Such a run may have had its macOS
        features proved on our own Mac instead of GitHub's (its `mac-proof` job and the `gherkin-mac-local` status,
        gherkin/README.md), with every macOS job skipped;
     b. a `Gherkin: full` run on develop succeeded on an ancestor of the gated commit, and no file changed between
        that ancestor and the gated commit matches the `on.pull_request.paths` globs of gherkin-smoke.yml (read
        from the gated commit). This is the nightly's own rule (gherkin_nightly_decide.py, whose
        `relevant_globs` and `path_matches` are reused): the nightly skips a commit that changed nothing Gherkin
        looks at, so demanding a run on that exact sha would demand one that is never made. The newest qualifying
        run is taken. If the globs or the run list cannot be read, 4b does not apply;
     c. release-waivers/<version>.md in the tagged tree waives what failed (format in that file's reader,
        `parse_waiver`).
The gated commit is the tagged one, or its first parent when the tagged commit is a version bump: it changes only
the `latestVersion` line of StarCore/Sources/StarCore/Config.swift (adding or removing the file's final newline
alongside it is tolerated, since MASON's release runner has done that).

Anything else (a branch push, workflow_dispatch) is a no-op, so `needs: release-guard` is harmless there.
Git and gh are called through one runner function, `run(args, cwd=None) -> (returncode, stdout)`, so tests swap it.
"""

import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gherkin_nightly_decide as gnd  # noqa: E402

CONFIG = "StarCore/Sources/StarCore/Config.swift"
TAG_PREFIX = "refs/tags/release/"
OK_JOB = {"success", "skipped", "neutral"}


def split_tag(tag):
    """`1.0.1-17` -> ('1.0.1', '17'); `1.0.1` -> ('1.0.1', None). Only an all-digit suffix is a build,
    so a pre-release such as `1.0.1-rc1` stays part of the version."""
    m = re.fullmatch(r"(.+?)(?:-(\d+))?", tag)
    return m.group(1), m.group(2)


def default_run(args, cwd=None):
    p = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    return p.returncode, p.stdout


def gh_json(run, path):
    rc, out = run(["gh", "api", path])
    if rc != 0:
        raise RuntimeError(f"gh api {path} failed")
    return json.loads(out)


def is_bump_commit(run, sha):
    """True when sha changes, against its first parent, only the latestVersion line of Config.swift
    (and possibly the file's final newline, which is added or removed without counting as a change)."""
    rc, names = run(["git", "diff", "--name-only", f"{sha}^1", sha])
    if rc != 0 or names.split() != [CONFIG]:
        return False
    rc_old, old = run(["git", "show", f"{sha}^1:{CONFIG}"])
    rc_new, new = run(["git", "show", f"{sha}:{CONFIG}"])
    if rc_old != 0 or rc_new != 0:
        return False
    # drop exactly one final newline from each side, then compare line by line
    old = old[:-1] if old.endswith("\n") else old
    new = new[:-1] if new.endswith("\n") else new
    old_lines, new_lines = old.split("\n"), new.split("\n")
    if len(old_lines) != len(new_lines):
        return False
    changed = [(o, n) for o, n in zip(old_lines, new_lines) if o != n]
    return len(changed) == 1 and "latestVersion" in changed[0][0] and "latestVersion" in changed[0][1]


def full_run_on_ancestor(run, repo, gated):
    """(run, reason): the newest green `Gherkin: full` run on develop whose sha is an ancestor of `gated` with no
    gherkin-relevant file changed since (the nightly's rule). run is None, with the reason, when there is none."""
    rc, yml = run(["git", "show", f"{gated}:{gnd.PATHS_PATH}"])
    if rc != 0:
        return None, f"{gnd.PATHS_PATH} not readable at {gated}"
    try:
        globs = gnd.relevant_globs(yml)
    except ValueError as e:
        return None, f"gherkin globs unreadable: {e}"
    try:
        runs = gh_json(run, f"repos/{repo}/actions/workflows/{gnd.WORKFLOW_FILE}/runs?branch=develop&status=success&per_page=50").get("workflow_runs", [])
    except (RuntimeError, ValueError) as e:
        return None, f"could not list green develop Gherkin runs: {e}"
    greens = [r for r in runs if r.get("display_title") == gnd.FULL_TITLE and r.get("conclusion") == "success" and r.get("head_sha")]
    greens.sort(key=lambda r: int(r.get("id", 0)), reverse=True)
    for r in greens:
        base = r["head_sha"]
        if run(["git", "merge-base", "--is-ancestor", base, gated])[0] != 0:
            continue
        rc, out = run(["git", "diff", "--name-only", base, gated])
        if rc != 0:
            continue
        if not any(gnd.path_matches(f, globs) for f in out.splitlines()):
            return r, ""
    return None, "no green full run on an ancestor with only gherkin-irrelevant changes since"


def parse_waiver(text):
    """Returns (run, waived, problems). Lines: `run: <run id> [-- reason]` or `run: none -- <reason>`;
    one `waive: <job name substring> -- <reason>` per accepted failing job."""
    run_id, waived, problems = None, [], []
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("run:"):
            body = line[4:].strip()
            head, _, reason = body.partition(" -- ")
            run_id = head.strip()
            if run_id == "none" and not reason.strip():
                problems.append("`run: none` needs a reason after ` -- `")
        elif line.startswith("waive:"):
            sub, sep, reason = line[6:].partition(" -- ")
            if not sub.strip() or not sep or not reason.strip():
                problems.append(f"waive line needs `waive: <job substring> -- <reason>`: {line}")
            else:
                waived.append(sub.strip())
    if run_id is None:
        problems.append("no `run:` line")
    return run_id, waived, problems


def check_waiver(run, repo, sha, gated, version):
    """Returns None when a waiver covers the failure, else the reason it does not."""
    rc, text = run(["git", "show", f"{sha}:release-waivers/{version}.md"])
    if rc != 0:
        return f"no waiver release-waivers/{version}.md in the tagged tree"
    run_id, waived, problems = parse_waiver(text)
    if problems:
        return "waiver unusable: " + "; ".join(problems)
    if run_id == "none":
        return None
    if not run_id.isdigit():
        return f"waiver run id is not a number: {run_id}"
    try:
        info = gh_json(run, f"repos/{repo}/actions/runs/{run_id}")
        if info.get("head_sha") not in (gated, sha):
            return f"waived run {run_id} is for {info.get('head_sha')}, not {gated} or {sha}"
        if info.get("status") != "completed":
            return f"waived run {run_id} has not completed"
        jobs = gh_json(run, f"repos/{repo}/actions/runs/{run_id}/jobs?per_page=100").get("jobs", [])
    except (RuntimeError, ValueError) as e:
        return f"waived run {run_id} unreadable: {e}"
    failed = [j.get("name", "") for j in jobs if j.get("conclusion") not in OK_JOB]
    if not failed and info.get("conclusion") != "success":
        return f"waived run {run_id} concluded {info.get('conclusion')} with no failed job to waive"
    missed = [n for n in failed if not any(w in n for w in waived)]
    if missed:
        return f"waiver misses failed job(s) of run {run_id}: " + "; ".join(missed)
    return None


def check(env, run=default_run, root="."):
    """Returns (messages, errors): messages are info lines, errors the failed conditions."""
    ref = env.get("GITHUB_REF", "")
    sha = env.get("GITHUB_SHA", "")
    repo = env.get("GITHUB_REPOSITORY", "")
    msgs, errs = [], []
    if not ref.startswith(TAG_PREFIX):
        msgs.append("release-guard: not a release tag, nothing to check")
        if env.get("GITHUB_EVENT_NAME") == "workflow_dispatch" and ref not in ("refs/heads/develop", "refs/heads/main"):
            msgs.append(f"::warning::release-guard: signing runs from an unchecked ref ({ref})")
        return msgs, errs
    tag = ref[len(TAG_PREFIX):]
    version, build = split_tag(tag)

    rc, out = run(["perl", "version.pl"], cwd=os.path.join(root, "StarCore"))
    found = out.strip()
    if rc != 0 or found != version:
        errs.append(("version", f"tag says {version!r}{f" (build {build} stripped from {tag!r})" if build else ""} but StarCore/version.pl says {found!r}",
                     f"bump latestVersion in {CONFIG} or tag release/{found or '<version>'}{f'-{build}' if build else ''}"))

    gated = sha
    if is_bump_commit(run, sha):
        rc, parent = run(["git", "rev-parse", f"{sha}^1"])
        gated = parent.strip()
        msgs.append(f"release-guard: {sha} only bumps latestVersion; checking its parent {gated}")
    else:
        msgs.append(f"release-guard: checking the tagged commit {sha}")

    run(["git", "fetch", "--no-tags", "origin", "develop", "main"])
    on_branch = any(run(["git", "merge-base", "--is-ancestor", gated, f"origin/{b}"])[0] == 0 for b in ("develop", "main"))
    if not on_branch:
        errs.append(("ancestry", f"{gated} is not an ancestor of origin/develop or origin/main",
                     "tag a commit that is on develop or main"))

    try:
        n = gh_json(run, f"repos/{repo}/actions/workflows/pr-gate.yml/runs?head_sha={gated}&status=success&per_page=1").get("total_count", 0)
    except (RuntimeError, ValueError) as e:
        n = 0
        msgs.append(f"release-guard: could not read pr-gate runs: {e}")
    if n < 1:
        errs.append(("pr-gate", f"no successful pr-gate run for {gated}", "land the commit through MASON so pr-gate runs on it"))

    green, reason = False, ""
    try:
        for s in dict.fromkeys([gated, sha]):
            runs = gh_json(run, f"repos/{repo}/actions/workflows/gherkin.yml/runs?head_sha={s}&per_page=50").get("workflow_runs", [])
            if any(r.get("display_title") == "Gherkin: full" and r.get("conclusion") == "success" for r in runs):
                green = True
    except (RuntimeError, ValueError) as e:
        reason = f" (could not read Gherkin runs: {e})"
    if not green and not reason:
        anc, why_not = full_run_on_ancestor(run, repo, gated)
        if anc is not None:
            green = True
            msgs.append(f"release-guard: no Gherkin: full run on {gated}, but run {anc.get('id')} on its ancestor {anc['head_sha']} "
                        f"was green and nothing gherkin-relevant changed since")
        else:
            reason = f" ({why_not})"
    if not green:
        why = check_waiver(run, repo, sha, gated, version)
        if why is None:
            msgs.append(f"release-guard: no green Gherkin: full run, but release-waivers/{version}.md covers it")
        else:
            errs.append(("gherkin", f"no green `Gherkin: full` run for {gated} or {sha}{reason}; {why}",
                         f"dispatch one on the tag (gh workflow run gherkin.yml --ref release/{tag}) or commit release-waivers/{version}.md"))
    return msgs, errs


def main(env=None, run=default_run, root="."):
    env = os.environ if env is None else env
    msgs, errs = check(env, run, root)
    for m in msgs:
        print(m)
    for cond, found, _ in errs:
        print(f"::error::release-guard: {cond}: {found}")
    if errs:
        print("release-guard: refused. To fix:")
        for cond, _, fix in errs:
            print(f"  - {cond}: {fix}")
        return 1
    if env.get("GITHUB_REF", "").startswith(TAG_PREFIX):
        print("release-guard: all four conditions hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
