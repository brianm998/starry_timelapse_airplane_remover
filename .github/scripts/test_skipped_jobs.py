#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""GitHub skips a job with no `if:` of its own when any job before it in the `needs` chain was skipped, not only one it
names. `resolve-release` is skipped on a branch push, so every job after it needs an `if:` saying when it runs. This
fails when one has none. pr-gate.yml's `static` job runs it. Run: python3 .github/scripts/test_skipped_jobs.py"""

import re
import unittest

from test_macos_nightly import jobs

WORKFLOWS = ("cli.yml", "kotlin-client.yml")
RELEASE_JOB = "resolve-release"
# What an `if:` must hold: either it runs despite a skipped job, or it is for releases only.
ALLOWED = ("!cancelled()", "refs/tags/release/", "needs.resolve-release.outputs.")

# (workflow, job) -> why it may be skipped with the jobs before it
EXCEPTIONS = {
    ("cli.yml", "macos-signed-e2e"): "only follows macos-signed-release, which runs for a release only",
    ("kotlin-client.yml", "macos-e2e"): "only follows macos-signed, which runs for a release only",
}

# (workflow, end-to-end job) -> the job that builds the package it installs
PRODUCERS = {
    ("cli.yml", "linux-e2e"): "linux",
    ("cli.yml", "macos-e2e"): "macos",
    ("kotlin-client.yml", "windows-e2e"): "windows-package",
    ("kotlin-client.yml", "linux-e2e"): "linux-package",
}


def needs(block):
    """The jobs one job names in `needs`."""
    found = re.search(r"^    needs:(.*(?:\n      .*)*)", block, re.M)
    return re.findall(r"[\w-]+", re.sub(r"#.*", "", found.group(1))) if found else []


def condition(block):
    """The text of a job's own `if:`, or "" when it has none."""
    found = re.search(r"^    if:(.*(?:\n      .*)*)", block, re.M)
    return " ".join(found.group(1).split()) if found else ""


def before(blocks, name):
    """Every job before `name` in the `needs` chain."""
    found, waiting = set(), needs(blocks[name])
    while waiting:
        job = waiting.pop()
        if job not in found:
            found.add(job)
            waiting += needs(blocks[job])
    return found


class SkippedJobs(unittest.TestCase):
    def test_every_job_after_resolve_release_says_when_it_runs(self):
        for workflow in WORKFLOWS:
            blocks = jobs(workflow)
            after = [name for name in blocks if RELEASE_JOB in before(blocks, name)]
            self.assertTrue(after, f"no job of {workflow} follows {RELEASE_JOB}")
            for name in after:
                if (workflow, name) in EXCEPTIONS:
                    continue
                with self.subTest(job=f"{workflow}:{name}"):
                    self.assertTrue(any(text in condition(blocks[name]) for text in ALLOWED),
                                    f"{workflow}:{name} is skipped whenever {RELEASE_JOB} is: give it an `if:` "
                                    f"with !cancelled() and the results it needs")

    def test_each_end_to_end_job_runs_only_when_its_package_was_built(self):
        for (workflow, name), producer in PRODUCERS.items():
            with self.subTest(job=f"{workflow}:{name}"):
                block = jobs(workflow)[name]
                self.assertIn(producer, needs(block))
                self.assertEqual(condition(block),
                                 "${{ !cancelled() && needs.%s.result == 'success' }}" % producer)


if __name__ == "__main__":
    unittest.main()
