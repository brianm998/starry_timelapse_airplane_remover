#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""rerun-unacquired: rerun a run of develop that is red only because GitHub never gave a job a runner.

Such a job ends `cancelled` with no steps and the annotation "The job was not acquired by Runner of type hosted even
after multiple attempts", and the run concludes `failure` although no code ran. rerun-unacquired.yml calls this when a
watched workflow completes, and on a schedule with `--sweep`. `rerun-failed-jobs` is asked for only when ALL of these
hold:
  * the run is a completed run of this repository's develop that concluded `failure` or `cancelled`;
  * it is a `push` run, or one of the nightly macOS checks: macos-nightly.yml (scheduled or dispatched), or
    gherkin.yml's full run (`Gherkin: full`, dispatched by gherkin-nightly.yml or by hand);
  * every job of its latest attempt that did not end success/skipped/neutral is cancelled, has no steps and carries
    that annotation, and there is at least one. A job cancelled by hand has no annotation;
  * its attempt is at most MAX_RERUNS for a push run, MAX_NIGHTLY_RERUNS for a nightly one (so at most that many
    automatic reruns). A release needs a green full Gherkin run, whose many macOS jobs get runners a few at a time;
    each rerun starts only the jobs still missing one, and MAX_AGE bounds a nightly run too.
Each workflow's per-ref concurrency group keeps only one pending run, so a rerun must never displace a newer one:
  * a push run: its head sha is still develop's tip;
  * a nightly run (develop has moved on by the time it ends): no run of the same workflow is queued or running on
    develop, no newer run with the same title exists, and it is at most MAX_AGE old (its artifacts last 3 days).
Anything unreadable means no rerun. MASON's mason/** branches are its own and are never touched.

When our own Mac has proved the macOS features of a full Gherkin run's commit (a `gherkin-mac-local` status, posted by
gherkin/mac_local.py) and only macOS jobs were dropped, the run's `mac-proof` job is rerun instead of its failed jobs:
it reads the status anew and the macOS jobs, which depend on it, are skipped. `--mac-proof SHA` prints `true` or
`false`: whether that commit is proved, which is what `mac-proof` itself asks.

`--sweep` looks at the newest run of each nightly check, in case no `workflow_run` event came for it (the full Gherkin
run is dispatched with GITHUB_TOKEN), and leaves a run alone until it has been complete for SETTLE.

Prints one line per run: what was decided and why. Exit 1 only when a rerun was decided and GitHub refused it.
gh is called through one runner function, `run(args) -> (returncode, stdout)`, so tests swap it.
"""

import argparse
import json
import subprocess
import sys
from datetime import datetime, timedelta, timezone

BRANCH = "develop"
MAX_RERUNS = 3
MAX_NIGHTLY_RERUNS = 12
OK_JOB = {"success", "skipped", "neutral"}
RED_RUN = {"failure", "cancelled"}
NOT_ACQUIRED = "The job was not acquired by Runner"
NIGHTLY_WORKFLOW = ".github/workflows/macos-nightly.yml"
GHERKIN_WORKFLOW = ".github/workflows/gherkin.yml"
FULL_GHERKIN = "Gherkin: full"  # also gherkin_nightly_decide.py's FULL_TITLE
NIGHTLIES = (NIGHTLY_WORKFLOW, GHERKIN_WORKFLOW)
MAX_AGE = timedelta(hours=48)
SETTLE = timedelta(minutes=15)
PROOF_CONTEXT = "gherkin-mac-local"  # the commit status gherkin/mac_local.py posts
PROOF_JOB = "macOS features proved on our Mac"  # the name of gherkin.yml's mac-proof job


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


def never_acquired(run, repo, job):
    """(True, "") for a job GitHub cancelled without ever giving it a runner, else (False, why it is not one)."""
    name = job.get("name")
    if job.get("conclusion") != "cancelled":
        return False, f"job {name!r} concluded {job.get('conclusion')}"
    if job.get("steps") != []:
        return False, f"job {name!r} was cancelled after it got steps"
    # a job's id is its check run's id
    notes = gh_json(run, f"repos/{repo}/check-runs/{job.get('id')}/annotations?per_page=100", list)
    if not any(isinstance(n, dict) and NOT_ACQUIRED in str(n.get("message")) for n in notes):
        return False, f"job {name!r} was cancelled without the 'not acquired by Runner' annotation"
    return True, ""


def has_unacquired(run, repo, run_id, attempt):
    """Some job of this attempt never got a runner, so the run did not check everything it was started for."""
    return any(never_acquired(run, repo, j)[0] for j in all_jobs(run, repo, run_id, attempt)
               if j.get("conclusion") == "cancelled")


def classify(run, repo, run_id, attempt):
    """(True, reason) when the attempt's only failures are jobs that never got a runner."""
    bad = [j for j in all_jobs(run, repo, run_id, attempt) if j.get("conclusion") not in OK_JOB]
    if not bad:
        return False, "no job of the run failed or was cancelled"
    for job in bad:
        ok, why = never_acquired(run, repo, job)
        if not ok:
            return False, why
    return True, f"{len(bad)} job(s) never got a runner and nothing else failed"


def workflow_path(info):
    return str(info.get("path")).split("@")[0]


def is_nightly(info):
    """A run of one of the nightly macOS checks."""
    path, event = workflow_path(info), info.get("event")
    if path == NIGHTLY_WORKFLOW:
        return event in ("schedule", "workflow_dispatch")
    return path == GHERKIN_WORKFLOW and event == "workflow_dispatch" and info.get("display_title") == FULL_GHERKIN


def timestamp(info, key):
    try:
        return datetime.fromisoformat(str(info.get(key)).replace("Z", "+00:00")).astimezone(timezone.utc)
    except ValueError:
        raise Unreadable(f"the run has no readable {key}") from None


def runs_of(run, repo, workflow):
    """The newest runs of a workflow (its id or file name) on develop."""
    path = f"repos/{repo}/actions/workflows/{workflow}/runs?branch={BRANCH}&per_page=100"
    runs = gh_json(run, path).get("workflow_runs")
    if not isinstance(runs, list) or not all(isinstance(r, dict) and isinstance(r.get("id"), int) for r in runs):
        raise Unreadable(f"gh api {path} answered an unexpected shape")
    return runs


def in_the_way(run, repo, run_id, info):
    """Why rerunning this nightly run could displace or repeat another run of its workflow, or None."""
    workflow = info.get("workflow_id")
    if not isinstance(workflow, int):
        raise Unreadable("the run has no workflow id")
    for other in runs_of(run, repo, workflow):
        if other["id"] == run_id:
            continue
        if other.get("status") != "completed":
            return f"run {other['id']} of the same workflow is {other.get('status')}"
        if other["id"] > run_id and other.get("display_title") == info.get("display_title"):
            return f"the newer run {other['id']} replaces it"
    return None


def decide(run, repo, run_id, now):
    """(rerun, reason)."""
    info = gh_json(run, f"repos/{repo}/actions/runs/{run_id}")
    event, branch = info.get("event"), info.get("head_branch")
    head_repo = (info.get("head_repository") or {}).get("full_name")
    nightly = is_nightly(info)
    if event != "push" and not nightly:
        return False, f"the run's event is {event}, not push, and it is not a nightly macOS run"
    if branch != BRANCH:
        return False, f"the run is on {branch}, not {BRANCH}"
    if head_repo != repo:
        return False, f"the run's head repository is {head_repo}, not {repo}"
    if info.get("status") != "completed" or info.get("conclusion") not in RED_RUN:
        return False, f"the run is {info.get('status')} / {info.get('conclusion')}, not a completed red run"
    attempt, sha = info.get("run_attempt"), info.get("head_sha")
    if not isinstance(attempt, int) or not sha:
        raise Unreadable("the run has no attempt number or head sha")
    limit = MAX_NIGHTLY_RERUNS if nightly else MAX_RERUNS
    if attempt > limit:
        return False, f"attempt {attempt} is past the limit of {limit} automatic reruns"
    if nightly and now - timestamp(info, "created_at") > MAX_AGE:
        return False, f"the run is more than {MAX_AGE} old, too old for its artifacts"
    ok, why = classify(run, repo, run_id, attempt)
    if not ok:
        return False, why
    # asked last, so as little time as possible passes between this answer and the rerun
    if nightly:
        blocker = in_the_way(run, repo, run_id, info)
        if blocker:
            return False, f"{why}, but {blocker}"
    else:
        tip = (gh_json(run, f"repos/{repo}/git/ref/heads/{BRANCH}").get("object") or {}).get("sha")
        if not tip:
            raise Unreadable(f"the tip of {BRANCH} could not be read")
        if tip != sha:
            return False, f"{why}, but its commit {sha[:10]} is no longer {BRANCH}'s tip ({tip[:10]})"
    return True, f"{why} (attempt {attempt}, {sha[:10]})"


def statuses(run, repo, sha):
    """Every commit status of a sha, newest first (GitHub's order)."""
    page = 1
    while True:
        batch = gh_json(run, f"repos/{repo}/commits/{sha}/statuses?per_page=100&page={page}", list)
        if not all(isinstance(s, dict) for s in batch):
            raise Unreadable(f"the statuses of {sha} have an unexpected shape")
        yield from batch
        if len(batch) < 100:
            return
        page += 1


def mac_proof(run, repo, sha):
    """Whether the newest `gherkin-mac-local` status of sha is a success posted by the repository's owner."""
    newest = next((s for s in statuses(run, repo, sha) if s.get("context") == PROOF_CONTEXT), None)
    if newest is None or newest.get("state") != "success":
        return False
    return (newest.get("creator") or {}).get("login") == repo.split("/")[0]


def proof_job(run, repo, run_id):
    """The id of the run's mac-proof job, when rerunning it is how to finish this run; else None (rerun the failed jobs).

    Only for a full Gherkin run whose every failed job is a macOS one and whose commit is proved: a dropped Linux or
    Windows job does not depend on mac-proof, so rerunning that alone would leave it failed."""
    try:
        info = gh_json(run, f"repos/{repo}/actions/runs/{run_id}")
        if workflow_path(info) != GHERKIN_WORKFLOW or not is_nightly(info):
            return None
        jobs = all_jobs(run, repo, run_id, info.get("run_attempt"))
        if any("macos" not in str(j.get("name")).lower() for j in jobs if j.get("conclusion") not in OK_JOB):
            return None
        if not mac_proof(run, repo, info.get("head_sha")):
            return None
        return next((j.get("id") for j in jobs if j.get("name") == PROOF_JOB), None)
    except Unreadable:
        return None


def handle(run, repo, run_id, now, dry_run):
    """Decide about one run and act. Returns the exit code."""
    head = f"rerun-unacquired: run {run_id}:"
    try:
        rerun, reason = decide(run, repo, run_id, now)
    except Unreadable as e:
        print(f"::warning::{head} no rerun, GitHub was unreadable: {e}")
        return 0
    if not rerun:
        print(f"{head} no rerun: {reason}")
        return 0
    job = proof_job(run, repo, run_id)
    if job is None:
        what, path = "the failed jobs", f"repos/{repo}/actions/runs/{run_id}/rerun-failed-jobs"
    else:
        what, path = "the mac-proof job (our Mac proved the macOS features)", f"repos/{repo}/actions/jobs/{job}/rerun"
    if dry_run:
        print(f"{head} would rerun {what} (dry run): {reason}")
        return 0
    rc, _ = run(["gh", "api", "-X", "POST", path])
    if rc != 0:
        print(f"::error::{head} GitHub refused the rerun: {reason}")
        return 1
    print(f"{head} rerunning {what}: {reason}")
    return 0


def sweep(run, repo, now, dry_run):
    """handle() the newest run of each nightly check, once it has been complete for SETTLE."""
    code = 0
    for path in NIGHTLIES:
        name = path.rsplit("/", 1)[1]
        head = f"rerun-unacquired: sweep of {name}:"
        try:
            listed = [r for r in runs_of(run, repo, name) if is_nightly({**r, "path": path})]
            newest = max(listed, key=lambda r: r["id"], default=None)
            if newest is None:
                print(f"{head} no nightly run yet")
            elif newest.get("status") != "completed" or newest.get("conclusion") not in RED_RUN:
                print(f"{head} run {newest['id']} is {newest.get('status')} / {newest.get('conclusion')}")
            elif now - timestamp(newest, "updated_at") < SETTLE:
                print(f"{head} run {newest['id']} only just ended; its own completion event handles it")
            else:
                code = max(code, handle(run, repo, newest["id"], now, dry_run))
        except Unreadable as e:
            print(f"::warning::{head} no rerun, GitHub was unreadable: {e}")
    return code


def main(argv=None, run=default_run, now=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", required=True, help="owner/name")
    what = ap.add_mutually_exclusive_group(required=True)
    what.add_argument("--run-id", type=int)
    what.add_argument("--sweep", action="store_true", help="look at the newest run of each nightly macOS check")
    what.add_argument("--mac-proof", metavar="SHA", help="print true if our Mac proved this commit, else false")
    ap.add_argument("--dry-run", action="store_true", help="decide and print, rerun nothing")
    args = ap.parse_args(argv)
    now = now or datetime.now(timezone.utc)
    if args.mac_proof:
        try:
            proved = mac_proof(run, args.repo, args.mac_proof)
        except Unreadable as e:
            print(f"rerun-unacquired: no proof, GitHub was unreadable: {e}", file=sys.stderr)
            proved = False
        print("true" if proved else "false")
        return 0
    if args.sweep:
        return sweep(run, args.repo, now, args.dry_run)
    return handle(run, args.repo, args.run_id, now, args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
