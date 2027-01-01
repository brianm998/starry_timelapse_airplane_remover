#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The workflows .mason/mason.toml lets an agent start must not reach a secret or an environment, and cli.yml's Windows
jobs are the ones in windows.yml. pr-gate.yml's `static` job runs it. Run: python3 .github/scripts/test_agent_workflows.py"""

import os
import re
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
WORKFLOWS = os.path.join(ROOT, ".github", "workflows")


def read(*path):
    with open(os.path.join(*path), encoding="utf-8") as fh:
        return fh.read()


def code(name):
    """A workflow without its comments."""
    return re.sub(r"(?m)(^|\s)#.*$", r"\1", read(WORKFLOWS, name))


def jobs(name):
    text = code(name)
    body = text[text.index("\njobs:\n") + len("\njobs:\n"):]
    return dict(re.findall(r"^  ([\w-]+):[ \t]*\n(.*?)(?=^  [\w-]+:[ \t]*\n|\Z)", body, re.M | re.S))


def listed():
    return re.findall(r'(?m)^\[ci\.agent_runs\."([^"]+)"\]', read(ROOT, ".mason", "mason.toml"))


def called(name):
    """The workflow and every workflow of this repository it calls, directly or not."""
    seen, todo = [], [name]
    while todo:
        name = todo.pop()
        if name not in seen:
            seen.append(name)
            todo += re.findall(r"uses:\s*\./\.github/workflows/([\w.-]+)", code(name))
    return seen


class AgentWorkflows(unittest.TestCase):
    def test_both_listed_workflows_are_found(self):
        self.assertLessEqual({"pr-gate.yml", "windows.yml"}, set(listed()))

    def test_a_listed_workflow_starts_by_hand_with_no_required_input(self):
        for name in listed():
            with self.subTest(name):
                triggers = code(name).split("\njobs:\n")[0]
                dispatch = re.search(r"(?m)^  workflow_dispatch:[ \t]*\n((?:(?:    .*)?\n)*)", triggers + "\n")
                self.assertIsNotNone(dispatch, "no workflow_dispatch trigger")
                self.assertNotRegex(dispatch.group(1), r"required:\s*true")

    def test_a_listed_workflow_reaches_no_secret_and_no_environment(self):
        for name in listed():
            for reached in called(name):
                with self.subTest(listed=name, reached=reached):
                    text = code(reached)
                    # the context or the `secrets:` key, not a file name such as check-release-secrets.sh
                    self.assertNotRegex(text, r"(?<![\w.-])secrets(?![\w-]|\.sh)")
                    self.assertNotRegex(text, r"(?<![\w.-])environment[\"']?\s*:")
                    # a workflow of this repository is called by path, so that called() follows it
                    self.assertNotRegex(text, r"uses:\s*[\"']?(?!\./)\S*\.github/workflows/")


class Windows(unittest.TestCase):
    def test_cli_calls_windows_and_release_upload_needs_it(self):
        cli = jobs("cli.yml")
        self.assertRegex(cli["windows"], r"(?m)^    uses: \./\.github/workflows/windows\.yml$")
        self.assertNotIn("secrets", cli["windows"])
        needs = re.search(r"(?m)^    needs: \[(.*)\]", cli["release-upload"]).group(1)
        self.assertIn("windows", [n.strip() for n in needs.split(",")])

    def test_cli_holds_no_copy_of_the_windows_jobs(self):
        for job, block in jobs("cli.yml").items():
            with self.subTest(job):
                self.assertNotRegex(block, r"(?m)^    runs-on: windows-")
                self.assertNotRegex(block, r"platforms: .*windows")

    def test_a_job_skipped_in_the_caller_skips_no_windows_job(self):
        windows = jobs("windows.yml")
        self.assertEqual({"opencv-windows", "windows", "windows-e2e"}, set(windows))
        for job in ("windows", "windows-e2e"):
            with self.subTest(job):
                self.assertRegex(windows[job], r"(?m)^    if: .*(\n      .*)*?!cancelled\(\)")


if __name__ == "__main__":
    unittest.main()
