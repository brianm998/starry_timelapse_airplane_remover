#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""already-proven: on a push to develop, which of pr-gate's heavy jobs already passed on this exact commit?

MASON lands by running pr-gate (workflow_dispatch) on `mason/ci/<batch>` and then fast-forwarding develop to that
very commit, so the push run would do the same work on the same SHA again. A landing run skips `macos` (its tests ran
on a MASON node). pr-gate's `macos` job no longer runs on a push (macos-nightly.yml runs it), so `macos_proven` has no
effect there.

Run by pr-gate.yml's `changes` job. Input (env): GITHUB_EVENT_NAME, GITHUB_REF, GITHUB_SHA, GITHUB_REPOSITORY,
GITHUB_RUN_ID, GH_TOKEN, DT_HASH (hashFiles of the StarDecisionTrees sources, as in the jobs' cache keys).
Output: `<job>_proven=true|false` lines on stdout (for GITHUB_OUTPUT); explanations on stderr.

A job is proven only when ALL of these hold, and any error or unreadable answer means nothing is proven:
  - the event is a push to develop;
  - a completed, successful pr-gate run of this repository (not a fork's, event workflow_dispatch or push, not this
    run) has head_sha equal to the pushed SHA, and in it the job itself concluded `success`. A skipped job proves
    nothing: a green run can contain skipped jobs;
  - develop already holds the Actions cache the job would save there. A cache saved on mason/ci/** is invisible to
    other refs, so while the key is missing on develop the job still runs here to save it.
Only `linux` and `macos` are decided. `desktop` always runs: a skipped matrix job is listed under its unexpanded
name, so MASON's develop watch would never see a red leg of it go green again.
gh is called through one runner function, `run(args) -> (returncode, stdout)`, so tests swap it.
"""

import json
import os
import subprocess
import sys
import time
import urllib.parse

WORKFLOW_PATH = ".github/workflows/pr-gate.yml"
EVENTS = ("workflow_dispatch", "push")
DEVELOP = "refs/heads/develop"
MAX_PAGES = 20
# No new gh call starts after BUDGET_S, and one call takes at most CALL_S: together they stay inside the step's
# timeout-minutes, so a slow API ends in "nothing proven" here and not in a failed step.
BUDGET_S = 180
CALL_S = 60
# job id in pr-gate.yml -> (the name GitHub gives the job, the prefix of the cache key it saves on develop)
JOBS = {
    "linux": ("Linux build + tests (ubuntu-24.04)", "dt-linux-swift6.4.4-"),
    "macos": ("macOS build + tests (macos-15)", "dt-macos15-"),
}


def default_run(args):
    p = subprocess.run(args, capture_output=True, text=True, timeout=CALL_S)
    return p.returncode, p.stdout


def within(run, seconds, clock):
    """`run`, refusing to start a call once `seconds` have passed."""
    end = clock() + seconds

    def limited(args):
        if clock() >= end:
            raise RuntimeError(f"out of time after {seconds} s")
        return run(args)

    return limited


def gh_json(run, path):
    rc, out = run(["gh", "api", path])
    if rc != 0:
        raise RuntimeError(f"gh api {path} failed")
    return json.loads(out)


def gh_pages(run, path, key):
    """Every item of a paged listing. Raises unless exactly as many came back as GitHub says there are."""
    items = []
    for page in range(1, MAX_PAGES + 1):
        answer = gh_json(run, f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
        batch, total = answer[key], answer["total_count"]
        items += batch
        if len(items) >= total:
            return items
        if not batch:
            break
    raise RuntimeError(f"incomplete listing of {path}: {len(items)} read")


def qualifies(info, repo, sha, this_run):
    """Is this a run whose successful jobs count as proof for `sha`?"""
    return (info.get("head_sha") == sha
            and info.get("status") == "completed"
            and info.get("conclusion") == "success"
            and info.get("event") in EVENTS
            and info.get("path") == WORKFLOW_PATH
            and (info.get("repository") or {}).get("full_name") == repo
            and (info.get("head_repository") or {}).get("full_name") == repo
            and str(info.get("id")) != this_run)


def passing_runs(run, repo, sha, this_run):
    """{job name: the newest qualifying run in which that job concluded success}."""
    runs = gh_pages(run, f"repos/{repo}/actions/workflows/pr-gate.yml/runs?head_sha={sha}", "workflow_runs")
    good = sorted((r for r in runs if qualifies(r, repo, sha, this_run)), key=lambda r: int(r["id"]), reverse=True)
    passed = {}
    for r in good:
        for j in gh_pages(run, f"repos/{repo}/actions/runs/{r['id']}/jobs?filter=latest", "jobs"):
            if j.get("status") == "completed" and j.get("conclusion") == "success":
                passed.setdefault(j.get("name"), r)
    return passed


def on_develop(run, repo, key):
    """Does develop hold an Actions cache with exactly this key? (the API's `key` filter is a prefix match)"""
    query = urllib.parse.urlencode({"ref": DEVELOP, "key": key})
    caches = gh_pages(run, f"repos/{repo}/actions/caches?{query}", "actions_caches")
    return any(c.get("key") == key and c.get("ref") == DEVELOP for c in caches)


def check(env, run=default_run, clock=time.monotonic):
    """Returns ({job id: proven}, messages)."""
    proven = dict.fromkeys(JOBS, False)
    if env.get("GITHUB_EVENT_NAME") != "push" or env.get("GITHUB_REF") != DEVELOP:
        return proven, ["not a push to develop: every job runs"]
    sha, repo, this_run = env.get("GITHUB_SHA", ""), env.get("GITHUB_REPOSITORY", ""), env.get("GITHUB_RUN_ID", "")
    dt_hash = env.get("DT_HASH", "")
    msgs, skips = [], []
    run = within(run, BUDGET_S, clock)
    try:
        if not sha or not repo:
            raise RuntimeError("GITHUB_SHA or GITHUB_REPOSITORY is empty")
        passed = passing_runs(run, repo, sha, this_run)
        for job, (name, cache) in JOBS.items():
            if name not in passed:
                msgs.append(f"{job} runs: no earlier successful pr-gate run of {sha} has a success for {name}")
            elif not dt_hash:
                msgs.append(f"{job} runs: DT_HASH is empty, cannot tell whether develop has its cache")
            elif not on_develop(run, repo, cache + dt_hash):
                msgs.append(f"{job} runs: develop has no {cache}{dt_hash} cache yet, so it runs to save it")
            else:
                proven[job] = True
                r = passed[name]
                skips.append(f"{job} in run {r['id']} on {r.get('head_branch')} ({r.get('html_url')})")
    except Exception as e:  # noqa: BLE001 - any doubt means everything runs
        return dict.fromkeys(JOBS, False), [f"::warning::already-proven: could not check, every job runs: {e!r}"]
    if skips:
        msgs.append(f"::notice::Skipped, already passed on this exact commit {sha}: " + "; ".join(skips))
    return proven, msgs


def main(env=None, run=default_run):
    proven, msgs = check(os.environ if env is None else env, run)
    for m in msgs:
        print(m, file=sys.stderr)
    for job, yes in proven.items():
        print(f"{job}_proven={'true' if yes else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
