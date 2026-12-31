# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of mac_local.py, the proof job's condition and the workflows. Run: python3 gherkin/tests/test_mac_local.py"""

import contextlib
import io
import json
import re
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "gherkin"))
import mac_local as ml  # noqa: E402

ru = ml.ru
REPO = "o/r"
SHA = "a" * 40
NOW = datetime(2026, 1, 10, 12, 0, tzinfo=timezone.utc)
MINE = '"IOPlatformUUID" = "COORDINATOR"'
BUILD = "build star, stard and the validators (macos-15)"
MSG = "The job was not acquired by Runner of type hosted even after multiple attempts"


def ago(**delta):
    return (NOW - timedelta(**delta)).strftime("%Y-%m-%dT%H:%M:%SZ")


def status(state="success", login="o", context="gherkin-mac-local"):
    return {"context": context, "state": state, "creator": {"login": login}}


def job(i, conclusion="cancelled", name=BUILD, steps=()):
    return {"id": i, "name": name, "conclusion": conclusion, "steps": list(steps)}


class Gh:
    """Stub of `gh api` and of the coordinator's own identity commands."""

    def __init__(self, jobs=None, statuses=(), attempts=None, **info):
        self.jobs = jobs if jobs is not None else [job(1), job(2, "skipped", "cli (macos-15)")]
        self.attempts = attempts
        self.statuses = {SHA: list(statuses)}
        self.info = {"id": 7, "path": ru.GHERKIN_WORKFLOW, "event": "workflow_dispatch",
                     "display_title": ru.FULL_GHERKIN, "head_branch": "develop", "head_repository": {"full_name": REPO},
                     "status": "completed", "conclusion": "failure", "run_attempt": 1, "head_sha": SHA,
                     "workflow_id": 5, "created_at": ago(hours=3), "updated_at": ago(hours=1),
                     "html_url": "https://x/7", **info}
        self.posted, self.reruns = [], []

    def __call__(self, args):
        if args[0] == "sysctl":
            return 0, "Mac14,3\n"
        if args[0] == "ioreg":
            return 0, MINE
        path = args[-1]
        if "-X" in args:
            self.reruns.append(path)
            return 0, ""
        if args[2].endswith(f"/statuses/{SHA}"):
            fields = dict(a.split("=", 1) for a in args[3:] if a != "-f")
            self.posted.append(fields)
            self.statuses[SHA].insert(0, status(fields["state"], context=fields["context"]))
            return 0, ""
        if "/statuses?" in path:
            return 0, json.dumps(self.statuses.get(re.search(r"commits/(\w+)/", path).group(1), []))
        if "/annotations" in path:
            return 0, json.dumps([{"message": MSG}])
        if "/jobs?" in path:
            attempt = int(re.search(r"attempts/(\d+)/", path).group(1))
            jobs = self.attempts[attempt - 1] if self.attempts else self.jobs
            return 0, json.dumps({"total_count": len(jobs), "jobs": jobs})
        if "/actions/workflows/" in path:
            return 0, json.dumps({"workflow_runs": [self.info]})
        return 0, json.dumps(self.info)


def results(cli="proved", gui="proved", desktop="proved"):
    states = {"cli": (cli, 16), "mac-gui": (gui, 82), "desktop": (desktop, 82)}
    return "".join(f"MAC-LOCAL-RESULT {c} {s} {n}\n" for c, (s, n) in states.items() if s)


class Ssh:
    def __init__(self, out=results(), rc=0, probe='Mac14,3\n"IOPlatformUUID" = "MARMOT"\n', probe_rc=0):
        self.out, self.rc, self.probe, self.probe_rc = out, rc, probe, probe_rc
        self.runs = []

    def __call__(self, args, stdin, timeout):
        if stdin is None:
            return self.probe_rc, self.probe
        self.runs.append((args, stdin))
        return self.rc, self.out


def go(gh, ssh, host="marmot"):
    out = io.StringIO()
    with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(out):
        rc = ml.main(["--repo", REPO, "--host", host], gh, ssh, NOW, Path(tmp) / "lock")
    return rc, out.getvalue()


class ProofTests(unittest.TestCase):
    def proved(self, statuses, sha=SHA):
        gh = Gh()
        gh.statuses = {SHA: list(statuses)}
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(ru.main(["--repo", REPO, "--mac-proof", sha], gh, now=NOW), 0)
        return out.getvalue().strip()

    def test_only_the_owners_newest_success_on_this_sha_counts(self):
        self.assertEqual(self.proved([status()]), "true")
        self.assertEqual(self.proved([status(context="ci"), status()]), "true")
        self.assertEqual(self.proved([]), "false")
        self.assertEqual(self.proved([status(login="someone")]), "false")
        self.assertEqual(self.proved([status(login="someone"), status()]), "false")
        self.assertEqual(self.proved([status("failure"), status()]), "false")
        self.assertEqual(self.proved([status()], sha="b" * 40), "false")

    def test_an_unreadable_answer_is_no_proof(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(ru.main(["--repo", REPO, "--mac-proof", SHA], lambda args: (1, ""), now=NOW), 0)
        self.assertEqual(out.getvalue(), "false\n")


class MacLocalTests(unittest.TestCase):
    def test_all_three_proved_posts_success_and_reruns_the_proof_job(self):
        jobs = [job(1), job(2, "success", ru.PROOF_JOB)]
        gh, ssh = Gh(jobs), Ssh()
        rc, out = go(gh, ssh)
        self.assertEqual((rc, [p["state"] for p in gh.posted]), (0, ["success"]), out)
        self.assertEqual(gh.posted[0]["description"], "cli 16/16, mac-gui 82/82, desktop 82/82 on marmot")
        self.assertEqual(gh.reruns, [f"repos/{REPO}/actions/jobs/2/rerun"], out)
        self.assertEqual(ssh.runs[0][0][-5:], ["bash", "-s", "--", SHA, REPO])

    def test_a_run_still_going_is_left_to_its_completion(self):
        gh = Gh(status="in_progress", conclusion=None)
        rc, out = go(gh, Ssh())
        self.assertEqual((rc, len(gh.posted), gh.reruns), (0, 1, []), out)

    def test_a_red_client_posts_failure(self):
        gh = Gh()
        rc, out = go(gh, Ssh(results(gui="red"), rc=1))
        self.assertEqual((rc, [p["state"] for p in gh.posted], gh.reruns), (1, ["failure"], []), out)
        self.assertIn("mac-gui", gh.posted[0]["description"])

    def test_a_partial_or_unfinished_run_posts_nothing(self):
        for ssh in (Ssh(results(desktop=None)), Ssh(results(), rc=2), Ssh("", rc=255), Ssh("", rc=2),
                    Ssh(results(gui="red"), rc=0)):
            gh = Gh()
            rc, out = go(gh, ssh)
            self.assertEqual((rc, gh.posted, gh.reruns), (1, [], []), out)
        gh = Gh()
        rc, out = go(gh, Ssh("", rc=75))
        self.assertEqual((rc, gh.posted), (0, []), out)

    def test_nothing_to_do(self):
        green = [job(1, "success")]
        for why, gh in (("already green", Gh(conclusion="success")),
                        ("status", Gh(statuses=[status()])),
                        ("status", Gh(statuses=[status("failure")])),
                        ("old", Gh(created_at=ago(hours=49))),
                        ("no full Gherkin run", Gh(display_title="Gherkin: uiFrameKeys")),
                        ("went without a runner", Gh(green)),
                        ("went without a runner", Gh([job(1, name="cli (ubuntu-24.04)")])),
                        ("real failure", Gh([job(1), job(2, "failure", steps=[{"name": "s"}])])),
                        ("real failure", Gh(run_attempt=2, attempts=[[job(1, "failure")], [job(2)]]))):
            ssh = Ssh()
            rc, out = go(gh, ssh)
            self.assertEqual((rc, ssh.runs, gh.posted), (0, [], []), out)
            self.assertIn(why, out)

    def test_a_job_dropped_in_an_earlier_attempt_counts(self):
        ssh = Ssh()
        go(Gh(run_attempt=2, attempts=[[job(1)], [job(2, None)]], status="in_progress", conclusion=None), ssh)
        self.assertEqual(len(ssh.runs), 1)

    def test_refused_machines(self):
        cases = [("localhost", Ssh()), ("me@localhost", Ssh()), ("-oProxyCommand=x", Ssh()),
                 ("alias-of-here", Ssh(probe=f"Mac14,3\n{MINE}\n")),
                 ("garth", Ssh(probe='iMacPro1,1\n"IOPlatformUUID" = "GARTH"\n'))]
        for host, ssh in cases:
            gh = Gh()
            out = io.StringIO()
            with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(out):
                rc = ml.main(["--repo", REPO, f"--host={host}"], gh, ssh, NOW, Path(tmp) / "lock")
            self.assertEqual((rc, ssh.runs, gh.posted), (3, [], []), f"{host}: {out.getvalue()}")
        script = (ROOT / "gherkin" / "run-mac-local.sh").read_text()
        self.assertRegex(script, r'"\$model" = "iMacPro1,1" \]; then .*exit 3')


def jobs_of(name):
    """{job id: its block} of a workflow."""
    text = (ROOT / ".github" / "workflows" / name).read_text().split("\njobs:\n", 1)[1]
    parts = re.split(r"(?m)^  ([\w-]+):\n", text)
    return dict(zip(parts[1::2], parts[2::2]))


class WorkflowTests(unittest.TestCase):
    def test_workflow_conditions(self):
        jobs = jobs_of("gherkin.yml")
        proof = jobs["mac-proof"]
        self.assertIn(f"    name: {ru.PROOF_JOB}\n", proof)
        self.assertIn("runs-on: ubuntu-24.04", proof)
        self.assertRegex(proof, r"(?m)^      statuses: read$")
        self.assertIn("proved: ${{ steps.p.outputs.proved }}", proof)
        full = re.search(r"(?m)^    if: (.*)$", jobs["quarantine-expiry"]).group(1)
        self.assertIn("FULL: ${{ " + full + " }}", proof)
        skipped = "needs.mac-proof.outputs.proved != 'true'"
        for name in ("build-macos", "ffmpeg-macos", "opencv-macos"):
            self.assertRegex(jobs[name], r"(?m)^    needs: (mac-proof|\[mac-proof, .*\])$")
            self.assertIn(skipped, jobs[name])
        # the legs are skipped with build-macos; smoke-macos never runs in a full run
        for name in ("cli-macos", "mac-gui", "desktop-macos"):
            self.assertIn("needs.build-macos.result == 'success'", jobs[name])
        self.assertIn("&& inputs.smoke\n", jobs["smoke-macos"])
        macos = {n for n, b in jobs.items() if re.search(r"(?m)^    runs-on: macos", b)}
        self.assertEqual(macos, {"smoke-macos", "build-macos", "cli-macos", "mac-gui", "desktop-macos"})

    def test_callers_grant_what_the_called_workflow_asks(self):
        directory = ROOT / ".github" / "workflows"
        callers = [(f.name, block) for f in directory.glob("*.yml") for block in jobs_of(f.name).values()
                   if "uses: ./.github/workflows/gherkin.yml" in block]
        self.assertTrue(callers)
        for name, block in callers:
            self.assertRegex(block, r"(?m)^      statuses: read$", name)
        self.assertRegex(jobs_of("rerun-unacquired.yml")["rerun"], r"(?m)^      statuses: read\b")


if __name__ == "__main__":
    unittest.main()
