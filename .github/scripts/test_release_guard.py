# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of release_guard.py. Run: python3 -m unittest .github/scripts/test_release_guard.py"""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import release_guard as rg  # noqa: E402

CFG = rg.CONFIG
REPO = "o/r"


def git(repo, *args):
    return subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, check=True).stdout.strip()


def make_repo(tmp):
    git(tmp, "init", "-q", "-b", "develop")
    git(tmp, "config", "user.email", "t@t")
    git(tmp, "config", "user.name", "t")
    p = Path(tmp) / CFG
    p.parent.mkdir(parents=True)
    p.write_text('let a = 1\nlet latestVersion = "1.0.0"\nlet b = 2\n')
    git(tmp, "add", "-A")
    git(tmp, "commit", "-qm", "base")
    return git(tmp, "rev-parse", "HEAD")


def commit(tmp, files, msg="c"):
    for name, text in files.items():
        p = Path(tmp) / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    git(tmp, "add", "-A")
    git(tmp, "commit", "-qm", msg)
    return git(tmp, "rev-parse", "HEAD")


class Gh:
    """Stub for `gh api`: routes by substring of the path, records calls."""

    def __init__(self, pr_gate=1, runs=(), extra=None):
        self.calls = []
        self.pr_gate = pr_gate
        self.runs = list(runs)
        self.extra = extra or {}

    def __call__(self, path):
        self.calls.append(path)
        for key, val in self.extra.items():
            if key in path:
                return json.dumps(val)
        if "pr-gate.yml" in path:
            return json.dumps({"total_count": self.pr_gate})
        if "gherkin.yml" in path:
            runs = self.runs
            if "head_sha=" in path:  # runs that name a sha only answer for that sha
                want = path.split("head_sha=")[1].split("&")[0]
                runs = [r for r in runs if r.get("head_sha", want) == want]
            elif "branch=develop" in path:
                runs = [r for r in runs if r.get("conclusion") == "success"] if "status=success" in path else runs
            return json.dumps({"workflow_runs": runs})
        raise RuntimeError(path)


def runner(repo, gh, version="1.0.0", remote="develop"):
    """Real git in the temp repo (origin/<remote> is a local ref), stubbed perl, fetch and gh."""

    def run(args, cwd=None):
        if args[0] == "perl":
            return 0, version + "\n"
        if args[:2] == ["git", "fetch"]:
            return 0, ""
        if args[0] == "git":
            args = [a.replace("origin/develop", remote) if a.startswith("origin/") else a for a in args]
            p = subprocess.run(args, cwd=repo, capture_output=True, text=True)
            return p.returncode, p.stdout
        if args[0] == "gh":
            try:
                return 0, gh(args[2])
            except RuntimeError:
                return 1, ""
        raise AssertionError(args)

    return run


def env(sha, version="1.0.0", event="push"):
    return {"GITHUB_REF": f"refs/tags/release/{version}", "GITHUB_SHA": sha, "GITHUB_REPOSITORY": REPO, "GITHUB_EVENT_NAME": event}


def full(conclusion="success"):
    return {"display_title": "Gherkin: full", "conclusion": conclusion, "id": 7}


class GuardTests(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.tmp = self._t.name
        self.base = make_repo(self.tmp)

    def tearDown(self):
        self._t.cleanup()

    def conds(self, errs):
        return [e[0] for e in errs]

    def test_branch_push_is_a_no_op(self):
        calls = []

        def run(args, cwd=None):
            calls.append(args)
            return 1, ""

        msgs, errs = rg.check({"GITHUB_REF": "refs/heads/develop", "GITHUB_SHA": "x"}, run)
        self.assertEqual(errs, [])
        self.assertEqual(calls, [])
        self.assertIn("not a release tag", msgs[0])
        _, errs = rg.check({"GITHUB_REF": "refs/heads/x", "GITHUB_EVENT_NAME": "workflow_dispatch"}, run)
        self.assertEqual(errs, [])
        msgs, _ = rg.check({"GITHUB_REF": "refs/heads/x", "GITHUB_EVENT_NAME": "workflow_dispatch"}, run)
        self.assertTrue(any(m.startswith("::warning::") for m in msgs))
        self.assertEqual(calls, [])

    def test_all_good(self):
        gh = Gh(runs=[full()])
        msgs, errs = rg.check(env(self.base), runner(self.tmp, gh))
        self.assertEqual(errs, [])

    def test_build_number_tag(self):
        gh = Gh(runs=[full()])
        _, errs = rg.check(env(self.base, "1.0.0-42"), runner(self.tmp, gh))
        self.assertEqual(errs, [])

    def test_version_mismatch(self):
        gh = Gh(runs=[full()])
        _, errs = rg.check(env(self.base, "1.0.1"), runner(self.tmp, gh))
        self.assertEqual(self.conds(errs), ["version"])
        self.assertIn("'1.0.1'", errs[0][1])
        self.assertIn("'1.0.0'", errs[0][1])

    def test_build_suffix_is_stripped(self):
        _, errs = rg.check(env(self.base, "1.0.0-17"), runner(self.tmp, Gh(runs=[full()])))
        self.assertEqual(errs, [])
        self.assertEqual(rg.split_tag("1.0.0"), ("1.0.0", None))
        self.assertEqual(rg.split_tag("1.0.0-17"), ("1.0.0", "17"))

    def test_build_suffix_version_mismatch(self):
        _, errs = rg.check(env(self.base, "1.0.1-17"), runner(self.tmp, Gh(runs=[full()])))
        self.assertEqual(self.conds(errs), ["version"])
        self.assertIn("'1.0.1'", errs[0][1])
        self.assertIn("'1.0.0'", errs[0][1])
        self.assertIn("release/1.0.0-17", errs[0][2])

    def test_non_numeric_suffix_not_stripped(self):
        _, errs = rg.check(env(self.base, "1.0.0-rc1"), runner(self.tmp, Gh(runs=[full()])))
        self.assertEqual(self.conds(errs), ["version"])
        self.assertIn("'1.0.0-rc1'", errs[0][1])

    def test_waiver_and_hint_with_build(self):
        sha = self.tagged("run: none -- no full run yet\n")
        msgs, errs = rg.check(env(sha, "1.0.0-17"), runner(self.tmp, Gh(runs=[])))
        self.assertEqual(errs, [])
        self.assertTrue(any("release-waivers/1.0.0.md covers" in m for m in msgs))
        _, errs = rg.check(env(self.base, "1.0.0-17"), runner(self.tmp, Gh(runs=[])))
        self.assertEqual(self.conds(errs), ["gherkin"])
        self.assertIn("release-waivers/1.0.0.md in the tagged tree", errs[0][1])
        self.assertIn("--ref release/1.0.0-17)", errs[0][2])
        self.assertIn("commit release-waivers/1.0.0.md", errs[0][2])

    def test_not_an_ancestor(self):
        git(self.tmp, "checkout", "-q", "-b", "side")
        side = commit(self.tmp, {"x.txt": "x"})
        _, errs = rg.check(env(side), runner(self.tmp, Gh(runs=[full()]), remote="develop"))
        self.assertEqual(self.conds(errs), ["ancestry"])

    def test_main_counts_as_ancestor(self):
        git(self.tmp, "checkout", "-q", "-b", "main")
        m = commit(self.tmp, {"x.txt": "x"})
        git(self.tmp, "checkout", "-q", "develop")
        _, errs = rg.check(env(m), runner(self.tmp, Gh(runs=[full()]), remote="main"))
        self.assertEqual(errs, [])

    def test_no_pr_gate(self):
        _, errs = rg.check(env(self.base), runner(self.tmp, Gh(pr_gate=0, runs=[full()])))
        self.assertEqual(self.conds(errs), ["pr-gate"])

    def test_not_full_run_does_not_count(self):
        runs = [{"display_title": "Gherkin: smoke", "conclusion": "success"}, full("failure")]
        _, errs = rg.check(env(self.base), runner(self.tmp, Gh(runs=runs)))
        self.assertEqual(self.conds(errs), ["gherkin"])

    def waiver_gh(self, jobs, sha=None, status="completed", conclusion="failure"):
        return Gh(
            runs=[full("failure")],
            extra={
                "/jobs": {"jobs": [{"name": n, "conclusion": c} for n, c in jobs]},
                "actions/runs/7": {"head_sha": sha or self.base, "status": status, "conclusion": conclusion},
            },
        )

    def tagged(self, waiver):
        return commit(self.tmp, {"release-waivers/1.0.0.md": waiver})

    def test_waiver_covers_all(self):
        sha = self.tagged("run: 7\nwaive: windows -- flaky runner\nwaive: e2e (mac) -- known\n")
        gh = self.waiver_gh([("windows-build", "failure"), ("e2e (mac)", "cancelled"), ("linux", "success")], sha=sha)
        _, errs = rg.check(env(sha), runner(self.tmp, gh))
        self.assertEqual(errs, [])

    def test_waiver_misses_one(self):
        sha = self.tagged("run: 7\nwaive: windows -- flaky\n")
        gh = self.waiver_gh([("windows-build", "failure"), ("linux", "failure")], sha=sha)
        _, errs = rg.check(env(sha), runner(self.tmp, gh))
        self.assertEqual(self.conds(errs), ["gherkin"])
        self.assertIn("linux", errs[0][1])

    def test_waiver_wrong_sha_or_no_reason(self):
        sha = self.tagged("run: 7\nwaive: windows -- flaky\n")
        gh = self.waiver_gh([("windows-build", "failure")], sha="f" * 40)
        self.assertEqual(self.conds(rg.check(env(sha), runner(self.tmp, gh))[1]), ["gherkin"])
        sha2 = commit(self.tmp, {"release-waivers/1.0.0.md": "run: 7\nwaive: windows\n"})
        gh = self.waiver_gh([("windows-build", "failure")], sha=sha2)
        self.assertEqual(self.conds(rg.check(env(sha2), runner(self.tmp, gh))[1]), ["gherkin"])

    def test_waiver_no_run(self):
        sha = self.tagged("run: none -- no full run exists for this commit yet\n")
        _, errs = rg.check(env(sha), runner(self.tmp, Gh(runs=[])))
        self.assertEqual(errs, [])
        sha2 = commit(self.tmp, {"release-waivers/1.0.0.md": "run: none\n"})
        _, errs = rg.check(env(sha2), runner(self.tmp, Gh(runs=[])))
        self.assertEqual(self.conds(errs), ["gherkin"])

    def bump(self, extra=None):
        files = {CFG: 'let a = 1\nlet latestVersion = "1.0.1"\nlet b = 2\n'}
        files.update(extra or {})
        return commit(self.tmp, files, "bump")

    def test_bump_commit_uses_parent(self):
        bump = self.bump()
        self.assertTrue(rg.is_bump_commit(runner(self.tmp, Gh()), bump))
        # only the parent (base) has a gated pr-gate run
        seen = []
        gh = Gh(runs=[full()])
        orig = gh.__call__

        def spy(path):
            seen.append(path)
            return orig(path)

        msgs, errs = rg.check(env(bump, "1.0.1"), runner(self.tmp, spy, version="1.0.1"))
        self.assertEqual(errs, [])
        self.assertTrue(any(f"head_sha={self.base}" in p and "pr-gate" in p for p in seen))
        self.assertTrue(any("parent" in m for m in msgs))

    def test_bump_commit_with_other_change(self):
        bump = self.bump({"other.txt": "x"})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), bump))
        seen = []
        gh = Gh(runs=[full()])
        orig = gh.__call__
        gh2 = lambda p: (seen.append(p), orig(p))[1]  # noqa: E731
        rg.check(env(bump, "1.0.1"), runner(self.tmp, gh2, version="1.0.1"))
        self.assertTrue(any(f"head_sha={bump}" in p and "pr-gate" in p for p in seen))
        # a second changed line in Config.swift is not a bump either
        bump2 = commit(self.tmp, {CFG: 'let a = 9\nlet latestVersion = "1.0.2"\nlet b = 2\n'})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), bump2))

    def test_bump_commit_tolerates_eof_newline(self):
        base_nl = 'let a = 1\nlet latestVersion = "1.0.0"\nlet b = 2\n'
        # the failed release: bump plus a removed final newline
        bump = commit(self.tmp, {CFG: 'let a = 1\nlet latestVersion = "1.0.1"\nlet b = 2'}, "bump, newline stripped")
        self.assertTrue(rg.is_bump_commit(runner(self.tmp, Gh()), bump))
        msgs, errs = rg.check(env(bump, "1.0.1"), runner(self.tmp, Gh(runs=[full()]), version="1.0.1"))
        self.assertEqual(errs, [])
        self.assertTrue(any(f"checking its parent {self.base}" in m for m in msgs))
        # the other direction: the parent lacks the newline, the bump adds it
        bump2 = commit(self.tmp, {CFG: 'let a = 1\nlet latestVersion = "1.0.2"\nlet b = 2\n'}, "bump, newline added")
        self.assertTrue(rg.is_bump_commit(runner(self.tmp, Gh()), bump2))
        # newline change alone, with no version change, is not a bump
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), commit(self.tmp, {CFG: 'let a = 1\nlet latestVersion = "1.0.2"\nlet b = 2'})))
        # a changed middle line, or an extra blank line at the end, still disqualifies
        git(self.tmp, "reset", "-q", "--hard", self.base)
        self.assertEqual(open(Path(self.tmp) / CFG).read(), base_nl)
        other = commit(self.tmp, {CFG: 'let a = 9\nlet latestVersion = "1.0.1"\nlet b = 2'})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), other))
        git(self.tmp, "reset", "-q", "--hard", self.base)
        extra = commit(self.tmp, {CFG: 'let a = 1\nlet latestVersion = "1.0.1"\nlet b = 2\n\n'})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), extra))
        git(self.tmp, "reset", "-q", "--hard", self.base)
        ws = commit(self.tmp, {CFG: 'let a = 1 \nlet latestVersion = "1.0.1"\nlet b = 2'})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), ws))
        git(self.tmp, "reset", "-q", "--hard", self.base)
        another = commit(self.tmp, {CFG: 'let a = 1\nlet latestVersion = "1.0.1"\nlet b = 2', "other.txt": "x"})
        self.assertFalse(rg.is_bump_commit(runner(self.tmp, Gh()), another))

    SMOKE = "on:\n  pull_request:\n    paths:\n      - 'StarCore/**'\n      - '.github/workflows/gherkin-smoke.yml'\n"

    def ancestor_setup(self, changed, smoke=None):
        """base carries the smoke workflow; green full run on it; a later commit changes `changed`. Returns (green sha, tip)."""
        green_sha = commit(self.tmp, {rg.gnd.PATHS_PATH: self.SMOKE if smoke is None else smoke})
        tip = commit(self.tmp, {changed: "x"})
        return green_sha, tip

    def anc_run(self, sha, run_id=11):
        return {"display_title": "Gherkin: full", "conclusion": "success", "id": run_id, "head_sha": sha}

    def test_gherkin_green_ancestor_irrelevant_changes(self):
        green_sha, tip = self.ancestor_setup("docs/x.md")
        msgs, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=[self.anc_run(green_sha)])))
        self.assertEqual(errs, [])
        self.assertTrue(any("run 11" in m and green_sha in m for m in msgs))

    def test_gherkin_green_ancestor_relevant_change_refused(self):
        green_sha, tip = self.ancestor_setup("StarCore/Sources/x.swift")
        _, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=[self.anc_run(green_sha)])))
        self.assertEqual(self.conds(errs), ["gherkin"])
        self.assertIn("release-waivers/1.0.0.md", errs[0][1])

    def test_gherkin_green_non_ancestor_refused(self):
        green_sha, tip = self.ancestor_setup("docs/x.md")
        git(self.tmp, "checkout", "-q", "-b", "side", self.base)
        other = commit(self.tmp, {"y.txt": "y"})
        git(self.tmp, "checkout", "-q", "develop")
        _, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=[self.anc_run(other)])))
        self.assertEqual(self.conds(errs), ["gherkin"])

    def test_gherkin_unreadable_globs_refused(self):
        green_sha, tip = self.ancestor_setup("docs/x.md", smoke="on:\n  push:\n")
        _, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=[self.anc_run(green_sha)])))
        self.assertEqual(self.conds(errs), ["gherkin"])
        self.assertIn("globs unreadable", errs[0][1])
        # smoke workflow missing from the tree
        git(self.tmp, "reset", "-q", "--hard", self.base)
        tip2 = commit(self.tmp, {"docs/x.md": "x"})
        _, errs = rg.check(env(tip2), runner(self.tmp, Gh(runs=[self.anc_run(self.base)])))
        self.assertEqual(self.conds(errs), ["gherkin"])

    def test_gherkin_ancestor_takes_newest_qualifying(self):
        old_sha, mid = self.ancestor_setup("StarCore/a.swift")  # relevant between old_sha and mid
        tip = commit(self.tmp, {"docs/x.md": "x"})
        runs = [self.anc_run(old_sha, 5), self.anc_run(mid, 9)]
        msgs, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=runs)))
        self.assertEqual(errs, [])
        self.assertTrue(any("run 9" in m for m in msgs))

    def test_gherkin_ancestor_waiver_still_last(self):
        green_sha, tip = self.ancestor_setup("StarCore/x.swift")
        tip = commit(self.tmp, {"release-waivers/1.0.0.md": "run: none -- reason\n"})
        _, errs = rg.check(env(tip), runner(self.tmp, Gh(runs=[self.anc_run(green_sha)])))
        self.assertEqual(errs, [])

    def test_reports_every_failure(self):
        git(self.tmp, "checkout", "-q", "-b", "side")
        side = commit(self.tmp, {"x.txt": "x"})
        _, errs = rg.check(env(side, "9.9.9"), runner(self.tmp, Gh(pr_gate=0, runs=[])))
        self.assertEqual(self.conds(errs), ["version", "ancestry", "pr-gate", "gherkin"])

    def test_main_prints_errors_and_exits_1(self):
        side = commit(self.tmp, {"x.txt": "x"})
        self.assertEqual(rg.main(env(side), runner(self.tmp, Gh(pr_gate=0, runs=[]), remote=self.base)), 1)


if __name__ == "__main__":
    unittest.main()
