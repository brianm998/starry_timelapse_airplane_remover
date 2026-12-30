#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""pr-gate.yml skips its macOS jobs on a mason/ci/** landing branch, and only there. Runs the workflow's own
`decide` step in bash. Run: python3 -m unittest .github/scripts/test_pr_gate_landing.py"""

import os
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "..", "workflows", "pr-gate.yml"), encoding="utf-8") as fh:
    YML = fh.read()
MACOS_JOBS = ("opencv-macos", "ffmpeg-macos", "macos")


def jobs():
    body = YML[YML.index("\njobs:\n") + len("\njobs:\n"):]
    return dict(re.findall(r"^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)", body, re.M | re.S))


def decide_script():
    step = YML[YML.index("        id: decide\n"):]
    return textwrap.dedent(re.search(r"^        run: \|\n((?:(?:          .*)?\n)+)", step, re.M).group(1))


def git(cwd, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                    "-c", "core.hooksPath=/dev/null", *args], cwd=cwd, check=True, capture_output=True)


def decide(event, ref, changed=None):
    """(outputs, job summary) of the `decide` step. `changed` is the PR's one changed file."""
    script = decide_script().replace("${{ github.event_name }}", event)
    assert "${{" not in script, "the decide step uses an expression this test does not fill in"
    with tempfile.TemporaryDirectory() as tmp:
        if changed:
            os.makedirs(os.path.join(tmp, ".github", "scripts"))
            shutil.copy(os.path.join(HERE, "macos-paths.sh"), os.path.join(tmp, ".github", "scripts"))
            git(tmp, "init", "-q")
            git(tmp, "add", ".")
            git(tmp, "commit", "-qm", "base")
            path = os.path.join(tmp, changed)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as fh:
                fh.write("x\n")
            git(tmp, "add", ".")
            git(tmp, "commit", "-qm", "change")
        output, summary = os.path.join(tmp, "output"), os.path.join(tmp, "summary")
        for path in (output, summary):
            open(path, "w").close()
        env = {**os.environ, "GITHUB_REF": ref, "GITHUB_OUTPUT": output, "GITHUB_STEP_SUMMARY": summary}
        # the flags GitHub uses for a step with no `shell:`
        subprocess.run(["bash", "-e", "-c", script], cwd=tmp, env=env, check=True, capture_output=True)
        with open(output) as out, open(summary) as summed:
            return dict(line.split("=", 1) for line in out.read().split()), summed.read()


class LandingBranch(unittest.TestCase):
    def test_a_landing_branch_skips_macos(self):
        outputs, _ = decide("workflow_dispatch", "refs/heads/mason/ci/1234")
        self.assertEqual(outputs, {"program": "true", "macos": "false"})

    def test_the_landing_summary_names_the_batch(self):
        _, summary = decide("workflow_dispatch", "refs/heads/mason/ci/1234")
        self.assertIn("Landing batch 1234:", summary)
        self.assertIn("macOS tests ran on a MASON node", summary)

    def test_dispatch_on_another_branch_runs_macos(self):
        for ref in ("refs/heads/develop", "refs/heads/mason/run/1", "refs/heads/mason/citrus", "refs/heads/feature"):
            self.assertEqual(decide("workflow_dispatch", ref), ({"program": "true", "macos": "true"}, ""), ref)

    def test_push_to_develop_runs_macos(self):
        """The output stays true, for the OpenCV and ffmpeg calls; the `macos` job has its own push condition."""
        self.assertEqual(decide("push", "refs/heads/develop"), ({"program": "true", "macos": "true"}, ""))

    def test_pull_request_is_still_decided_by_its_paths(self):
        for changed, program, macos in (("gui/a.swift", "true", "true"), ("StarCore/a.swift", "true", "false"),
                                        ("docs/a.md", "false", "false")):
            got = decide("pull_request", "refs/pull/1/merge", changed)
            self.assertEqual(got, ({"program": program, "macos": macos}, ""), changed)

    def test_every_macos_job_is_gated_on_the_macos_output(self):
        for job_id in MACOS_JOBS:
            condition = re.search(r"^    if: (?:>-\n)?((?:.*\n)+?)    (?:runs-on|permissions|uses):", jobs()[job_id], re.M)
            self.assertIn("needs.changes.outputs.macos == 'true'", condition.group(1), job_id)
            self.assertNotIn("||", condition.group(1), job_id)

    def test_a_push_to_develop_starts_no_macos_tests(self):
        """macos-nightly.yml runs them; a pull_request and a dispatch still do."""
        self.assertIn("&& !(github.event_name == 'push' && github.ref == 'refs/heads/develop')\n", jobs()["macos"])

    def test_no_other_job_waits_on_a_macos_job(self):
        """So skipping them skips nothing else, and the run concludes on the other jobs alone."""
        for job_id, block in jobs().items():
            needs = re.search(r"^    needs: (.*)$", block, re.M)
            waits = set(re.findall(r"[\w-]+", needs.group(1))) if needs else set()
            self.assertEqual(waits & set(MACOS_JOBS), {"opencv-macos", "ffmpeg-macos"} if job_id == "macos" else set(), job_id)

    def test_the_macos_tests_get_ffmpeg(self):
        """Without it the video tests skip (#4140)."""
        block = jobs()["macos"]
        self.assertIn("needs.ffmpeg-macos.result == 'success'", block)
        self.assertLess(block.index("name: ffmpeg-macos-universal"), block.index("- name: StarCore tests"))
        self.assertLess(block.index('echo "STAR_FFMPEG_DIR='), block.index("- name: StarCore tests"))


if __name__ == "__main__":
    unittest.main()
