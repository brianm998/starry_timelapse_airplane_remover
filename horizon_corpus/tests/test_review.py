# SPDX-License-Identifier: GPL-3.0-or-later
"""review.py: the local review page and what Accept and Reject do. No network, Keychain or swift."""

import http.client
import http.server
import json
import os
import re
import sys
import threading
import unittest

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
