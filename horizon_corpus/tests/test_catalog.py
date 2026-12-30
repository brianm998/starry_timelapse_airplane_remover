# SPDX-License-Identifier: GPL-3.0-or-later
"""catalog.py: the camera from a shoot name, and the owner's values. No network, Keychain or swift."""

import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))

import catalog  # noqa: E402

SID = "0123456789abcdef"


class Guess(unittest.TestCase):
    def test_the_known_names_give_their_cameras(self):
        for name, camera in {
            "05_29_2022-a7sii-3": "Sony a7S II",
            "LRT_08_15_2026-a7riii-1-aurora": "Sony a7R III",
            "10_17_2026-a7riiia-1": "Sony a7R IIIA",
            "01_01_2026_a7iv_2": "Sony a7 IV",
            "FIXED_10_17_2026-a9-1": "Sony a9",
            "LRT_10_17_2026-FX3-1": "Sony FX3",
            "01_18_2026-m1x-1": "Olympus E-M1X",
            "09_16_2023-a7sii-1_ProRes-444_Rec.709F_OriRes_30_UHQ": "Sony a7S II",
        }.items():
            self.assertEqual(catalog.guess_camera(name), camera, name)

    def test_an_unknown_name_gives_nothing(self):
        for name in ("upload-052357c95241", "4240x2832", "a7riiib-1", "xa9", "a99", "", None, 7):
            self.assertIsNone(catalog.guess_camera(name), name)


class Records(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.folder = os.path.join(self.root, "incoming", SID)
        os.makedirs(self.folder)
        self.logged = []
        self.submission("10_17_2026-a7riiia-1")

    def submission(self, name):
        with open(os.path.join(self.folder, "submission.json"), "w") as f:
            json.dump({"sequence": {"name": name}}, f)

    def ensure(self):
        catalog.ensure(self.root, SID, self.folder, self.logged.append)

    def stored(self):
        with open(catalog.record_path(self.root, SID)) as f:
            return json.load(f)

    def test_a_record_is_made_once_without_the_shoot_name(self):
        self.ensure()
        self.assertEqual(self.stored(), {"schema": 1, "id": SID, "camera": "Sony a7R IIIA",
                                         "camera_source": "name", "notes": ""})
        self.submission("upload-052357c95241")
        self.ensure()
        self.assertEqual(self.stored()["camera"], "Sony a7R IIIA")
        self.assertEqual(os.listdir(os.path.join(self.root, "catalog")), [f"{SID}.json"])

    def test_the_owners_value_survives_every_later_pass(self):
        self.ensure()
        catalog.set_values(self.root, SID, *catalog.check("Sony a9", "two\nlines"))
        for _ in range(3):
            self.ensure()
        self.assertEqual(catalog.read(self.root, SID),
                         {"camera": "Sony a9", "camera_source": "owner", "notes": "two\nlines"})
        # notes alone do not make the camera the owner's, nor lose that it already is
        catalog.set_values(self.root, SID, "Sony a9", "")
        self.assertEqual(self.stored()["camera_source"], "owner")

    def test_a_cleared_camera_stays_cleared(self):
        self.ensure()
        catalog.set_values(self.root, SID, *catalog.check("  ", ""))
        self.ensure()
        self.assertEqual((self.stored()["camera"], self.stored()["camera_source"]), (None, "owner"))

    def test_notes_alone_leave_the_camera_from_the_name(self):
        self.ensure()
        catalog.set_values(self.root, SID, "Sony a7R IIIA", "n")
        self.assertEqual(self.stored()["camera_source"], "name")

    def test_a_filesystem_without_hard_links_still_gets_a_record(self):
        with mock.patch("os.link", side_effect=OSError("not supported")):
            self.ensure()
        self.assertEqual(self.stored()["camera"], "Sony a7R IIIA")

    def test_a_record_that_cannot_be_written_is_logged(self):
        with open(os.path.join(self.root, "catalog"), "w"):
            pass
        self.ensure()
        self.assertIn("could not write the catalogue record", self.logged[0])

    def test_no_record_while_submission_json_cannot_be_read(self):
        with open(os.path.join(self.folder, "submission.json"), "w") as f:
            f.write("{")
        self.ensure()
        self.assertFalse(os.path.exists(catalog.record_path(self.root, SID)))


if __name__ == "__main__":
    unittest.main()
