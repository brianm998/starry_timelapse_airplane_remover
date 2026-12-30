#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""macos-nightly.yml runs copies of macOS steps of other workflows; this fails when a copy differs from its source.
pr-gate.yml's `static` job runs it. Run: python3 .github/scripts/test_macos_nightly.py"""

import os
import re
import unittest

WORKFLOWS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "workflows")
NIGHTLY = "macos-nightly.yml"

# (source workflow, source job) -> (nightly job, the names of the steps whose commands it must run unchanged)
COPIES = {
    ("pr-gate.yml", "macos"): ("package-tests", (
        "Build StarDecisionTrees (if not cached)", "Build cli and daemon", "StarCore tests",
        "Prove tests ran (not a vacuous green)", "No new compiler warnings")),
    ("cli.yml", "macos"): ("package-tests", (
        "Build CLI", "Smoke-test CLI", "Check the package's resources match what SwiftPM bundles",
        "Build the installer package (unsigned)")),
    ("wgpu.yml", "macos"): ("metal-app", ("Fetch wgpu-native", "Test the wgpu backend")),
    ("gpu-merge.yml", "gpu-merge"): ("metal-app", (
        "Assert the CPU-merge override is unset", "Run the GPU merge tests", "Prove the GPU tests ran")),
    ("kotlin-client.yml", "macos-signed"): ("metal-app", (
        "Check ffmpeg/ffprobe are universal", "Build OpenCV (if not cached)", "Build stard (release)")),
    ("kotlin-client.yml", "macos-e2e"): ("fresh-runner", (
        "Unpack the app image", "Licence files are in the app", "Star --self-test")),
    ("cli.yml", "macos-e2e"): ("fresh-runner", (
        "Install the .pkg", "Licence files are installed", "star self-test")),
}


def read(name):
    with open(os.path.join(WORKFLOWS, name), encoding="utf-8") as fh:
        return fh.read()


def jobs(name):
    text = read(name)
    body = text[text.index("\njobs:\n") + len("\njobs:\n"):]
    return dict(re.findall(r"^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)", body, re.M | re.S))


def commands(block):
    """{step name: [the text of each `run:` of a step with that name]} of one job."""
    found = {}
    for step in re.split(r"(?m)^(?=      - )", block):
        name = re.match(r"      - name: (.*)\n", step)
        run = re.search(r"^        run: (.*(?:\n(?:          .*)?)*)", step, re.M)
        if name and run:
            found.setdefault(name.group(1).strip().strip('"'), []).append(run.group(1).rstrip())
    return found


class Copies(unittest.TestCase):
    def test_every_copied_step_runs_its_source_commands(self):
        nightly = jobs(NIGHTLY)
        for (workflow, job), (into, names) in COPIES.items():
            source, copy = commands(jobs(workflow)[job]), commands(nightly[into])
            for name in names:
                with self.subTest(source=f"{workflow}:{job}", step=name):
                    wanted = source[name][0]
                    # the one rename: the nightly's two self-tests share a runner, so they use two work folders
                    if (workflow, name) == ("cli.yml", "star self-test"):
                        wanted = wanted.replace("e2e-work", "e2e-work-cli")
                    self.assertIn(wanted, copy.get(name, []))

    def test_the_nightly_is_scheduled_and_runs_on_no_push(self):
        triggers = read(NIGHTLY).split("\njobs:\n")[0]
        self.assertRegex(triggers, r"(?m)^  schedule:\n    - cron: ")
        self.assertRegex(triggers, r"(?m)^  workflow_dispatch:")
        self.assertNotRegex(triggers, r"(?m)^  (push|pull_request):")

    def test_fresh_runner_leaves_out_a_half_whose_producer_never_ran(self):
        block = jobs(NIGHTLY)["fresh-runner"]
        for step, producer in (("app", "metal-app"), ("pkg", "package-tests")):
            ran = "contains(fromJSON('[\"success\",\"failure\"]'), needs.%s.result)" % producer
            self.assertRegex(block, r"(?m)^        id: %s\n        if: .*%s" % (step, re.escape(ran)))
            self.assertIn(ran, block.split("\n    runs-on:")[0])

    def test_no_nightly_step_forces_the_cpu_merge(self):
        self.assertNotRegex(read(NIGHTLY), r"STAR_USE_GPU_FOR_MERGE[:=]\s*['\"]?(0|false|no|off)")


if __name__ == "__main__":
    unittest.main()
