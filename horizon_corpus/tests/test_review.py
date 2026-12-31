# SPDX-License-Identifier: GPL-3.0-or-later
"""review.py: the local review page and what Accept and Reject do. No network, Keychain or swift."""

import fcntl
import http.client
import http.server
import io
import json
import os
import re
import subprocess
import sys
import threading
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import drain  # noqa: E402
import review  # noqa: E402
from test_drain import SID, TOKEN as DRAIN_TOKEN, Base  # noqa: E402

PNG = b"\x89PNG\r\n\x1a\nnot really"
TOKEN = "review-token"


class ReviewBase(Base):
    def setUp(self):
        super().setUp()
        self.passes = 0
        self.filed = []
        self.git_calls = []

        def run_pass(extra=None):
            self.passes += 1
            saved = self.env
            self.env = {**saved, **(extra or {})}
            try:
                return self.run_drain(), "drain output"
            finally:
                self.env = saved

        def git(*args):
            self.git_calls.append(args)
            return json.dumps({"schema": 1, "samples": [{"id": "p0-old"}]}) if args[0] == "show" else ""

        def file_task(ids):
            self.filed.append(ids)
            return 77

        self.landing = review.Landing(self.root, "/main", file_task, git=git)
        self.reviewer = review.Reviewer(drain.GitHub(DRAIN_TOKEN, drain.DEFAULT_REPO, opener=self.github), self.root,
                                        run_pass, self.landing)

    def downloaded(self, sid=SID, precision="exact", tags=("snow",)):
        folder = os.path.join(self.root, "incoming", sid)
        os.makedirs(os.path.join(folder, "review"))
        with open(os.path.join(folder, "review", "f0.png"), "wb") as f:
            f.write(PNG)
        with open(os.path.join(folder, "submission.json"), "w") as f:
            json.dump({"id": sid, "created": "2026-12-02T18:40:42Z", "precision": precision, "tags": list(tags),
                       "notes": "<b>hi</b>", "frames": [{}, {}],
                       "sequence": {"kind": "stationary", "name": "seq", "width": 8, "height": 4}}, f)
        return folder


class Decisions(ReviewBase):
    def test_a_downloaded_submission_is_listed_with_its_issue(self):
        self.downloaded()
        number = self.github.issue(SID)
        [item] = self.reviewer.pending()
        self.assertEqual((item["id"], item["issue"], item["state"]), (SID, number, "open"))
        self.assertEqual((item["pictures"], item["submitted_precision"], item["frames"]), (["f0.png"], "exact", 2))

    def test_folders_that_are_not_submissions_are_not_listed(self):
        os.makedirs(os.path.join(self.root, "incoming", ".partial"))
        os.makedirs(os.path.join(self.root, "incoming", "p0-old-sample"))
        self.assertEqual(self.reviewer.pending(), [])

    def test_accept_labels_the_issue_then_runs_a_pass_that_ingests_it(self):
        self.downloaded()
        number = self.github.issue(SID)
        result = self.reviewer.decide(SID, "accept", "approximate", ["snow", "clouds"])
        self.assertTrue(result["ok"], result)
        names = [label["name"] for label in self.github.issues[number - 1]["labels"]]
        self.assertEqual(names[-1], "accepted")
        self.assertEqual(sorted(names[1:-1]), ["precision:approximate", "tag:clouds", "tag:snow"])
        self.assertEqual(self.passes, 1)
        self.assertEqual(self.github.issues[number - 1]["state"], "closed")
        self.assertTrue(self.reviewer.in_corpus(SID))
        accept = next(a for a in self.ingests() if a[2] == "accept")
        self.assertIn("approximate", accept)
        self.assertIn("clouds,snow", accept)

    def test_accept_leaves_the_main_manifest_alone_and_queues_one_landing_task(self):
        self.downloaded()
        self.github.issue(SID)
        before = open(self.manifest).read()
        result = self.reviewer.decide(SID, "accept", "exact")
        self.assertEqual(open(self.manifest).read(), before, "the real manifest is not written")
        self.assertIn("MASON task #77", result["message"])
        self.assertEqual(self.filed, [[SID]])
        self.assertEqual(self.git_calls[-1], ("show", "origin/develop:horizon_test_bench/corpus/manifest.json"))
        entry = os.path.join(self.root, "reports", "landing", f"{SID}.entry.json")
        self.assertEqual(json.load(open(entry))["id"], SID)
        accept = next(a for a in self.ingests() if a[2] == "accept")
        manifest_used = accept[accept.index("--manifest") + 1]
        self.assertNotEqual(manifest_used, self.manifest)
        self.assertFalse(os.path.exists(manifest_used), "the scratch manifest is removed")

    def test_a_task_that_cannot_be_filed_keeps_the_entry_and_still_accepts(self):
        self.downloaded()
        self.github.issue(SID)

        def broken(ids):
            raise RuntimeError("mason is down")

        self.landing.file_task = broken
        result = self.reviewer.decide(SID, "accept", "exact")
        self.assertTrue(result["ok"])
        self.assertIn("could not be filed", result["message"])
        self.assertTrue(os.path.exists(os.path.join(self.root, "reports", "landing", f"{SID}.entry.json")))

    def test_a_bad_request_leaves_no_scratch_manifest(self):
        self.downloaded()
        self.github.issue(SID)
        with self.assertRaises(review.ReviewError):
            self.reviewer.decide(SID, "accept", None)
        self.assertEqual(self.git_calls, [])
        self.assertFalse(os.path.exists(os.path.join(self.root, "reports", "landing")))

    def test_rejecting_touches_no_manifest(self):
        self.downloaded()
        self.github.issue(SID)
        self.reviewer.decide(SID, "reject")
        self.assertEqual((self.git_calls, self.filed), ([], []))

    def test_two_decisions_at_once_are_refused(self):
        self.downloaded()
        self.github.issue(SID)
        self.reviewer.busy.acquire()
        with self.assertRaises(review.ReviewError):
            self.reviewer.decide(SID, "reject")

    def test_reject_deletes_it_and_closes_the_issue(self):
        folder = self.downloaded()
        number = self.github.issue(SID)
        result = self.reviewer.decide(SID, "reject")
        self.assertTrue(result["ok"], result)
        self.assertFalse(os.path.exists(folder))
        self.assertEqual(self.github.issues[number - 1]["state"], "closed")

    def test_requests_that_cannot_be_carried_out_change_nothing(self):
        self.downloaded()
        number = self.github.issue(SID)
        for args in [("../x", "accept", "exact"), (SID, "delete"), (SID, "accept", None), (SID, "accept", "perfect"),
                     ("f" * 16, "reject")]:
            with self.assertRaises(review.ReviewError, msg=str(args)):
                self.reviewer.decide(*args)
        self.assertEqual([label["name"] for label in self.github.issues[number - 1]["labels"]], ["horizon-submission"])
        self.assertEqual(self.passes, 0)

    def test_a_submission_whose_issue_is_closed_cannot_be_decided(self):
        self.downloaded()
        self.github.issue(SID, state="closed")
        with self.assertRaises(review.ReviewError):
            self.reviewer.decide(SID, "reject")

    def test_odd_tags_are_dropped_rather_than_sent_as_labels(self):
        self.downloaded()
        number = self.github.issue(SID)
        self.reviewer.decide(SID, "accept", "exact", ["snow", "bad tag!", "../x", 7])
        names = [label["name"] for label in self.github.issues[number - 1]["labels"]]
        self.assertIn("tag:snow", names)
        self.assertEqual([n for n in names if n.startswith("tag:")], ["tag:snow"])


class PerFrame(ReviewBase):
    def moving(self, count=13):
        """A moving submission; frame 1's mask has its own precision and tags, the others inherit."""
        folder = self.downloaded(precision="approximate", tags=("snow",))
        names = [f"IMG_{i}.tif" for i in range(count)]
        with open(os.path.join(folder, "submission.json")) as f:
            document = json.load(f)
        document["sequence"]["kind"] = "moving"
        document["frames"] = [{"name": n, "file": f"frames/{n}"} for n in names]
        document["masks"] = [{"file": f"masks/{i}.png", "applies_to": n} for i, n in enumerate(names)]
        document["masks"][1].update(precision="exact", tags=["moon"])
        with open(os.path.join(folder, "submission.json"), "w") as f:
            json.dump(document, f)
        for i in range(count):
            with open(os.path.join(folder, "review", f"IMG_{i}.png"), "wb") as f:
                f.write(PNG)
        return self.github.issue(SID)

    def labels(self, number):
        return [label["name"] for label in self.github.issues[number - 1]["labels"]][1:]

    def decision_file(self):
        return drain.decision_path(self.root, SID)

    def capture(self):
        """What the decision file held when `ingest accept` was run with it."""
        seen = []
        runner = self.runner

        def reading(argv, cwd=None, env=None):
            if "--mask-details" in argv:
                with open(argv[argv.index("--mask-details") + 1]) as f:
                    seen.append(json.load(f)["frames"])
            return runner(argv, cwd=cwd, env=env)

        self.runner = reading
        return seen

    def test_every_mask_of_a_moving_submission_is_listed_with_its_picture_and_values(self):
        self.moving()
        [item] = self.reviewer.pending()
        self.assertEqual(len(item["masks"]), 13)
        self.assertEqual(item["masks"][0], {"applies_to": "IMG_0.tif", "picture": "IMG_0.png",
                                            "precision": "approximate", "tags": ["snow"]})
        self.assertEqual(item["masks"][1], {"applies_to": "IMG_1.tif", "picture": "IMG_1.png",
                                            "precision": "exact", "tags": ["moon"]})
        self.assertEqual([m["picture"] for m in item["masks"]], [f"IMG_{i}.png" for i in range(13)])

    def test_a_stationary_submission_has_no_mask_entries(self):
        self.downloaded()
        self.github.issue(SID)
        self.assertEqual(self.reviewer.pending()[0]["masks"], [])
        with self.assertRaises(review.ReviewError):
            self.reviewer.decide(SID, "accept", "exact", frames=[{"applies_to": "all", "precision": "exact",
                                                                  "tags": []}])

    def test_correcting_one_frame_writes_the_file_and_leaves_the_others(self):
        number = self.moving()
        seen = self.capture()
        result = self.reviewer.decide(SID, "accept", frames=[{"applies_to": "IMG_2.tif", "precision": "exact",
                                                              "tags": ["water"]}])
        self.assertTrue(result["ok"], result)
        [frames] = seen
        self.assertEqual(len(frames), 13)
        self.assertEqual(frames[2], {"applies_to": "IMG_2.tif", "precision": "exact", "tags": ["water"]})
        self.assertEqual(frames[0], {"applies_to": "IMG_0.tif", "precision": "approximate", "tags": ["snow"]})
        self.assertEqual(frames[1], {"applies_to": "IMG_1.tif", "precision": "exact", "tags": ["moon"]})
        self.assertEqual(self.labels(number), ["precision:approximate", "tag:moon", "tag:snow", "tag:water",
                                               "accepted"])
        self.assertFalse(os.path.exists(self.decision_file()))

    def test_all_frames_exact_labels_exact_and_the_file_is_there_before_any_label(self):
        number = self.moving(2)
        there = []
        add = self.reviewer.github.add_labels

        def labelling(n, labels):
            there.append(os.path.isfile(self.decision_file()))
            add(n, labels)

        self.reviewer.github.add_labels = labelling
        self.reviewer.run_pass = lambda extra=None: (1, "not now")
        self.reviewer.decide(SID, "accept", frames=[{"applies_to": "IMG_0.tif", "precision": "exact", "tags": []}])
        self.assertEqual(there, [True, True])
        self.assertEqual(self.labels(number), ["precision:exact", "tag:moon", "accepted"])
        self.assertTrue(os.path.exists(self.decision_file()), "kept for the next pass")
        # a later decision without frames is the one that counts
        self.reviewer.decide(SID, "accept", "exact")
        self.assertFalse(os.path.exists(self.decision_file()))

    def test_a_decision_without_frames_writes_no_file(self):
        number = self.moving(2)
        self.reviewer.run_pass = lambda extra=None: (1, "not now")
        self.reviewer.decide(SID, "accept", "exact", ["snow"])
        self.assertFalse(os.path.exists(os.path.join(self.root, "reports", "decisions")))
        self.assertEqual(self.labels(number), ["precision:exact", "tag:snow", "accepted"])

    def test_bad_frames_add_no_label_and_leave_no_file(self):
        number = self.moving(2)
        good = {"applies_to": "IMG_0.tif", "precision": "exact", "tags": []}
        for frames in ([{**good, "applies_to": "IMG_9.tif"}], [{**good, "applies_to": ["IMG_0.tif"]}],
                       [{**good, "precision": "perfect"}], [{**good, "tags": ["bad tag!"]}],
                       [{**good, "tags": [7]}], [{**good, "tags": "snow"}], [good, good], ["IMG_0.tif"], [], "x"):
            with self.assertRaises(review.ReviewError, msg=str(frames)):
                self.reviewer.decide(SID, "accept", "exact", frames=frames)
        self.assertEqual((self.labels(number), self.passes, self.git_calls), ([], 0, []))
        self.assertFalse(os.path.exists(self.decision_file()))

    def test_a_failure_to_label_removes_the_file(self):
        self.moving(2)
        self.github.fail[("POST", r"/labels$")] = 502
        with self.assertRaises(drain.DrainError):
            self.reviewer.decide(SID, "accept", frames=[{"applies_to": "IMG_0.tif", "precision": "exact",
                                                         "tags": []}])
        self.assertEqual(os.listdir(os.path.dirname(self.decision_file())), [])


class Served(ReviewBase):
    def setUp(self):
        super().setUp()
        self.downloaded()
        self.github.issue(SID)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), None)
        port = self.server.server_address[1]
        self.server.RequestHandlerClass = review.make_handler(
            self.reviewer, "brianm998/star-horizon-test-data", TOKEN, {f"127.0.0.1:{port}"})
        self.port = port
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def call(self, method, path, body=None, headers=None, host=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20)
        c.putrequest(method, path, skip_host=True)
        c.putheader("Host", host or f"127.0.0.1:{self.port}")
        for key, value in (headers or {}).items():
            c.putheader(key, value)
        data = json.dumps(body).encode() if body is not None else None
        c.putheader("Content-Length", str(len(data or b"")))
        c.endheaders(data)
        r = c.getresponse()
        out = r.status, r.read()
        c.close()
        return out

    def test_the_page_lists_the_submission_and_escapes_what_a_submitter_wrote(self):
        status, body = self.call("GET", "/")
        text = body.decode()
        self.assertEqual(status, 200)
        self.assertIn(f"/img/{SID}/f0.png", text)
        self.assertNotIn("<b>hi</b>", text)
        self.assertIn("&lt;b&gt;hi&lt;/b&gt;", text)
        self.assertIn(TOKEN, text)

    def test_the_card_lists_the_findings_escaped_with_a_near_duplicate_marked(self):
        with open(os.path.join(self.root, "incoming", SID, "review", "findings.json"), "w") as f:
            json.dump({"findings": ["soft nearDuplicate: 2 frame(s) look like corpus sample p0-a",
                                    "soft darkSky: <i>x</i>"],
                       "duplicate_of": {"p0-a": 2}}, f)
        item = self.reviewer.pending()[0]
        self.assertEqual(item["findings"]["duplicate_of"], {"p0-a": 2})
        text = self.call("GET", "/")[1].decode()
        self.assertIn('<li class="bad">soft nearDuplicate: 2 frame(s) look like corpus sample p0-a</li>', text)
        self.assertIn("<li>soft darkSky: &lt;i&gt;x&lt;/i&gt;</li>", text)
        self.assertNotIn("<i>x</i>", text)
        self.assertIn("same footage as corpus sample p0-a (2 frame(s))", text)

    def test_the_card_shows_the_first_fit_escaped_and_marks_a_bad_one(self):
        fits = [
            {"frame": "f0.png", "star_version": "1.0.0", "method": "combined-band",
             "mean_error_pct": 2.44, "p95_error_pct": 11.2, "columns_off_pct": 28.0},
            {"frame": "f1.png", "star_version": "<b>9</b>", "method": "automatic",
             "mean_error_pct": 0.5, "p95_error_pct": 2.0, "columns_off_pct": 1.0},
            {"frame": "f2.png", "star_version": "1.0.0", "method": "automatic",
             "sky_miss_pct": 1.0, "ground_leak_pct": 2.5},
        ]
        with open(os.path.join(self.root, "incoming", SID, "review", "findings.json"), "w") as f:
            json.dump({"findings": [], "duplicate_of": {}, "first_fit": fits}, f)
        text = self.call("GET", "/")[1].decode()
        self.assertIn('<div class="row bad">first fit (star 1.0.0, combined-band): mean 2.4%, p95 11.2%, '
                      '28% of columns off</div>', text)
        self.assertIn('<div class="row">first fit (star &lt;b&gt;9&lt;/b&gt;, automatic): mean 0.5%, p95 2.0%, '
                      '1% of columns off</div>', text)
        self.assertNotIn("<b>9</b>", text)
        self.assertIn('<div class="row bad">first fit (star 1.0.0, automatic): sky miss 1.0%, ground leak 2.5%</div>',
                      text)

    def test_pictures_are_served_and_nothing_outside_review_is(self):
        self.assertEqual(self.call("GET", f"/img/{SID}/f0.png"), (200, PNG))
        self.assertEqual(self.call("GET", f"/img/{SID}/..%2Fsubmission.json")[0], 404)
        self.assertEqual(self.call("GET", f"/img/{SID}/submission.json")[0], 404)

    def test_another_host_name_is_refused(self):
        self.assertEqual(self.call("GET", "/", host="evil.example:80")[0], 403)
        self.assertEqual(self.call("POST", "/api/decide", {"id": SID}, {"X-Review-Token": TOKEN},
                                   host="evil.example:80")[0], 403)

    def test_frames_are_passed_through_by_the_post_handler(self):
        status, body = self.call("POST", "/api/decide", {"id": SID, "decision": "accept", "precision": "exact",
                                                         "frames": [{"applies_to": "nope"}]},
                                 {"X-Review-Token": TOKEN})
        self.assertEqual(status, 400)
        self.assertIn("per-frame", json.loads(body)["error"])
        self.assertEqual(self.passes, 0)

    def test_a_decision_needs_the_token(self):
        self.assertEqual(self.call("POST", "/api/decide", {"id": SID, "decision": "reject"})[0], 403)
        status, _ = self.call("POST", "/api/decide", {"id": SID, "decision": "reject"}, {"X-Review-Token": "x"})
        self.assertEqual(status, 403)
        self.assertEqual(self.passes, 0)

    def test_a_decision_over_http_runs_the_pass(self):
        status, body = self.call("POST", "/api/decide", {"id": SID, "decision": "accept", "precision": "exact",
                                                         "tags": ["snow"]}, {"X-Review-Token": TOKEN})
        self.assertEqual(status, 200, body)
        self.assertTrue(json.loads(body)["ok"])
        status, body = self.call("POST", "/api/decide", {"id": SID, "decision": "accept"}, {"X-Review-Token": TOKEN})
        self.assertEqual(status, 400)
        self.assertIn("error", json.loads(body))


DRAFT = "p0-03_21_2026-m1x-1"


class CommandsBase(ReviewBase):
    def draft(self, sid=DRAFT, kind="stationary", checks=True, edit=None):
        """An owner's import in incoming/, as the p0 drafts are: no GitHub issue, no precision."""
        folder = os.path.join(self.root, "incoming", sid)
        for name in ("review", "frames", "masks"):
            os.makedirs(os.path.join(folder, name))
        document = {
            "schema": 1, "id": sid, "source": "owner-import-p0", "created": "2026-12-27T21:26:22-08:00",
            "precision": None, "tags": [], "notes": "draft", "import_problems": [],
            "sequence": {"kind": kind, "name": "seq", "width": 8, "height": 4, "bit_depth": 16, "format": "tiff",
                         "frame_count": 885},
            "frames": [{"name": n, "file": f"frames/{n}", "index": i, "role": "masked"}
                       for i, n in enumerate(("a.tif", "b.tif"))],
            "masks": [{"applies_to": "all", "file": "masks/horizon.tiff"}] if kind == "stationary" else
                     [{"applies_to": n, "file": f"masks/{n}"} for n in ("a.tif", "b.tif")],
        }
        if edit:
            edit(document)
        with open(os.path.join(folder, "submission.json"), "w") as f:
            json.dump(document, f)
        with open(os.path.join(folder, "review", "a.png"), "wb") as f:
            f.write(PNG)
        if checks:
            with open(os.path.join(folder, "review", "findings.json"), "w") as f:
                json.dump({"findings": ["soft darkSky: x"], "duplicate_of": {}, "first_fit": [
                    {"star_version": "1.0.0", "method": "automatic", "mean_error_pct": float("nan"),
                     "sky_miss_pct": 3.0}]}, f)
        return folder

    def complete_download(self):
        """`downloaded()` naming its files, as every drained submission does."""
        folder = self.downloaded()
        with open(os.path.join(folder, "submission.json")) as f:
            document = json.load(f)
        document.update(frames=[{"name": "a.tif", "file": "frames/a.tif"}],
                        masks=[{"file": "masks/horizon.png", "applies_to": "all"}])
        with open(os.path.join(folder, "submission.json"), "w") as f:
            json.dump(document, f)
        return folder

    def upload(self, **issue):
        folder = self.complete_download()
        with open(os.path.join(folder, "review", "findings.json"), "w") as f:
            json.dump({"findings": []}, f)
        return self.github.issue(SID, **issue)

    def command(self, argv, request=None, **options):
        """(exit code, the one JSON object on standard output)."""
        out = io.StringIO()
        options.setdefault("landing", self.landing)
        options.setdefault("run_pass", self.reviewer.run_pass)
        code = review.command_line(argv, env=self.env, runner=self.runner, stdin=io.StringIO(json.dumps(request)),
                                   stdout=out, opener=self.github, cache_dir=self.cache, log=self.logged.append,
                                   **options)
        text = out.getvalue()
        return code, json.loads(text) if text else None

    def listed(self):
        code, answer = self.command(["list", "--json"])
        self.assertEqual((code, answer["schema"]), (0, 1))
        return {s["id"]: s for s in answer["submissions"]}, answer["github_error"]

    def decide(self, **request):
        return self.command(["decide", "--json"], request)

    def snapshot(self):
        return sorted((os.path.relpath(os.path.join(d, n), self.root), os.path.getsize(os.path.join(d, n)))
                      for d, _, names in os.walk(self.root) for n in names)


class Commands(CommandsBase):
    def test_list_gives_uploads_and_local_drafts(self):
        number = self.upload()
        folder = self.draft()
        self.draft("p0-not-an-import", edit=lambda d: d.update(source="user-upload"))
        os.makedirs(os.path.join(self.root, "incoming", ".partial"))
        items, error = self.listed()
        self.assertIsNone(error)
        self.assertEqual(sorted(items), [SID, DRAFT])
        upload, draft = items[SID], items[DRAFT]
        self.assertEqual((upload["origin"], upload["issue"], upload["state"], upload["precision"], upload["tags"]),
                         ("github", number, "open", "exact", ["snow"]))
        self.assertEqual(upload["issue_url"],
                         f"https://github.com/brianm998/star-horizon-test-data/issues/{number}")
        self.assertEqual((draft["origin"], draft["folder"], draft["kind"], draft["sequence"], draft["precision"]),
                         ("local", folder, "stationary", "seq", None))
        self.assertEqual((draft["width"], draft["height"], draft["bit_depth"], draft["format"],
                          draft["frame_count"], draft["notes"], draft["import_problems"]),
                         (8, 4, 16, "tiff", 885, "draft", []))
        self.assertEqual((draft["issue"], draft["issue_url"], draft["state"], draft["can_decide"], draft["why_not"]),
                         (None, None, None, True, None))
        self.assertEqual(draft["frames"][0], {"name": "a.tif", "file": "frames/a.tif", "index": 0, "role": "masked"})
        self.assertEqual(draft["masks"], [{"file": "masks/horizon.tiff", "applies_to": "all", "picture": "a.png",
                                           "precision": "", "tags": []}])
        self.assertEqual(draft["interaction"], [])
        [fit] = draft["findings"]["first_fit"]
        self.assertEqual((fit["bad"], fit["mean_error_pct"]), (True, None))
        self.assertIn("sky miss 3.0%", fit["text"])

    def test_interaction_files_are_listed(self):
        record = {"frame": "a.tif", "method": "combined-band", "star_version": "1.0",
                  "band": {"file": "interaction/a-band.tif"}, "first_mask": {"file": "interaction/a-first.tif"}}
        self.draft(edit=lambda d: d.update(interaction=[record, {**record, "method": "automatic", "band": None}]))
        items, _ = self.listed()
        self.assertEqual([(r["band"], r["first_mask"]) for r in items[DRAFT]["interaction"]],
                         [("interaction/a-band.tif", "interaction/a-first.tif"), (None, "interaction/a-first.tif")])

    def test_only_json_reaches_standard_output(self):
        self.draft()
        out, stray = io.StringIO(), io.StringIO()
        noisy = self.runner

        def printing(argv, cwd=None, env=None):
            print("chatter")
            return noisy(argv, cwd=cwd, env=env)

        with mock.patch("sys.stderr", stray):
            review.command_line(["list", "--json"], env=self.env, runner=printing, stdout=out, opener=self.github)
        self.assertEqual(len(json.loads(out.getvalue())["submissions"]), 1)
        self.assertIn("chatter", stray.getvalue())

    def test_with_github_failing_the_list_still_comes_and_says_so(self):
        self.upload()
        self.draft()
        self.github.fail[("POST", r"^/graphql$")] = 502
        items, error = self.listed()
        self.assertIn("502", error)
        self.assertEqual((items[SID]["can_decide"], items[DRAFT]["can_decide"]), (False, True))
        self.assertIn("GitHub", items[SID]["why_not"])
        self.token = ""
        _, error = self.listed()
        self.assertIn("Keychain", error)

    def test_accepting_a_draft_ingests_on_a_scratch_manifest_and_files_one_task_without_github(self):
        self.draft()
        before = open(self.manifest).read()
        code, answer = self.decide(id=DRAFT, decision="accept", precision="approximate", tags=["snow", "moon", "x y"])
        self.assertEqual((code, answer["ok"]), (0, True), answer)
        self.assertEqual(sorted(answer), ["message", "ok", "output"])
        self.assertIn("MASON task #77", answer["message"])
        self.assertIn(f"accepted {DRAFT}", answer["output"])
        self.assertEqual(self.filed, [[DRAFT]])
        [accept] = self.ingests()
        self.assertEqual(accept[2:8], ["accept", DRAFT, "--precision", "approximate", "--tags", "moon,snow"])
        self.assertNotIn("--mask-details", accept)
        scratch = accept[accept.index("--manifest") + 1]
        self.assertNotEqual(scratch, self.manifest)
        self.assertFalse(os.path.exists(scratch))
        self.assertEqual(open(self.manifest).read(), before)
        self.assertTrue(os.path.exists(os.path.join(self.root, "reports", "landing", f"{DRAFT}.entry.json")))
        self.assertEqual(self.github.requests, [])
        self.assertFalse(any(argv[0] == "/usr/bin/security" for argv, _ in self.commands))

    def test_a_draft_takes_per_frame_values_and_leaves_no_decision_file(self):
        self.draft(kind="moving")
        seen = []
        runner = self.runner

        def reading(argv, cwd=None, env=None):
            if "--mask-details" in argv:
                with open(argv[argv.index("--mask-details") + 1]) as f:
                    seen.append(json.load(f)["frames"])
            return runner(argv, cwd=cwd, env=env)

        self.runner = reading
        code, answer = self.decide(id=DRAFT, decision="accept", precision="exact",
                                   frames=[{"applies_to": "b.tif", "precision": "approximate", "tags": ["water"]}])
        self.assertEqual(code, 0, answer)
        self.assertEqual(seen, [[{"applies_to": "a.tif", "precision": "exact", "tags": []},
                                 {"applies_to": "b.tif", "precision": "approximate", "tags": ["water"]}]])
        self.assertFalse(os.path.exists(drain.decision_path(self.root, DRAFT)))

    def test_rejecting_a_draft_runs_ingest_reject(self):
        folder = self.draft()
        code, answer = self.decide(id=DRAFT, decision="reject")
        self.assertEqual((code, answer["ok"]), (0, True), answer)
        [argv] = self.ingests()
        self.assertEqual(argv[2:6], ["reject", DRAFT, "--reason", "rejected in review"])
        self.assertFalse(os.path.exists(folder))
        self.assertEqual((self.github.requests, self.filed, self.git_calls), ([], [], []))

    def test_an_ingest_that_fails_is_answered_and_leaves_nothing_staged(self):
        folder = self.draft()
        self.broken["accept"] = (1, "hard check failure")
        code, answer = self.decide(id=DRAFT, decision="accept", precision="exact")
        self.assertEqual((code, answer["ok"]), (1, False))
        self.assertIn("ingest accept failed", answer["message"])
        self.assertIn("hard check failure", answer["output"])
        self.assertTrue(os.path.isdir(folder))
        self.assertEqual(os.listdir(os.path.join(self.root, "reports", "landing")), [])
        self.assertEqual(self.filed, [])

    def test_an_upload_is_decided_by_its_labels_and_a_pass(self):
        number = self.upload()
        code, answer = self.decide(id=SID, decision="accept", precision="exact", tags=["snow"])
        self.assertEqual((code, answer["ok"], self.passes), (0, True, 1), answer)
        self.assertEqual(self.github.issues[number - 1]["state"], "closed")

    def test_the_pass_after_a_decision_waits_for_the_lock(self):
        done = mock.Mock(returncode=0, stdout="", stderr="")
        with mock.patch("subprocess.run", return_value=done) as run:
            review.run_drain_pass({})
        self.assertEqual(run.call_args[0][0][-2:], ["--wait", "1800"])

    def test_a_draft_decision_waits_for_the_pass_that_holds_the_lock(self):
        self.draft()
        os.makedirs(self.cache)
        lock = open(os.path.join(self.cache, "lock"), "w")
        self.addCleanup(lock.close)
        fcntl.flock(lock, fcntl.LOCK_EX)
        self.command(["list", "--json"])
        code, answer = self.command(["decide", "--json"], {"id": DRAFT, "decision": "reject"}, lock_wait=0.1)
        self.assertEqual((code, self.ingests()), (1, []))
        self.assertIn("still running", answer["message"])
        release = threading.Timer(0.3, lambda: fcntl.flock(lock, fcntl.LOCK_UN))
        release.start()
        self.addCleanup(release.cancel)
        code, answer = self.decide(id=DRAFT, decision="reject")
        self.assertEqual((code, answer["ok"]), (0, True), answer)

    def assert_refused(self, expected, **request):
        before = self.snapshot()
        labels = [[label["name"] for label in i["labels"]] for i in self.github.issues]
        code, answer = self.decide(**request)
        self.assertEqual((code, answer["ok"]), (1, False), answer)
        self.assertIn(expected, answer["message"])
        self.assertEqual(self.snapshot(), before)
        self.assertEqual([[label["name"] for label in i["labels"]] for i in self.github.issues], labels)
        self.assertEqual((self.passes, self.ingests(), self.filed, self.git_calls), (0, [], [], []))

    def test_unknown_ids_and_bad_requests_are_refused(self):
        self.upload()
        self.draft()
        for sid in ("p0-gone", "f" * 16, "../x", None, 7):
            self.assert_refused("not waiting", id=sid, decision="reject")
        self.assert_refused("accept or reject", id=DRAFT, decision="delete")
        self.assert_refused("exact or approximate", id=DRAFT, decision="accept")
        self.assert_refused("per-frame", id=DRAFT, decision="accept",
                            frames=[{"applies_to": "all", "precision": "exact", "tags": []}])
        code, answer = self.command(["decide", "--json"], ["not", "an", "object"])
        self.assertEqual((code, answer["ok"]), (1, False))

    def test_submissions_without_checks_are_refused(self):
        self.draft(checks=False)
        self.complete_download()
        self.github.issue(SID)
        for sid in (DRAFT, SID):
            self.assert_refused("checks have not run", id=sid, decision="accept", precision="exact")
            self.assert_refused("checks have not run", id=sid, decision="reject")

    def test_an_upload_without_an_open_issue_is_refused(self):
        self.upload(state="closed")
        self.assert_refused("no open issue", id=SID, decision="reject")

    def test_unsafe_paths_are_listed_without_files_and_refused(self):
        cases = {
            "p0-up": lambda d: d["frames"][0].update(file="../../x"),
            "p0-abs": lambda d: d["masks"][0].update(file="/etc/passwd"),
            "p0-band": lambda d: d.update(interaction=[{"band": {"file": "review/a.png"}, "first_mask": None}]),
            "p0-shape": lambda d: d.update(frames="x"),
        }
        for sid, edit in cases.items():
            self.draft(sid, edit=edit)
        folder = self.draft("p0-link")
        os.symlink(self.manifest, os.path.join(folder, "frames", "a.tif"))
        items, _ = self.listed()
        for sid in list(cases) + ["p0-link"]:
            item = items[sid]
            self.assertEqual((item["frames"], item["masks"], item["interaction"], item["can_decide"]),
                             ([], [], [], False), sid)
            self.assertIn("submission.json", item["why_not"])
            self.assert_refused("cannot be decided", id=sid, decision="reject")

    def test_an_unreadable_submission_is_listed_not_skipped(self):
        for sid in (DRAFT, SID):
            folder = os.path.join(self.root, "incoming", sid)
            os.makedirs(folder)
            with open(os.path.join(folder, "submission.json"), "w") as f:
                f.write("{")
        items, _ = self.listed()
        self.assertEqual(sorted(items), [SID, DRAFT])
        for sid, item in items.items():
            self.assertIn("cannot be read", item["why_not"])
            self.assert_refused("cannot be read", id=sid, decision="reject")


class Revise(CommandsBase):
    """`revise`: a waiting submission's mask is replaced by `ingest revise-mask`."""

    def setUp(self):
        super().setUp()
        plain = self.runner
        self.revisions = []

        def runner(argv, cwd=None, env=None):
            if argv[1:3] != ["ingest", "revise-mask"]:
                return plain(argv, cwd=cwd, env=env)
            self.commands.append((argv, env))
            self.revisions.append(argv)
            if "revise-mask" in self.broken:
                return subprocess.CompletedProcess(argv, 1, "", self.broken["revise-mask"][1])
            folder = os.path.join(self.root, "incoming", argv[3])
            mask = argv[argv.index("--mask") + 1]
            backup = os.path.join(folder, "masks-submitted", os.path.basename(mask))
            os.makedirs(os.path.dirname(backup), exist_ok=True)
            with open(backup, "wb") as f:
                f.write(b"submitted")
            return subprocess.CompletedProcess(argv, 0, "reviewed again\n", "")

        self.runner = runner

    def revise(self, **request):
        return self.command(["revise", "--json"], request)

    def assert_nothing_done(self, expected, **request):
        before = self.snapshot()
        code, answer = self.revise(**request)
        self.assertEqual((code, answer["ok"]), (1, False), answer)
        self.assertIn(expected, answer["message"])
        self.assertEqual((self.revisions, self.snapshot()), ([], before))

    def test_a_draft_is_revised_without_github_and_answers_with_the_new_entry(self):
        self.draft(kind="moving")
        image = os.path.join(self.tmp, "edited.png")
        code, answer = self.revise(id=DRAFT, mask="masks/a.tif", **{"from": image})
        self.assertEqual((code, answer["ok"]), (0, True), answer)
        [argv] = self.revisions
        self.assertEqual(argv[1:], ["ingest", "revise-mask", DRAFT, "--mask", "masks/a.tif", "--from", image,
                                    "--root", self.root])
        self.assertEqual(self.commands[-1][1]["STAR_USE_GPU_FOR_MERGE"], "0")
        self.assertEqual(answer["output"], "reviewed again")
        self.assertEqual([m.get("revised", False) for m in answer["submission"]["masks"]], [True, False])
        self.assertIn("camera", answer["submission"])
        self.assertEqual(self.github.requests, [])
        listed = self.listed()[0][DRAFT]
        for key in ("camera", "camera_source", "owner_notes"):
            self.assertEqual(answer["submission"][key], listed[key], key)
        self.assertEqual([m.get("revised", False) for m in self.listed()[0][DRAFT]["masks"]], [True, False])

    def test_revert_is_passed_on(self):
        self.draft()
        code, answer = self.revise(id=DRAFT, mask="masks/horizon.tiff", revert=True)
        self.assertEqual((code, answer["ok"]), (0, True), answer)
        self.assertEqual(self.revisions[0][4:], ["--mask", "masks/horizon.tiff", "--revert", "--root", self.root])
        self.assertIn("Restored", answer["message"])

    def test_a_drained_upload_is_revised(self):
        self.upload()
        code, answer = self.revise(id=SID, mask="masks/horizon.png", revert=True)
        self.assertEqual((code, answer["ok"], len(self.revisions)), (0, True, 1), answer)
        self.assertTrue(answer["submission"]["can_decide"], answer)

    def test_an_upload_whose_release_still_exists_is_refused(self):
        self.upload()
        self.github.release(SID, [])
        self.assert_nothing_done("draft release", id=SID, mask="masks/horizon.png", revert=True)

    def test_an_unreachable_github_refuses_an_upload(self):
        self.upload()
        self.github.fail[("POST", "/graphql")] = 502
        self.assert_nothing_done("502", id=SID, mask="masks/horizon.png", revert=True)
        self.github.fail.clear()
        self.token = None
        self.assert_nothing_done("no GitHub token", id=SID, mask="masks/horizon.png", revert=True)

    def test_bad_requests_are_refused(self):
        self.draft()
        mask = "masks/horizon.tiff"
        self.assert_nothing_done("not waiting", id="p0-gone", mask=mask, revert=True)
        self.assert_nothing_done("not waiting", id="../x", mask=mask, revert=True)
        self.assert_nothing_done("no mask", id=DRAFT, mask="--root", revert=True)
        self.assert_nothing_done("either", id=DRAFT, mask=mask)
        self.assert_nothing_done("either", id=DRAFT, mask=mask, revert=True, **{"from": "/x.png"})
        self.assert_nothing_done("absolute", id=DRAFT, mask=mask, **{"from": "x.png"})

    def test_a_tool_that_refuses_is_answered(self):
        self.draft()
        self.broken["revise-mask"] = (1, "edited.png is all sky")
        code, answer = self.revise(id=DRAFT, mask="masks/horizon.tiff", **{"from": "/edited.png"})
        self.assertEqual((code, answer["ok"]), (1, False), answer)
        self.assertIn("all sky", answer["output"])


class Catalogue(CommandsBase):
    def sample(self, sid, kind="stationary", name="10_17_2026-a7riiia-1", edit=None):
        """An accepted sample, made as a draft and moved as ingest does."""
        def named(document):
            document["sequence"]["name"] = name
            document["precision"] = "exact"
            document["scene_group"] = "own-group"
            if edit:
                edit(document)

        folder = self.draft(sid, kind=kind, edit=named)
        target = os.path.join(self.root, "corpus", kind, sid)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        os.rename(folder, target)
        return target

    def manifest_lists(self, *samples):
        def git(*args):
            self.git_calls.append(args)
            return json.dumps({"schema": 1, "samples": list(samples)})

        self.landing.git = git

    def corpus(self):
        code, answer = self.command(["corpus", "--json"])
        self.assertEqual((code, answer["schema"]), (0, 1))
        return {s["id"]: s for s in answer["samples"]}, answer["manifest_error"]

    def set_catalog(self, **request):
        return self.command(["catalog-set", "--json"], request)

    def test_corpus_lists_samples_in_and_out_of_the_manifest_without_github_or_a_token(self):
        folder = self.sample("p0-in")
        os.makedirs(os.path.join(folder, "frames-reduced"))
        for name in ("a.tif", "._a.tif"):
            open(os.path.join(folder, "frames-reduced", name), "w").close()
        self.sample("p0-out", kind="moving", name="seq")
        self.manifest_lists({"id": "p0-in", "split": "holdout", "scene_group": "shared", "precision": "approximate",
                             "tags": ["snow"]})
        items, error = self.corpus()
        self.assertIsNone(error)
        inside, outside = items["p0-in"], items["p0-out"]
        self.assertEqual((inside["in_manifest"], inside["split"], inside["scene_group"], inside["precision"],
                          inside["tags"]), (True, "holdout", "shared", "approximate", ["snow"]))
        self.assertEqual((outside["in_manifest"], outside["split"], outside["scene_group"], outside["precision"]),
                         (False, None, "own-group", "exact"))
        self.assertEqual((inside["folder"], inside["kind"], inside["source"], inside["width"], inside["height"],
                          inside["bit_depth"], inside["format"], inside["frame_count"], inside["notes"]),
                         (folder, "stationary", "owner-import-p0", 8, 4, 16, "tiff", 885, "draft"))
        self.assertEqual([f["file"] for f in inside["frames"]], ["frames/a.tif", "frames/b.tif"])
        self.assertEqual(inside["reduced_frames"], ["frames-reduced/a.tif"])
        self.assertEqual([m["applies_to"] for m in outside["masks"]], ["a.tif", "b.tif"])
        self.assertEqual((inside["interaction"], inside["camera"], inside["camera_source"], inside["owner_notes"]),
                         ([], "Sony a7R IIIA", "name", ""))
        self.assertEqual(self.git_calls, [("show", "origin/develop:horizon_test_bench/corpus/manifest.json")])
        self.assertEqual(self.github.requests, [])
        self.assertFalse(any(argv[0] == "/usr/bin/security" for argv, _ in self.commands))

    def test_one_unreadable_sample_does_not_lose_the_others(self):
        self.sample("p0-good")
        with open(os.path.join(self.sample("p0-bad"), "submission.json"), "w") as f:
            f.write("{")
        self.sample("p0-unsafe", edit=lambda d: d["frames"][0].update(file="../../x"))
        items, _ = self.corpus()
        self.assertEqual(sorted(items), ["p0-bad", "p0-good", "p0-unsafe"])
        self.assertIsNone(items["p0-good"]["error"])
        for sid in ("p0-bad", "p0-unsafe"):
            self.assertIn("submission.json", items[sid]["error"])
            self.assertEqual(items[sid]["frames"], [])

    def test_a_manifest_that_cannot_be_read_is_said_and_the_corpus_still_listed(self):
        self.sample("p0-good")

        def git(*args):
            raise review.ReviewError("git show failed")

        self.landing.git = git
        items, error = self.corpus()
        self.assertIn("git show failed", error)
        self.assertFalse(items["p0-good"]["in_manifest"])

    def test_the_owners_values_survive_every_listing(self):
        self.draft()
        self.sample("p0-in")
        for sid in (DRAFT, "p0-in"):
            code, answer = self.set_catalog(id=sid, camera="Sony a9", notes="one\ntwo")
            self.assertEqual((code, answer["ok"]), (0, True), answer)
        for _ in range(2):
            listed, _error = self.listed()
            samples, _error = self.corpus()
            self.assertEqual((listed[DRAFT]["camera"], listed[DRAFT]["owner_notes"]), ("Sony a9", "one\ntwo"))
            self.assertEqual((samples["p0-in"]["camera"], samples["p0-in"]["camera_source"],
                              samples["p0-in"]["owner_notes"]), ("Sony a9", "owner", "one\ntwo"))

    def test_a_confirmed_camera_becomes_the_owners(self):
        self.sample("p0-in")
        request = {"id": "p0-in", "camera": "Sony a7R IIIA", "notes": ""}
        for extra, source in (({}, "name"), ({"confirm_camera": "yes"}, "name"), ({"confirm_camera": True}, "owner")):
            code, answer = self.set_catalog(**request, **extra)
            self.assertEqual((code, answer["ok"]), (0, True), answer)
            samples, _ = self.corpus()
            self.assertEqual(samples["p0-in"]["camera_source"], source)

    def test_catalog_set_refuses_unknown_ids_and_over_long_or_control_text(self):
        self.draft()
        self.listed()
        before = self.snapshot()
        good = {"id": DRAFT, "camera": "Sony a9", "notes": ""}
        for expected, change in (
                ("neither", {"id": "p0-gone"}), ("neither", {"id": "../incoming"}), ("neither", {"id": None}),
                ("over 100", {"camera": "c" * 101}), ("over 4000", {"notes": "n" * 4001}),
                ("control", {"camera": "a\nb"}), ("control", {"notes": "a\x00b"}), ("control", {"notes": "a\tb"}),
                ("not text", {"camera": 7})):
            code, answer = self.set_catalog(**{**good, **change})
            self.assertEqual((code, answer["ok"]), (1, False), change)
            self.assertIn(expected, answer["message"], change)
        code, answer = self.set_catalog(id=DRAFT, camera="Sony a9")
        self.assertEqual((code, answer["ok"]), (1, False))
        self.assertEqual(self.snapshot(), before)
        code, answer = self.set_catalog(id=DRAFT, camera="c" * 100, notes="n" * 4000)
        self.assertEqual(code, 0, answer)

    def test_rejecting_deletes_the_record(self):
        self.draft()
        self.listed()
        record = os.path.join(self.root, "catalog", f"{DRAFT}.json")
        self.assertTrue(os.path.exists(record))
        code, answer = self.decide(id=DRAFT, decision="reject")
        self.assertEqual(code, 0, answer)
        self.assertFalse(os.path.exists(record))


class Launcher(unittest.TestCase):
    def test_it_only_opens_the_browser_when_a_page_is_already_up(self):
        opened, spawned = [], []
        code = review.open_review(8765, running=lambda port: True, spawn=lambda: spawned.append(1),
                                  opener=opened.append)
        self.assertEqual((code, opened, spawned), (0, ["http://127.0.0.1:8765/"], []))

    def test_it_starts_the_page_then_opens_the_browser(self):
        state = {"up": False}
        opened, spawned = [], []

        def spawn():
            spawned.append(1)
            state["up"] = True

        code = review.open_review(8765, running=lambda port: state["up"], spawn=spawn, opener=opened.append,
                                  sleep=lambda s: None)
        self.assertEqual((code, spawned, opened), (0, [1], ["http://127.0.0.1:8765/"]))

    def test_a_page_that_never_comes_up_is_an_error(self):
        opened = []
        code = review.open_review(8765, running=lambda port: False, spawn=lambda: None, opener=opened.append,
                                  wait=0.0, sleep=lambda s: None)
        self.assertEqual((code, opened), (1, []))

    def test_is_running_wants_our_answer(self):
        self.assertTrue(review.is_running(1, fetch=lambda url: review.HEALTH + "\n"))
        self.assertFalse(review.is_running(1, fetch=lambda url: "something else"))

        def refused(url):
            raise OSError("refused")

        self.assertFalse(review.is_running(1, fetch=refused))


if __name__ == "__main__":
    unittest.main()
