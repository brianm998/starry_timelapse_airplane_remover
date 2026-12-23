#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""rerun-unacquired: rerun a develop push run that is red only because GitHub never gave a job a runner.

Such a job ends `cancelled` with no steps and the annotation "The job was not acquired by Runner of type hosted even
after multiple attempts", and the run concludes `failure` although no code ran. rerun-unacquired.yml calls this when a
develop push workflow completes. `rerun-failed-jobs` is asked for only when ALL of these hold:
  * the run is a completed `push` run of this repository's develop that concluded `failure` or `cancelled`;
  * every job of its latest attempt that did not end success/skipped/neutral is cancelled, has no steps and carries
    that annotation, and there is at least one. A job cancelled by hand has no annotation;
  * its attempt is at most MAX_RERUNS (so at most that many automatic reruns);
  * its head sha is still develop's tip. Each workflow's per-ref concurrency group keeps only one pending run, so
    rerunning an older commit could displace the newest one.
Anything unreadable means no rerun. MASON's mason/** branches are its own and are never touched.

Prints one line: what was decided and why. Exit 1 only when the rerun was decided and GitHub refused it.
gh is called through one runner function, `run(args) -> (returncode, stdout)`, so tests swap it.
"""

import argparse
import json
import subprocess
import sys

BRANCH = "develop"
MAX_RERUNS = 3
OK_JOB = {"success", "skipped", "neutral"}
RED_RUN = {"failure", "cancelled"}
NOT_ACQUIRED = "The job was not acquired by Runner"


class Unreadable(Exception):
    """GitHub could not be asked, or its answer is not the expected shape."""


def default_run(args):
    p = subprocess.run(args, capture_output=True, text=True)
    if p.returncode != 0:
        print(p.stderr.strip(), file=sys.stderr)
    return p.returncode, p.stdout


def gh_json(run, path, kind=dict):
    rc, out = run(["gh", "api", path])
    if rc != 0:
        raise Unreadable(f"gh api {path} failed")
    try:
        data = json.loads(out)
    except ValueError:
        raise Unreadable(f"gh api {path} did not answer JSON") from None
    if not isinstance(data, kind):
        raise Unreadable(f"gh api {path} answered an unexpected shape")
    return data


def all_jobs(run, repo, run_id, attempt):
    """Every job of one attempt, over all pages. A short list is an unreadable answer, never a smaller run."""
    jobs, page = [], 1
    while True:
        path = f"repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100&page={page}"
        data = gh_json(run, path)
        total, batch = data.get("total_count"), data.get("jobs")
        if not isinstance(total, int) or not isinstance(batch, list) or not all(isinstance(j, dict) for j in batch):
            raise Unreadable(f"gh api {path} answered an unexpected shape")
        jobs += batch
        if len(jobs) >= total:
            return jobs
        if not batch:
            raise Unreadable(f"run {run_id} lists {total} jobs but only {len(jobs)} could be read")
        page += 1


def classify(run, repo, run_id, attempt):
    """(True, reason) when the attempt's only failures are jobs that never got a runner."""
    bad = [j for j in all_jobs(run, repo, run_id, attempt) if j.get("conclusion") not in OK_JOB]
    if not bad:
        return False, "no job of the run failed or was cancelled"
    for job in bad:
        name = job.get("name")
        if job.get("conclusion") != "cancelled":
            return False, f"job {name!r} concluded {job.get('conclusion')}"
        if job.get("steps") != []:
            return False, f"job {name!r} was cancelled after it got steps"
        # a job's id is its check run's id
        notes = gh_json(run, f"repos/{repo}/check-runs/{job.get('id')}/annotations?per_page=100", list)
        if not any(isinstance(n, dict) and NOT_ACQUIRED in str(n.get("message")) for n in notes):
            return False, f"job {name!r} was cancelled without the 'not acquired by Runner' annotation"
    return True, f"{len(bad)} job(s) never got a runner and nothing else failed"


def decide(run, repo, run_id):
    """(rerun, reason)."""
    info = gh_json(run, f"repos/{repo}/actions/runs/{run_id}")
    event, branch = info.get("event"), info.get("head_branch")
    head_repo = (info.get("head_repository") or {}).get("full_name")
    if event != "push":
        return False, f"the run's event is {event}, not push"
    if branch != BRANCH:
        return False, f"the run is on {branch}, not {BRANCH}"
    if head_repo != repo:
        return False, f"the run's head repository is {head_repo}, not {repo}"
    if info.get("status") != "completed" or info.get("conclusion") not in RED_RUN:
        return False, f"the run is {info.get('status')} / {info.get('conclusion')}, not a completed red run"
    attempt, sha = info.get("run_attempt"), info.get("head_sha")
    if not isinstance(attempt, int) or not sha:
        raise Unreadable("the run has no attempt number or head sha")
    if attempt > MAX_RERUNS:
        return False, f"attempt {attempt} is past the limit of {MAX_RERUNS} automatic reruns"
    ok, why = classify(run, repo, run_id, attempt)
    if not ok:
        return False, why
    # asked last, so as little time as possible passes between this answer and the rerun
    tip = (gh_json(run, f"repos/{repo}/git/ref/heads/{BRANCH}").get("object") or {}).get("sha")
    if not tip:
        raise Unreadable(f"the tip of {BRANCH} could not be read")
    if tip != sha:
        return False, f"{why}, but its commit {sha[:10]} is no longer {BRANCH}'s tip ({tip[:10]})"
    return True, f"{why} (attempt {attempt}, {sha[:10]})"


def main(argv=None, run=default_run):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", required=True, help="owner/name")
    ap.add_argument("--run-id", required=True, type=int)
    ap.add_argument("--dry-run", action="store_true", help="decide and print, rerun nothing")
    args = ap.parse_args(argv)
    head = f"rerun-unacquired: run {args.run_id}:"
    try:
        rerun, reason = decide(run, args.repo, args.run_id)
    except Unreadable as e:
        print(f"::warning::{head} no rerun, GitHub was unreadable: {e}")
        return 0
    if not rerun:
        print(f"{head} no rerun: {reason}")
        return 0
    if args.dry_run:
        print(f"{head} would rerun the failed jobs (dry run): {reason}")
        return 0
    rc, _ = run(["gh", "api", "-X", "POST", f"repos/{args.repo}/actions/runs/{args.run_id}/rerun-failed-jobs"])
    if rc != 0:
        print(f"::error::{head} GitHub refused the rerun: {reason}")
        return 1
    print(f"{head} rerunning the failed jobs: {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
