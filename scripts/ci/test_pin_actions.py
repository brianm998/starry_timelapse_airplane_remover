import importlib.util
import os
import tempfile
import unittest

_spec = importlib.util.spec_from_file_location(
    "pin_actions", os.path.join(os.path.dirname(__file__), "pin-actions.py"))
pa = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pa)

SHA = "a" * 40


def make_root(text):
    d = tempfile.mkdtemp()
    os.makedirs(os.path.join(d, ".github", "workflows"))
    with open(os.path.join(d, ".github", "workflows", "w.yml"), "w") as f:
        f.write(text)
    return d


class PinActionsTests(unittest.TestCase):
    def test_check_flags_moving_refs_and_short_sha(self):
        for ref in ["v5", "main", "latest", "abc1234"]:
            root = make_root(f"steps:\n  - uses: actions/checkout@{ref}\n")
            self.assertEqual(pa.check(root), 1, ref)

    def test_check_accepts_sha_and_local(self):
        root = make_root(f"steps:\n  - uses: actions/checkout@{SHA} # v5\n  - uses: ./.github/actions/x\n")
        self.assertEqual(pa.check(root), 0)

    def test_pin_keeps_indent_and_with(self):
        calls = []

        def resolve(name, ref):
            calls.append((name, ref))
            return SHA

        text = ("steps:\n    - name: x\n      uses: actions/cache/save@v5\n      with:\n        path: a\n"
                "    - uses: actions/cache/save@v5\n    - uses: foo/bar@main\n")
        root = make_root(text)
        pa.pin(root, resolve, "2026-12-12")
        out = open(os.path.join(root, ".github", "workflows", "w.yml")).read()
        self.assertIn(f"      uses: actions/cache/save@{SHA} # v5\n      with:\n        path: a\n", out)
        self.assertIn(f"    - uses: foo/bar@{SHA} # was @main, pinned 2026-12-12\n", out)
        self.assertEqual(len(calls), 2)
        self.assertEqual(pa.check(root), 0)


if __name__ == "__main__":
    unittest.main()
