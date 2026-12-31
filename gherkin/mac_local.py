#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""mac-local: when GitHub has no Mac for the full Gherkin run, prove its macOS features on one of our own.

Run on the coordinator by a MASON schedule: `gherkin/mac_local.py --repo owner/name --host <ssh host>`. It takes the newest
`Gherkin: full` run on develop, and only when that run is at most MAX_AGE old, not green, has a macOS job (in some attempt)
that GitHub never gave a runner, no job that really failed, and no `gherkin-mac-local` status on its commit yet. It then runs
gherkin/run-mac-local.sh on the host over ssh, in the clone $HOME/star-mac-local there. Only when all three clients are proved
does it post the commit status `gherkin-mac-local` = success and have rerun_unacquired.py rerun the run's `mac-proof` job (if
the run is over; else the run's completion event does). A red client posts `failure` and turns nothing green. Anything else
(the Mac busy, unreachable, a build that could not be set up, GitHub unreadable) posts nothing, so the next hour tries again.

One run at a time (a lock file). The host may not be this machine, nor an iMacPro1,1. See gherkin/README.md.
Commands go through `run(args) -> (returncode, stdout)` and `ssh(args, stdin, timeout) -> (returncode, output)`, so tests swap them.
"""

import argparse
import fcntl
import os
import re
import socket
import subprocess
import sys
import threading
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / ".github" / "scripts"))
import rerun_unacquired as ru  # noqa: E402

CLIENTS = ("cli", "mac-gui", "desktop")
REFUSED_MODEL = "iMacPro1,1"  # Garth: overheats
# below the schedule's 5h, so this process ends the run itself
TIMEOUT_S = int(4.75 * 3600)
LOCK = Path.home() / ".cache" / "star" / "gherkin-mac-local.lock"
RESULT = re.compile(r"^MAC-LOCAL-RESULT (cli|mac-gui|desktop) (proved|red) (\d+)$", re.M)
IDENTITY = ("sysctl -n hw.model", "ioreg -rd1 -c IOPlatformExpertDevice")

# On the test Mac: its own clone, clean at the sha (ignored build output stays, for the next build), then that commit's script.
BOOTSTRAP = """set -eu
sha=$1
repo=$2
dir="$HOME/star-mac-local"
lock="$HOME/.star-mac-local.lock"
other=$(cat "$lock/pid" 2>/dev/null || true)
if [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then echo "try later: run $other holds $lock"; exit 75; fi
if [ ! -d "$dir/.git" ]; then git clone -q "https://github.com/$repo.git" "$dir" || exit 2; touch "$dir/.git/star-mac-local"; fi
cd "$dir" || exit 2
if [ ! -f .git/star-mac-local ]; then echo "$dir is not a clone this made: left alone"; exit 2; fi
git fetch -q origin "$sha" || exit 2
{ git reset -q --hard && git clean -qfd && git checkout -q --detach "$sha"; } || exit 2
if [ ! -x gherkin/run-mac-local.sh ]; then echo "$sha has no gherkin/run-mac-local.sh"; exit 2; fi
exec gherkin/run-mac-local.sh "$sha" </dev/null
"""


def default_ssh(args, stdin, timeout):
    """Runs ssh, passing its output through as it comes and returning it too."""
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                         errors="replace")
    timer = threading.Timer(timeout, p.kill)
    timer.start()
    lines = []
    try:
        try:
            p.stdin.write(stdin or "")
            p.stdin.close()
        except BrokenPipeError:
            pass  # ssh ended before reading it; its exit status says why
        for line in p.stdout:
            lines.append(line)
            print(line, end="", flush=True)
        rc = p.wait()
    finally:
        timer.cancel()
    return rc, "".join(lines)


def ssh_args(host, *remote):
    return ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=30", "-o", "ServerAliveInterval=60", host, *remote]


def platform_uuid(text):
    m = re.search(r'"IOPlatformUUID"\s*=\s*"([^"]+)"', text)
    return m.group(1) if m else None


def local_names():
    name = socket.gethostname().lower()
    short = name.split(".")[0]
    return {"localhost", "127.0.0.1", "::1", name, short, f"{short}.local"}


def refusal(run, ssh, host):
    """(exit code, why) when the host may not be the test Mac or cannot be told apart, else None."""
    bare = host.rsplit("@", 1)[-1].lower()
    if host.startswith("-") or bare in local_names():
        return 3, f"{host} is this machine or not a host name"
    local = "".join(run(c.split())[1] for c in IDENTITY)
    rc, remote = ssh(ssh_args(host, "; ".join(IDENTITY)), None, 120)
    if rc != 0:
        return 1, f"{host} could not be reached"
    mine, theirs = platform_uuid(local), platform_uuid(remote)
    if not mine or not theirs:
        return 1, "the machines' identities could not be read"
    if mine == theirs:
        return 3, f"{host} is this machine"
    if REFUSED_MODEL in remote.split():
        return 3, f"{host} is an {REFUSED_MODEL}"
    return None


def survey(run, repo, info):
    """(a macOS job never got a runner, the name of a job that really failed or None), over every attempt."""
    dropped, seen = False, {}
    for attempt in range(1, (info.get("run_attempt") or 0) + 1):
        for job in ru.all_jobs(run, repo, info["id"], attempt):
            conclusion = job.get("conclusion")
            if conclusion in ru.OK_JOB or conclusion is None:  # None: still queued or running
                continue
            key = job.get("id")
            if key not in seen:
                seen[key] = ru.never_acquired(run, repo, job)[0]
            if not seen[key]:
                return dropped, str(job.get("name"))
            dropped = dropped or "macos" in str(job.get("name")).lower()
    return dropped, None


def pick(run, repo, now):
    """(the run to prove, "") or (None, why there is nothing to do)."""
    workflow = ru.GHERKIN_WORKFLOW.rsplit("/", 1)[1]
    full = [r for r in ru.runs_of(run, repo, workflow) if ru.is_nightly({**r, "path": ru.GHERKIN_WORKFLOW})]
    if not full:
        return None, "there is no full Gherkin run on develop"
    info = max(full, key=lambda r: r["id"])
    label, sha = f"run {info['id']}", info.get("head_sha")
    if info.get("conclusion") == "success":
        return None, f"{label} is already green"
    if now - ru.timestamp(info, "created_at") > ru.MAX_AGE:
        return None, f"{label} is more than {ru.MAX_AGE} old"
    if not re.fullmatch(r"[0-9a-f]{40}", str(sha)):
        raise ru.Unreadable(f"{label} has no head sha")
    if any(s.get("context") == ru.PROOF_CONTEXT for s in ru.statuses(run, repo, sha)):
        return None, f"{sha[:10]} already has a {ru.PROOF_CONTEXT} status"
    dropped, failed = survey(run, repo, info)
    if failed:
        return None, f"{label} has a real failure: {failed}"
    if not dropped:
        return None, f"no macOS job of {label} went without a runner"
    return info, ""


def post(run, repo, info, state, description):
    url = info.get("html_url")
    rc, _ = run(["gh", "api", f"repos/{repo}/statuses/{info['head_sha']}", "-f", f"state={state}",
                 "-f", f"context={ru.PROOF_CONTEXT}", "-f", f"description={description[:140]}",
                 *(["-f", f"target_url={url}"] if url else [])])
    return rc == 0


def prove(run, ssh, repo, host, info, now):
    """Runs the features on the host and posts what they showed. Returns the exit code."""
    sha = info["head_sha"]
    print(f"mac-local: proving the macOS features of {sha[:10]} (run {info['id']}) on {host}", flush=True)
    rc, out = ssh(ssh_args(host, "bash", "-s", "--", sha, repo), BOOTSTRAP, TIMEOUT_S)
    if rc == 75:
        print(f"mac-local: {host} is busy, trying later")
        return 0
    results = {client: (state, int(count)) for client, state, count in RESULT.findall(out)}
    red = [c for c in CLIENTS if results.get(c, ("",))[0] == "red"]
    if rc == 1 and red:
        posted = post(run, repo, info, "failure", f"red on {host}: {', '.join(red)}")
        print(f"mac-local: red: {', '.join(red)}; {'posted failure' if posted else 'the status could not be posted'}")
        return 1
    proved = all(results.get(c, ("", 0))[0] == "proved" and results[c][1] > 0 for c in CLIENTS)
    if rc != 0 or not proved:
        print(f"mac-local: nothing proved (exit {rc}), no status posted")
        return 1
    counts = ", ".join(f"{c} {results[c][1]}/{results[c][1]}" for c in CLIENTS)
    if not post(run, repo, info, "success", f"{counts} on {host}"):
        print("mac-local: proved, but the status could not be posted")
        return 1
    print(f"mac-local: posted success: {counts}")
    current = ru.gh_json(run, f"repos/{repo}/actions/runs/{info['id']}")
    if current.get("status") != "completed":
        print(f"mac-local: run {info['id']} is still going; its completion reruns mac-proof")
        return 0
    return ru.handle(run, repo, info["id"], now, False)


def main(argv=None, run=ru.default_run, ssh=default_ssh, now=None, lock=LOCK):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", required=True, help="owner/name")
    ap.add_argument("--host", required=True, help="the ssh host of the test Mac")
    args = ap.parse_args(argv)
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        ap.error("--repo must be owner/name")
    now = now or datetime.now(timezone.utc)

    os.makedirs(Path(lock).parent, exist_ok=True)
    with open(lock, "a") as held:
        try:
            fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("mac-local: another run is going")
            return 0
        try:
            refused = refusal(run, ssh, args.host)
            if refused and refused[0] == 3:
                print(f"mac-local: refused: {refused[1]}")
                return 3
            info, why = pick(run, args.repo, now)
            if info is None:
                print(f"mac-local: nothing to do: {why}")
                return 0
            if refused:
                print(f"mac-local: {refused[1]}")
                return refused[0]
            return prove(run, ssh, args.repo, args.host, info, now)
        except ru.Unreadable as e:
            print(f"mac-local: GitHub was unreadable: {e}")
            return 1


if __name__ == "__main__":
    sys.exit(main())
