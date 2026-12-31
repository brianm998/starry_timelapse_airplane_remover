# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of rerun_unacquired.py. Run: cd .github/scripts && python3 -m unittest test_rerun_unacquired"""

import contextlib
import io
import json
import re
import sys
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import rerun_unacquired as ru  # noqa: E402

REPO = "o/r"
TIP = "a" * 40
MSG = "The job was not acquired by Runner of type hosted even after multiple attempts"
NOW = datetime(2026, 1, 10, 12, 0, tzinfo=timezone.utc)
NIGHTLY = ".github/workflows/macos-nightly.yml"
GHERKIN = ".github/workflows/gherkin.yml"


def ago(**delta):
    return (NOW - timedelta(**delta)).strftime("%Y-%m-%dT%H:%M:%SZ")


def nightly(path=NIGHTLY, event="schedule", title="macOS nightly", **info):
    return {"path": path, "event": event, "display_title": title, "workflow_id": 5, "created_at": ago(hours=3),
            "updated_at": ago(hours=1), **info}


def gherkin(**info):
    return nightly(GHERKIN, "workflow_dispatch", "Gherkin: full", **info)


def other(i, status="completed", title="macOS nightly", conclusion="success", **info):
    return {"id": i, "status": status, "conclusion": conclusion, "display_title": title, "event": "workflow_dispatch",
            **info}


def job(i, conclusion="cancelled", steps=()):
    return {"id": i, "name": f"job {i}", "conclusion": conclusion, "steps": list(steps)}


class Gh:
    """Stub for `gh api`: one run, its jobs (in pages of `page_size`), their annotations and develop's tip."""

    def __init__(self, jobs=None, page_size=100, notes=None, tip=TIP, fail=None, total=None, post_rc=0,
                 others=(), lists=None, **info):
        self.jobs = [job(1), job(2, "success")] if jobs is None else jobs
        self.page_size, self.notes, self.tip = page_size, notes or {}, tip
        self.fail, self.total, self.post_rc = fail, total, post_rc
        self.others, self.lists = list(others), lists or {}
        self.info = {"event": "push", "head_branch": "develop", "head_repository": {"full_name": REPO},
                     "status": "completed", "conclusion": "failure", "run_attempt": 1, "head_sha": TIP, **info}
        self.calls, self.posts = [], []

    def __call__(self, args):
        path = args[-1]
        self.calls.append(path)
        if self.fail and self.fail in path:
            return 1, ""
        if "-X" in args:
            self.posts.append(path)
            return self.post_rc, ""
        if "/annotations" in path:
            i = int(re.search(r"check-runs/(\d+)/", path).group(1))
            return 0, json.dumps(self.notes.get(i, [{"message": MSG}, {"message": "capacity notice"}]))
        if "/jobs?" in path:
            page = int(re.search(r"&page=(\d+)", path).group(1))
            batch = self.jobs[(page - 1) * self.page_size:page * self.page_size]
            return 0, json.dumps({"total_count": self.total or len(self.jobs), "jobs": batch})
        if "/actions/workflows/" in path:
            workflow = re.search(r"workflows/([^/]+)/runs", path).group(1)
            runs = self.lists[workflow] if workflow in self.lists else [{**self.info, "id": 7}, *self.others]
            return 0, json.dumps({"workflow_runs": runs})
        if "git/ref/heads/develop" in path:
            return 0, json.dumps({"object": {"sha": self.tip}})
        return 0, json.dumps(self.info)


def go(gh, *extra):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = ru.main(["--repo", REPO, "--run-id", "7", *extra], gh, now=NOW)
    lines = out.getvalue().splitlines()
    assert len(lines) == 1, lines
    return rc, lines[0]


class RerunTests(unittest.TestCase):
    def assert_rerun(self, gh):
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, [f"repos/{REPO}/actions/runs/7/rerun-failed-jobs"]), line)
        self.assertIn("rerunning", line)

    def assert_declined(self, why, **kw):
        gh = Gh(**kw)
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, []), line)
        self.assertIn("no rerun", line)
        self.assertIn(why, line)

    def test_unacquired_job_is_rerun(self):
        self.assert_rerun(Gh())

    def test_several_unacquired_and_skipped_and_neutral(self):
        self.assert_rerun(Gh(jobs=[job(1), job(2), job(3, "skipped"), job(4, "neutral")]))

    def test_cancelled_run_is_rerun(self):
        self.assert_rerun(Gh(conclusion="cancelled"))

    def test_event(self):
        for event in ("pull_request", "workflow_dispatch", "schedule"):
            self.assert_declined("not push", event=event)

    def test_branch(self):
        for branch in ("main", "mason/ci/1", "mason/run/1"):
            self.assert_declined("not develop", head_branch=branch)

    def test_head_repository(self):
        self.assert_declined("head repository", head_repository={"full_name": "fork/r"})
        self.assert_declined("head repository", head_repository=None)

    def test_run_state(self):
        for conclusion in ("success", "skipped", "timed_out", None):
            self.assert_declined("not a completed red run", conclusion=conclusion)
        self.assert_declined("not a completed red run", status="in_progress")

    def test_attempt_limit(self):
        for attempt in (1, 2, 3):
            self.assert_rerun(Gh(run_attempt=attempt))
        self.assert_declined("past the limit", run_attempt=4)

    def test_latest_attempts_jobs_are_read(self):
        gh = Gh(run_attempt=2)
        go(gh)
        self.assertTrue(any("/runs/7/attempts/2/jobs?" in c for c in gh.calls), gh.calls)

    def test_not_the_tip(self):
        self.assert_declined("no longer develop's tip", tip="b" * 40)

    def test_one_real_failure(self):
        for conclusion in ("failure", "timed_out", "action_required", None):
            self.assert_declined("concluded", jobs=[job(1), job(2, conclusion, [{"name": "s"}])])

    def test_cancelled_with_steps(self):
        self.assert_declined("got steps", jobs=[job(1, steps=[{"name": "s"}])])

    def test_cancelled_by_hand_has_no_annotation(self):
        self.assert_declined("annotation", notes={1: []})
        self.assert_declined("annotation", jobs=[job(1), job(2)], notes={2: [{"message": "The run was canceled by @x."}]})

    def test_nothing_failed(self):
        self.assert_declined("no job of the run", jobs=[job(1, "success")])
        self.assert_declined("no job of the run", jobs=[])

    def test_pagination(self):
        jobs = [job(i, "success") for i in range(1, 5)] + [job(5)]
        self.assert_rerun(Gh(jobs=jobs, page_size=2))
        self.assert_declined("concluded failure", jobs=jobs + [job(6, "failure")], page_size=2)

    def test_short_job_list(self):
        self.assert_declined("unreadable", total=3, page_size=100)

    def test_github_errors(self):
        for part in ("actions/runs/7", "/jobs?", "/annotations", "git/ref/heads"):
            self.assert_declined("unreadable", fail=part)

    def test_unexpected_answers(self):
        self.assert_declined("unreadable", notes={1: {"message": "Not Found"}})
        self.assert_declined("unreadable", run_attempt=None)
        self.assert_declined("unreadable", tip=None)
        self.assert_declined("got steps", jobs=[{"id": 1, "name": "j", "conclusion": "cancelled"}])

    def test_dry_run_posts_nothing(self):
        gh = Gh()
        rc, line = go(gh, "--dry-run")
        self.assertEqual((rc, gh.posts), (0, []))
        self.assertIn("would rerun", line)

    def test_refused_rerun_fails(self):
        rc, line = go(Gh(post_rc=1))
        self.assertEqual(rc, 1)
        self.assertIn("refused", line)


class NightlyTests(unittest.TestCase):
    assert_rerun = RerunTests.assert_rerun
    assert_declined = RerunTests.assert_declined

    def test_the_nightly_is_rerun_although_develop_has_moved(self):
        for event in ("schedule", "workflow_dispatch"):
            self.assert_rerun(Gh(tip="b" * 40, **nightly(event=event)))

    def test_the_full_gherkin_run_is_rerun(self):
        self.assert_rerun(Gh(tip="b" * 40, **gherkin()))

    def test_other_runs_of_these_workflows_are_not(self):
        self.assert_declined("not push", **nightly(GHERKIN, "workflow_dispatch", "Gherkin: uiFrameKeys"))
        self.assert_declined("not push", **nightly(GHERKIN, "schedule", "Gherkin: full"))
        self.assert_declined("not push", **nightly(".github/workflows/pr-gate.yml", "workflow_dispatch"))
        self.assert_declined("not push", **nightly(event="pull_request"))

    def test_nightly_branch_and_repository(self):
        self.assert_declined("not develop", head_branch="claude/x", **nightly())
        self.assert_declined("head repository", head_repository={"full_name": "fork/r"}, **nightly())

    def test_a_waiting_or_running_run_is_not_displaced(self):
        for status in ("queued", "pending", "in_progress", "waiting", "requested"):
            for i in (6, 8):  # older or newer, and whatever its title
                self.assert_declined(f"run {i} of the same workflow is {status}",
                                     others=[other(i, status, "Gherkin: uiFrameKeys")], **gherkin())

    def test_a_newer_run_of_the_same_title_replaces_it(self):
        self.assert_declined("replaces it", others=[other(8)], **nightly())
        self.assert_rerun(Gh(others=[other(6)], **nightly()))
        # a later run of a few features does not stand in for the full run
        self.assert_rerun(Gh(others=[other(8, title="Gherkin: uiFrameKeys")], **gherkin()))

    def test_one_real_failure_beside_an_unacquired_job(self):
        for info in (nightly(), gherkin()):
            self.assert_declined("concluded failure", jobs=[job(1), job(2, "failure", [{"name": "s"}])], **info)

    def test_attempt_limit(self):
        for run in (nightly(), gherkin()):
            for attempt in (4, 12):
                self.assert_rerun(Gh(run_attempt=attempt, **run))
            self.assert_declined("past the limit of 12", run_attempt=13, **run)

    def test_a_run_too_old_for_its_artifacts(self):
        self.assert_rerun(Gh(**nightly(created_at=ago(hours=47))))
        self.assert_declined("too old", **nightly(created_at=ago(hours=49)))

    def test_unreadable(self):
        self.assert_declined("unreadable", fail="/actions/workflows/", **nightly())
        self.assert_declined("unreadable", **nightly(workflow_id=None))
        self.assert_declined("unreadable", **nightly(created_at=None))
        self.assert_declined("unreadable", lists={"5": [{"status": "queued"}]}, **nightly())


BUILD = "build star, stard and the validators (macos-15)"


class MacProofTests(unittest.TestCase):
    RERUN_FAILED = [f"repos/{REPO}/actions/runs/7/rerun-failed-jobs"]
    RERUN_PROOF = [f"repos/{REPO}/actions/jobs/2/rerun"]

    def gh(self, statuses=(), build=None, **info):
        jobs = [build or {**job(1), "name": BUILD}, {**job(2, "success"), "name": ru.PROOF_JOB},
                {**job(3, "skipped"), "name": "cli (macos-15)"}]

        class WithStatuses(Gh):
            def __call__(self, args):
                if "/statuses?" in args[-1]:
                    return 0, json.dumps(list(statuses))
                return super().__call__(args)

        return WithStatuses(jobs=jobs, tip="b" * 40, **(info or gherkin()))

    @staticmethod
    def status(state="success", login="o", context="gherkin-mac-local"):
        return {"context": context, "state": state, "creator": {"login": login}}

    def test_a_gherkin_run_proved_on_our_mac_reruns_the_proof_job(self):
        gh = self.gh([self.status()])
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, self.RERUN_PROOF), line)
        self.assertIn("mac-proof", line)

    def test_without_our_macs_proof_the_failed_jobs_are_rerun(self):
        for statuses in ([], [self.status("failure")], [self.status("failure"), self.status()],
                         [self.status(login="someone")], [self.status(context="other")]):
            gh = self.gh(statuses)
            rc, line = go(gh)
            self.assertEqual((rc, gh.posts), (0, self.RERUN_FAILED), line)
        gh = self.gh([self.status()], **nightly())
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, self.RERUN_FAILED), line)

    def test_a_dropped_linux_job_is_rerun_with_the_rest(self):
        gh = self.gh([self.status()], build={**job(1), "name": "cli (ubuntu-24.04)"})
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, self.RERUN_FAILED), line)

    def test_our_macs_proof_never_hides_a_real_failure(self):
        gh = self.gh([self.status()], build={**job(1, "failure", [{"name": "s"}]), "name": BUILD})
        rc, line = go(gh)
        self.assertEqual((rc, gh.posts), (0, []), line)
        self.assertIn("no rerun", line)


class SweepTests(unittest.TestCase):
    def sweep(self, gh):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = ru.main(["--repo", REPO, "--sweep"], gh, now=NOW)
        return rc, out.getvalue()

    def gh(self, **over):
        info = gherkin(**over)
        listed = [other(7, info.get("status", "completed"), "Gherkin: full", info.get("conclusion", "failure"),
                        updated_at=info["updated_at"]),
                  other(9, title="Gherkin: uiFrameKeys")]
        return Gh(lists={"macos-nightly.yml": [], "gherkin.yml": listed,
                         "5": [{"id": 7, "status": "completed"}, other(9, title="Gherkin: uiFrameKeys")]}, **info)

    def test_reruns_the_newest_full_run(self):
        gh = self.gh()
        rc, out = self.sweep(gh)
        self.assertEqual((rc, gh.posts), (0, [f"repos/{REPO}/actions/runs/7/rerun-failed-jobs"]), out)
        self.assertIn("macos-nightly.yml: no nightly run yet", out)

    def test_leaves_alone(self):
        for why, over in (("only just ended", {"updated_at": ago(minutes=5)}),
                          ("completed / success", {"conclusion": "success"}),
                          ("in_progress", {"status": "in_progress"})):
            gh = self.gh(**over)
            rc, out = self.sweep(gh)
            self.assertEqual((rc, gh.posts), (0, []), out)
            self.assertIn(why, out)

    def test_an_unreadable_list_does_not_stop_the_other(self):
        gh = self.gh()
        gh.fail = "workflows/macos-nightly.yml"
        rc, out = self.sweep(gh)
        self.assertEqual((rc, len(gh.posts)), (0, 1), out)
        self.assertIn("unreadable", out)


class WorkflowTests(unittest.TestCase):
    def test_the_gherkin_nightly_may_read_annotations(self):
        text = (Path(__file__).parent.parent / "workflows" / "gherkin-nightly.yml").read_text()
        self.assertRegex(text, r"(?m)^      checks: read")

    def test_the_nightly_checks_are_watched_and_swept(self):
        directory = Path(__file__).parent.parent / "workflows"
        text = (directory / "rerun-unacquired.yml").read_text()
        for path, name in ((NIGHTLY, "macOS nightly"), (GHERKIN, "Gherkin")):
            self.assertIn(f"      - '{name}'\n", text)
            self.assertIn(f"github.event.workflow_run.path == '{path}'", text)
        self.assertRegex(text, r"(?m)^  schedule:\n    - cron: ")
        self.assertIn("--sweep", text)
        self.assertEqual((ru.NIGHTLY_WORKFLOW, ru.GHERKIN_WORKFLOW), (NIGHTLY, GHERKIN))

    def test_every_watched_name_is_a_workflow(self):
        directory = Path(__file__).parent.parent / "workflows"
        text = (directory / "rerun-unacquired.yml").read_text()
        watched = re.findall(r"^      - '(.+)'$", text, re.M)
        names = {m.group(1) for f in directory.glob("*.yml") for m in [re.search(r"^name: (.+)$", f.read_text(), re.M)] if m}
        self.assertTrue(watched)
        self.assertEqual([w for w in watched if w not in names], [])


if __name__ == "__main__":
    unittest.main()
