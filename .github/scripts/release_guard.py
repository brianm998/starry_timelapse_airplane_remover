#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""release-guard: refuse a release/* tag whose commit develop's checks did not pass.

Runs as the first job of cli.yml and kotlin-client.yml; every signing, TestFlight and release job needs it.
Input (env): GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY, GH_TOKEN, GITHUB_EVENT_NAME.

On a tag `refs/tags/release/<version>` or `refs/tags/release/<version>-<build>` (MASON; build is all digits) all four conditions are checked (every failure is reported, not just the first):
  1. <version> equals the output of `perl version.pl` in StarCore/ (latestVersion in Config.swift);
  2. the gated commit is an ancestor of origin/develop or origin/main;
  3. a pr-gate run succeeded for the gated commit;
  4. a `Gherkin: full` run on the gated commit (or the tagged one) succeeded, or release-waivers/<version>.md
     in the tagged tree waives what failed (format in that file's reader, `parse_waiver`).
The gated commit is the tagged one, or its first parent when the tagged commit is a version bump: it changes only
the `latestVersion` line of StarCore/Sources/StarCore/Config.swift.

Anything else (a branch push, workflow_dispatch) is a no-op, so `needs: release-guard` is harmless there.
Git and gh are called through one runner function, `run(args, cwd=None) -> (returncode, stdout)`, so tests swap it.
"""

import json
import os
import re
import subprocess
import sys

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
    """True when sha changes, against its first parent, only the latestVersion line of Config.swift."""
    rc, names = run(["git", "diff", "--name-only", f"{sha}^1", sha])
    if rc != 0 or names.split() != [CONFIG]:
        return False
    rc, diff = run(["git", "diff", "-U0", f"{sha}^1", sha, "--", CONFIG])
    if rc != 0:
        return False
    removed = [l for l in diff.splitlines() if l.startswith("-") and not l.startswith("---")]
    added = [l for l in diff.splitlines() if l.startswith("+") and not l.startswith("+++")]
    return len(removed) == 1 and len(added) == 1 and "latestVersion" in removed[0] and "latestVersion" in added[0]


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
