import contextlib
import importlib.util
import io
import os
import tempfile
import unittest

_spec = importlib.util.spec_from_file_location(
    "pin_actions", os.path.join(os.path.dirname(__file__), "pin-actions.py"))
pa = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pa)

SHA = "a" * 40


def write(root, path, text):
    path = os.path.join(root, ".github", path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def make_root(text):
    d = tempfile.mkdtemp()
    write(d, "workflows/w.yml", text)
    return d


def workflow(steps="", top="permissions:\n  contents: read\n", limit="    timeout-minutes: 5\n"):
    return f"on: push\n{top}jobs:\n  a:\n    runs-on: ubuntu-24.04\n{limit}    steps:\n{steps}"


def check_output(root):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        status = pa.check(root)
    return status, out.getvalue()


class PinActionsTests(unittest.TestCase):
    def test_check_flags_moving_refs_and_short_sha(self):
        for ref in ["v5", "main", "latest", "abc1234"]:
            root = make_root(workflow(f"      - uses: actions/checkout@{ref}\n"))
            status, out = check_output(root)
            self.assertEqual(status, 1, ref)
            self.assertIn(f"unpinned: .github/workflows/w.yml:9: actions/checkout@{ref}", out)

    def test_check_accepts_sha_and_local(self):
        root = make_root(workflow(f"      - uses: actions/checkout@{SHA} # v5\n      - uses: ./.github/actions/x\n"))
        self.assertEqual(pa.check(root), 0)

    def test_pin_keeps_indent_and_with(self):
        calls = []

        def resolve(name, ref):
            calls.append((name, ref))
            return SHA

        text = workflow("    - name: x\n      uses: actions/cache/save@v5\n      with:\n        path: a\n"
                        "    - uses: actions/cache/save@v5\n    - uses: foo/bar@main\n")
        root = make_root(text)
        pa.pin(root, resolve, "2026-12-12")
        out = open(os.path.join(root, ".github", "workflows", "w.yml")).read()
        self.assertIn(f"      uses: actions/cache/save@{SHA} # v5\n      with:\n        path: a\n", out)
        self.assertIn(f"    - uses: foo/bar@{SHA} # was @main, pinned 2026-12-12\n", out)
        self.assertEqual(len(calls), 2)
        self.assertEqual(pa.check(root), 0)

    def test_check_and_pin_read_composite_actions(self):
        root = make_root(workflow())
        write(root, "actions/x/action.yml", "runs:\n  using: composite\n  steps:\n    - uses: actions/cache@v5\n")
        status, out = check_output(root)
        self.assertEqual(status, 1)
        self.assertIn("unpinned: .github/actions/x/action.yml:4: actions/cache@v5", out)
        pa.pin(root, lambda name, ref: SHA, "2026-12-12")
        self.assertEqual(pa.check(root), 0)

    def test_check_requires_a_time_limit_on_every_job(self):
        status, out = check_output(make_root(workflow(limit="")))
        self.assertEqual(status, 1)
        self.assertIn("no timeout-minutes: .github/workflows/w.yml:5: a", out)

    def test_a_step_limit_is_not_a_job_limit(self):
        root = make_root(workflow("      - run: true\n        timeout-minutes: 5\n", limit=""))
        self.assertEqual(check_output(root)[0], 1)

    def test_check_reads_each_job_separately(self):
        text = workflow() + "\n  # about b\n  b:\n    runs-on: ubuntu-24.04\n    steps: []\n  c:\n    timeout-minutes: 5\n"
        status, out = check_output(make_root(text))
        self.assertEqual(status, 1)
        self.assertEqual([line.split(": ")[-1] for line in out.splitlines()], ["b"])

    def test_a_reusable_workflow_call_needs_no_limit(self):
        # GitHub refuses timeout-minutes on such a job: its limits are on the called workflow's jobs
        text = workflow() + "\n  b:\n    uses: ./.github/workflows/other.yml\n    with:\n      platforms: linux\n"
        self.assertEqual(pa.check(make_root(text)), 0)

    def test_check_requires_top_level_permissions(self):
        text = workflow(top="", limit="    timeout-minutes: 5\n    permissions:\n      contents: read\n")
        status, out = check_output(make_root(text))
        self.assertEqual(status, 1)
        self.assertIn("no top-level permissions: .github/workflows/w.yml", out)

    def test_composite_actions_need_no_permissions_or_limits(self):
        root = make_root(workflow())
        write(root, "actions/x/action.yml", "runs:\n  using: composite\n  steps:\n    - run: true\n")
        self.assertEqual(pa.check(root), 0)


if __name__ == "__main__":
    unittest.main()
