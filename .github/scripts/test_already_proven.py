#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of already_proven.py and of how pr-gate.yml uses it. Run: python3 -m unittest .github/scripts/test_already_proven.py"""

import contextlib
import io
import json
import os
import re
import sys
import unittest
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import already_proven as ap  # noqa: E402

REPO = "o/r"
SHA = "a" * 40
HASH = "h" * 64
LINUX = ap.JOBS["linux"][0]
MACOS = ap.JOBS["macos"][0]
ALL = [LINUX, MACOS]
NONE = {"linux": False, "macos": False}
EVERY = {"linux": True, "macos": True}
ENV = {"GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/heads/develop", "GITHUB_SHA": SHA,
       "GITHUB_REPOSITORY": REPO, "GITHUB_RUN_ID": "999", "DT_HASH": HASH}
CACHES = [("refs/heads/develop", ap.JOBS["linux"][1] + HASH), ("refs/heads/develop", f"dt-macos15-{HASH}")]


def a_run(i=1, **over):
    r = {"id": i, "head_sha": SHA, "status": "completed", "conclusion": "success", "event": "workflow_dispatch",
         "path": ap.WORKFLOW_PATH, "repository": {"full_name": REPO}, "head_repository": {"full_name": REPO},
         "head_branch": "mason/ci/x", "html_url": f"https://example/{i}"}
    r.update(over)
    return r


def job(name, conclusion="success", status="completed"):
    return {"name": name, "status": status, "conclusion": conclusion}


class Gh:
    """A fake `gh api`: pages its lists `size` at a time; `fail` is a substring of the paths that error."""

    def __init__(self, runs=None, jobs=None, caches=CACHES, size=100, fail=None, garbage=None, short=False):
        self.runs = [a_run()] if runs is None else runs
        self.jobs = {1: [job(n) for n in ALL]} if jobs is None else jobs
        self.caches, self.size, self.fail, self.garbage, self.short = caches, size, fail, garbage, short
        self.paths = []

    def __call__(self, args):
        assert args[:2] == ["gh", "api"]
        path = args[2]
        self.paths.append(path)
        if self.fail and self.fail in path:
            return 1, ""
        if self.garbage and self.garbage in path:
            return 0, "<html>"
        url = urllib.parse.urlparse(path)
        query = urllib.parse.parse_qs(url.query)
        if url.path.endswith("/runs"):
            key, items = "workflow_runs", self.runs
        elif url.path.endswith("/jobs"):
            key, items = "jobs", self.jobs.get(int(url.path.split("/")[-2]), [])
        else:
            key = "actions_caches"
            items = [{"ref": r, "key": k} for r, k in self.caches if k.startswith(query["key"][0])]
        start = (int(query["page"][0]) - 1) * self.size
        total = len(items) + (1 if self.short else 0)
        return 0, json.dumps({"total_count": total, key: items[start:start + self.size]})


def check(gh, **env):
    return ap.check({**ENV, **env}, gh)


class AlreadyProven(unittest.TestCase):
    def proven(self, gh, **env):
        return check(gh, **env)[0]

    def test_all_proven_and_the_log_names_the_run(self):
        proven, msgs = check(Gh())
        self.assertEqual(proven, EVERY)
        self.assertEqual(len(msgs), 1)
        self.assertNotIn("\n", msgs[0])
        for word in ("linux", "macos", "run 1 ", "https://example/1"):
            self.assertIn(word, msgs[0])

    def test_only_a_push_to_develop(self):
        for env in ({"GITHUB_EVENT_NAME": "pull_request"}, {"GITHUB_EVENT_NAME": "workflow_dispatch"},
                    {"GITHUB_REF": "refs/heads/mason/ci/x"}, {"GITHUB_REF": "refs/heads/main"}):
            gh = Gh()
            self.assertEqual(self.proven(gh, **env), NONE, env)
            self.assertEqual(gh.paths, [], env)

    def test_empty_sha_or_repository(self):
        self.assertEqual(self.proven(Gh(), GITHUB_SHA=""), NONE)
        self.assertEqual(self.proven(Gh(), GITHUB_REPOSITORY=""), NONE)

    def test_run_conditions(self):
        for over in ({"head_sha": "b" * 40}, {"status": "in_progress"}, {"status": "queued"},
                     {"conclusion": "failure"}, {"conclusion": "cancelled"}, {"conclusion": None},
                     {"event": "pull_request"}, {"event": "schedule"}, {"path": ".github/workflows/cli.yml"},
                     {"repository": {"full_name": "x/r"}}, {"head_repository": {"full_name": "fork/r"}},
                     {"head_repository": None}, {"id": 999}):
            gh = Gh(runs=[a_run(**over)], jobs={over.get("id", 1): [job(n) for n in ALL]})
            self.assertEqual(self.proven(gh), NONE, over)

    def test_an_earlier_push_run_proves_too(self):
        self.assertEqual(self.proven(Gh(runs=[a_run(event="push")])), EVERY)

    def test_no_runs(self):
        self.assertEqual(self.proven(Gh(runs=[])), NONE)

    def test_job_must_have_succeeded_itself(self):
        for conclusion in ("skipped", "failure", "cancelled", "neutral", None):
            gh = Gh(jobs={1: [job(LINUX), job(MACOS, conclusion)]})
            self.assertEqual(self.proven(gh), {**EVERY, "macos": False}, conclusion)

    def test_a_landing_run_with_macos_skipped_proves_only_linux(self):
        landing = a_run(head_branch="mason/ci/1234", event="workflow_dispatch")
        gh = Gh(runs=[landing], jobs={1: [job(LINUX), job(MACOS, "skipped")]})
        self.assertEqual(self.proven(gh), {"linux": True, "macos": False})

    def test_unfinished_or_absent_job(self):
        gh = Gh(jobs={1: [job(MACOS), job(LINUX, status="in_progress")]})
        self.assertEqual(self.proven(gh), {**EVERY, "linux": False})
        self.assertEqual(self.proven(Gh(jobs={1: []})), NONE)

    def test_jobs_may_be_proven_by_different_runs(self):
        gh = Gh(runs=[a_run(1), a_run(2)], jobs={2: [job(MACOS)], 1: [job(LINUX)]})
        proven, msgs = check(gh)
        self.assertEqual(proven, EVERY)
        self.assertIn("macos in run 2 ", msgs[-1])
        self.assertIn("linux in run 1 ", msgs[-1])

    def test_runs_and_jobs_are_paged(self):
        runs = [a_run(5, conclusion="failure"), a_run(4, conclusion="failure"), a_run(1)]
        filler = [job(f"other {i}") for i in range(5)]
        gh = Gh(runs=runs, jobs={1: filler + [job(n) for n in ALL]}, size=2)
        self.assertEqual(self.proven(gh), EVERY)

    def test_incomplete_listing(self):
        self.assertEqual(self.proven(Gh(short=True)), NONE)

    def test_any_error_means_nothing_is_proven(self):
        for part in ("/workflows/", "/jobs", "/caches"):
            for gh in (Gh(fail=part), Gh(garbage=part)):
                proven, msgs = check(gh)
                self.assertEqual(proven, NONE, part)
                self.assertIn("every job runs", msgs[0])

    def test_a_slow_api_means_nothing_is_proven(self):
        ticks = iter(range(0, 10_000, ap.BUDGET_S // 2))
        gh = Gh()
        proven, msgs = ap.check(dict(ENV), gh, lambda: next(ticks))
        self.assertEqual(proven, NONE)
        self.assertEqual(len(gh.paths), 1)
        self.assertIn("out of time", msgs[0])

    def test_one_unreadable_run_spoils_the_answer(self):
        gh = Gh(runs=[a_run(2), a_run(1)], jobs={1: [job(n) for n in ALL]}, fail="/runs/2/jobs")
        self.assertEqual(self.proven(gh), NONE)

    def test_missing_develop_cache_runs_the_job_that_saves_it(self):
        self.assertEqual(self.proven(Gh(caches=CACHES[1:])), {**EVERY, "linux": False})
        self.assertEqual(self.proven(Gh(caches=CACHES[:1])), {**EVERY, "macos": False})

    def test_cache_must_be_on_develop_with_the_exact_key(self):
        for caches in ([("refs/heads/mason/ci/x", k) for _, k in CACHES], [(r, k + "0") for r, k in CACHES]):
            self.assertEqual(self.proven(Gh(caches=caches)), NONE, caches)

    def test_empty_hash(self):
        self.assertEqual(self.proven(Gh(), DT_HASH=""), NONE)

    def test_output_lines(self):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(ap.main(dict(ENV), Gh()), 0)
        self.assertEqual(out.getvalue().split(), ["linux_proven=true", "macos_proven=true"])


class Workflow(unittest.TestCase):
    """The names and cache keys the script relies on are the ones pr-gate.yml uses."""

    def setUp(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "workflows", "pr-gate.yml"), encoding="utf-8") as fh:
            self.yml = fh.read()

    def block(self, job_id):
        return re.search(rf"^  {job_id}:\n(.*?)(?=^  \S|\Z)", self.yml, re.M | re.S).group(1)

    def test_job_names(self):
        for job_id, (name, _) in ap.JOBS.items():
            self.assertEqual(name, re.search(r"^    name: (.*)$", self.block(job_id), re.M).group(1))

    def test_each_job_is_gated_on_its_output(self):
        for job_id in ap.JOBS:
            self.assertIn(f"needs.changes.outputs.{job_id}_proven != 'true'", self.block(job_id))
            self.assertIn(f"{job_id}_proven: ${{{{ steps.proven.outputs.{job_id}_proven }}}}", self.block("changes"))

    def test_the_step_is_not_passed_over_and_outlasts_the_script(self):
        block = self.block("changes")
        self.assertNotIn("continue-on-error", block)
        step = block[block.index("id: proven"):]
        minutes = int(re.search(r"timeout-minutes: (\d+)", step).group(1))
        self.assertLess(ap.BUDGET_S + ap.CALL_S, minutes * 60)

    def test_cache_keys_and_hash(self):
        hashed = re.search(r"DT_HASH: \$\{\{ (hashFiles\(.*?\)) \}\}", self.block("changes")).group(1)
        for job_id, (_, prefix) in ap.JOBS.items():
            keys = re.findall(r"key: (dt-\S*?)\$\{\{ (hashFiles\(.*?\)) \}\}", self.block(job_id))
            self.assertEqual(keys, [(prefix, hashed)], job_id)


if __name__ == "__main__":
    unittest.main()
