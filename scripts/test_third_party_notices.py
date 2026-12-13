"""Tests for scripts/third-party-notices.py (builds nothing): python3 -m unittest scripts/test_third_party_notices.py"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
spec = importlib.util.spec_from_file_location("ntc", os.path.join(HERE, "third-party-notices.py"))
ntc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ntc)


def ids(target):
    return {c[0] for c in ntc.components_for(target)}


class NoticesTests(unittest.TestCase):
    def test_sqlite_only_where_vendored(self):
        self.assertNotIn("sqlite", ids("cli-macos"))
        self.assertNotIn("sqlite", ids("gui-macos"))
        self.assertNotIn("sqlite", ids("desktop-macos"))
        for t in ("cli-linux", "cli-windows", "desktop-linux", "desktop-windows"):
            self.assertIn("sqlite", ids(t))

    def test_ffmpeg_and_jvm_only_on_gui_and_desktop(self):
        for t in ntc.TARGETS:
            self.assertEqual("ffmpeg" in ids(t), t == "gui-macos" or t.startswith("desktop-"), t)
            self.assertEqual("jvm" in ids(t), t.startswith("desktop-"), t)

    def test_protobuf_and_runtime(self):
        for t in ntc.TARGETS:
            self.assertEqual("protobuf" in ids(t), t.startswith("desktop-"), t)
            self.assertEqual("swift-runtime" in ids(t), not t.endswith("macos"), t)
            self.assertEqual("msvc" in ids(t), t.endswith("windows"), t)

    def test_every_target_has_core_components(self):
        for t in ntc.TARGETS:
            for c in ("star", "kht", "opencv", "zlib", "libpng", "libtiff", "libjpeg-turbo",
                      "ittnotify", "ippicv", "eigen", "semaphore"):
                self.assertIn(c, ids(t), t)

    def test_license_files_have_source_and_version_headers(self):
        files = sorted(os.listdir(ntc.LIC))
        self.assertTrue(files)
        for f in files:
            lines = open(os.path.join(ntc.LIC, f), encoding="utf-8").read().splitlines()
            self.assertTrue(lines[0].startswith("Source: ") and len(lines[0]) > 12, f)
            self.assertTrue(lines[1].startswith("Version: ") and len(lines[1]) > 12, f)
            self.assertTrue(lines[2].startswith("-----"), f)
            self.assertGreater(len(lines), 5, f)

    def test_every_referenced_license_exists_and_is_in_output(self):
        for t in ntc.TARGETS:
            text = ntc.render(t)
            for _id, name, _v, _u, fname, _t, note in ntc.components_for(t):
                self.assertIn(name, text)
                if fname:
                    body = ntc.read_license(fname).splitlines()[4]
                    self.assertIn(body, text, f"{t}: {fname}")
                else:
                    self.assertTrue(note, _id)

    def test_output_excludes_other_targets_components(self):
        mac = ntc.render("cli-macos")
        self.assertNotIn("SQLite", mac)
        self.assertNotIn("FFmpeg", mac)
        self.assertIn("FFmpeg", ntc.render("gui-macos"))

    def test_committed_copies_are_current(self):
        for t in ntc.TARGETS:
            for rel in [ntc.OUTPUTS[t]] + ntc.OUTPUTS_EXTRA.get(t, []):
                with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
                    self.assertEqual(f.read(), ntc.render(t), f"{rel} is stale: run scripts/third-party-notices.py --write-all")
        with open(os.path.join(ROOT, "COPYING"), "rb") as a, open(os.path.join(ROOT, "gui/star/Licenses/COPYING"), "rb") as b:
            self.assertEqual(a.read(), b.read())

    def test_every_license_file_is_used(self):
        used = {c[4] for c in ntc.COMPONENTS if c[4]}
        self.assertEqual(used, set(os.listdir(ntc.LIC)))


if __name__ == "__main__":
    unittest.main()
