"""drain.py against a fake GitHub, a temporary corpus root and a fake command runner.

No network, Keychain or swift.
"""

import email.message
import fcntl
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import drain  # noqa: E402

# made up for these tests
TOKEN = "not-a-real-token-0123456789"  # mason:allow-secret
SID = "0123456789abcdef"
OTHER = "fedcba9876543210"


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Response(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *unused):
        self.close()


class FakeGitHub:
    """The REST calls the drain makes, as an urllib opener."""

    def __init__(self):
        self.releases = []
        self.assets = {}  # release id -> [asset]
        self.content = {}  # asset id -> bytes
        self.issues = []
        self.comments = {}  # issue number -> [comment]
        self.requests = []
        self.downloads = []
        self.fail = {}  # (method, path regex) -> status
        self._next = 100

    # ------------------------------------------------------------------------------------- set up

    def new_id(self):
        self._next += 1
        return self._next

    def release(self, sid, assets):
        rid = self.new_id()
        self.releases.append({"id": rid, "tag_name": f"incoming-{sid}", "draft": True})
        self.assets[rid] = []
        for name, data in assets:
            aid = self.new_id()
            self.content[aid] = data
            self.assets[rid].append({"id": aid, "name": name, "size": len(data), "state": "uploaded"})
        return rid

    def issue(self, sid, labels=(), state="open"):
        number = len(self.issues) + 1
        self.issues.append({
            "number": number, "state": state,
            "title": f"Horizon submission {sid} (stationary, 2 frames, exact)",
            "labels": [{"name": n} for n in ("horizon-submission",) + tuple(labels)],
        })
        self.comments[number] = []
        return number

    def label(self, number, *names):
        self.issues[number - 1]["labels"] += [{"name": n} for n in names]

    def bodies(self, number=1):
        return [c["body"] for c in self.comments[number]]

    # ------------------------------------------------------------------------------------- opener

    def open(self, request, timeout=None):
        self.requests.append(request)
        method = request.get_method()
        url = request.full_url
        prefix = "https://api.github.com/repos/brianm998/star-horizon-test-data"
        if url == "https://api.github.com/graphql":
            path, query = "/graphql", ""
        else:
            assert url.startswith(prefix), url
            path, _, query = url[len(prefix):].partition("?")
        for (m, pattern), status in self.fail.items():
            if m == method and re.search(pattern, path):
                raise urllib.error.HTTPError(url, status, "no", email.message.Message(), io.BytesIO())
        page = re.search(r"(?:^|&)page=(\d+)", query)

        def listed(items):
            n = int(page.group(1))
            return items[(n - 1) * 100:n * 100]

        def answer(value):
            return Response(json.dumps(value).encode())

        if method == "GET" and path == "/releases":
            # as on GitHub: drafts are not listed here, which is why the drain looks them up by tag
            return answer(listed([r for r in self.releases if not r["draft"]]))
        if method == "POST" and path == "/graphql":
            query_text = json.loads(request.data)["query"]
            if "issues(first" in query_text:
                assert f'labels: ["horizon-submission"]' in query_text
                after = re.search(r'after: "(\d+)"', query_text)
                start = int(after.group(1)) if after else 0
                batch = self.issues[start:start + 100]
                nodes = [{"number": i["number"], "title": i["title"], "state": i["state"].upper(),
                          "labels": {"nodes": i["labels"]}} for i in batch]
                more = start + 100 < len(self.issues)
                return answer({"data": {"repository": {"issues": {
                    "pageInfo": {"hasNextPage": more, "endCursor": str(start + 100)}, "nodes": nodes}}}})
            by_tag = {r["tag_name"]: r for r in self.releases}
            repository = {}
            for alias, tag in re.findall(r'(r\d+): release\(tagName: "([^"]+)"\)', query_text):
                r = by_tag.get(tag)
                repository[alias] = r and {"databaseId": r["id"], "isDraft": r["draft"], "tagName": r["tag_name"]}
            return answer({"data": {"repository": repository}})
        m = re.fullmatch(r"/releases/(\d+)/assets", path)
        if method == "GET" and m:
            return answer(listed(self.assets[int(m.group(1))]))
        m = re.fullmatch(r"/releases/assets/(\d+)", path)
        if method == "GET" and m:
            assert request.get_header("Accept") == "application/octet-stream"
            self.downloads.append(int(m.group(1)))
            return Response(self.content[int(m.group(1))])
        m = re.fullmatch(r"/releases/(\d+)", path)
        if method == "DELETE" and m:
            self.releases = [r for r in self.releases if r["id"] != int(m.group(1))]
            return Response()
        m = re.fullmatch(r"/issues/(\d+)/labels", path)
        if method == "POST" and m:
            issue = self.issues[int(m.group(1)) - 1]
            issue["labels"] += [{"name": n} for n in json.loads(request.data)["labels"]]
            return answer(issue["labels"])
        m = re.fullmatch(r"/issues/(\d+)/comments", path)
        if m:
            number = int(m.group(1))
            if method == "GET":
                return answer(listed(self.comments[number]))
            comment = {"body": json.loads(request.data)["body"], "author_association": "OWNER"}
            self.comments[number].append(comment)
            return answer(comment)
        m = re.fullmatch(r"/issues/(\d+)", path)
        if method == "PATCH" and m:
            self.issues[int(m.group(1)) - 1].update(json.loads(request.data))
            return answer({})
        raise AssertionError(f"unexpected {method} {url}")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.root = os.path.join(self.tmp, "corpus root")
        os.makedirs(os.path.join(self.root, "incoming"))
        self.manifest = os.path.join(self.tmp, "main", "horizon_test_bench", "corpus", "manifest.json")
        os.makedirs(os.path.dirname(self.manifest))
        with open(self.manifest, "w") as f:
            f.write('{"schema": 1, "samples": []}\n')
        self.cache = os.path.join(self.tmp, "cache")
        self.bench = os.path.join(self.tmp, "bench")
        with open(self.bench, "w"):
            pass
        os.chmod(self.bench, 0o755)
        self.github = FakeGitHub()
        self.env = {"STAR_HORIZON_CORPUS": self.root, "STAR_HORIZON_BENCH": self.bench,
                    "MASON_BIN": "/mason", "MASON_BASE_SHA": "0" * 40,
                    "STAR_HORIZON_MANIFEST": self.manifest,
                    "STAR_HORIZON_NOTIFIER": "/notifier"}
        self.commands = []  # (argv, env)
        self.notifications = []
        self.notifier_status = 0
        self.logged = []
        self.broken = {}  # ingest subcommand or program -> (status, stderr)
        self.token = TOKEN
        self.revision = "abc\n"

    def runner(self, argv, cwd=None, env=None):
        self.commands.append((argv, env))
        if argv[0] == "/mason":
            self.assertEqual(argv[1:5], ["run", "--needs", "compile", "--"])
            argv = argv[5:]

        def done(status=0, out="", err=""):
            return subprocess.CompletedProcess(argv, status, out, err)

        if argv[0] == "/usr/bin/security":
            self.assertEqual(argv[1:], ["find-generic-password", "-s", "star-horizon-drain", "-w"])
            return done(out=self.token + "\n") if self.token else done(44, err="not found")
        if argv[0] == "/notifier":
            self.notifications.append(argv)
            return done(self.notifier_status)
        key = argv[2] if len(argv) > 2 and argv[1] == "ingest" else argv[0]
        if key in self.broken:
            status, err = self.broken[key]
            return done(status, err=err)
        if argv[:2] == ["/usr/bin/git", "rev-parse"]:
            if "--git-common-dir" in argv:
                return done(out=os.path.join(self.tmp, "main", ".git") + "\n")
            return done(out=self.revision)
        if argv[0] == "/usr/bin/swift":
            scratch = argv[argv.index("--scratch-path") + 1]
            os.makedirs(os.path.join(scratch, "release"))
            open(os.path.join(scratch, "release", "horizon_test_bench"), "w").close()
            return done()
        if argv[0] == "/bin/bash":
            return done()
        command, sid = argv[2], argv[4] if argv[2] == "review" else argv[3]
        folder = os.path.join(self.root, "incoming", sid)
        if command == "review":
            return done(out=f"{sid}: ok\noverlay: {folder}/review/f0.png\n")
        if command == "accept":
            os.makedirs(os.path.join(self.root, "corpus", "stationary"), exist_ok=True)
            os.rename(folder, os.path.join(self.root, "corpus", "stationary", sid))
            manifest = argv[argv.index("--manifest") + 1]
            with open(manifest) as f:
                document = json.load(f)
            document["samples"].append({"id": sid, "kind": "stationary"})
            with open(manifest, "w") as f:
                json.dump(document, f)
            return done(out=f"accepted {sid}\n")
        shutil.rmtree(folder)
        return done(out=f"rejected {sid}\n")

    def run_drain(self):
        return drain.main(env=self.env, opener=self.github, runner=self.runner, cache_dir=self.cache,
                          log=self.logged.append)

    def ingests(self):
        return [argv for argv, _ in self.commands if argv[1:2] == ["ingest"]]

    # ------------------------------------------------------------------------------------ fixtures

    def submission(self, sid=SID, part=4, edit=None, edit_listing=None, edit_assets=None):
        """A two-frame release split into `part` byte parts; returns {path: bytes}."""
        data = {
            "frames/a.tif": b"first frame, in several parts",
            "frames/b.tif": b"second frame",
            "frames-reduced/a.png": b"reduced",
            "masks/horizon.png": b"mask bytes",
            "auto-masks/horizon.png": b"automatic mask",
            "thumbnail.jpg": b"thumb",
        }
        document = {
            "schema": 1, "id": sid, "notes": "nötes",
            "frames": [{"name": n, "file": f"frames/{n}", "sha256": sha(data[f"frames/{n}"])}
                       for n in ("a.tif", "b.tif")],
            "masks": [{"file": "masks/horizon.png", "sha256": sha(data["masks/horizon.png"])}],
            "auto_mask": [{"file": "auto-masks/horizon.png", "sha256": sha(data["auto-masks/horizon.png"]),
                           "applies_to": "all"}],
        }
        files, assets = [], []
        for index, (path, content) in enumerate(data.items()):
            size = 10**6 if path == "thumbnail.jpg" else part
            parts = [content[i:i + size] for i in range(0, len(content), size)]
            names = ["thumbnail.jpg"] if path == "thumbnail.jpg" else \
                [f"f{index:03}.p{n:04}" for n in range(len(parts))]
            files.append({"index": index, "path": path, "size": len(content), "sha256": sha(content),
                          "parts": len(parts), "assets": names})
            assets += list(zip(names, parts))
        listing = {"protocol": 1, "id": sid, "part_size": part, "files": files}
        if edit:
            edit(document)
        if edit_listing:
            edit_listing(listing)
        self.document = (json.dumps(document, indent=2) + "\n").encode()
        assets = [("submission.json", self.document), ("files.json", json.dumps(listing).encode()),
                  ("stray.bin", b"ignored")] + assets
        if edit_assets:
            assets = edit_assets(assets)
        self.github.release(sid, assets)
        return data

    def folder(self, sid=SID):
        return os.path.join(self.root, "incoming", sid)

    def drained(self, sid=SID):
        os.makedirs(self.folder(sid))

    def incoming(self):
        return sorted(os.listdir(os.path.join(self.root, "incoming")))

    def status(self):
        with open(os.path.join(self.root, "reports", "drain-status.json")) as f:
            return json.load(f)


class Notification(Base):
    def script(self):
        path = os.path.join(self.tmp, "review.py")
        open(path, "w").close()
        self.env["STAR_HORIZON_REVIEW_SCRIPT"] = path
        return path

    def test_a_newly_drained_submission_raises_one_notification_that_starts_the_review(self):
        self.submission()
        self.github.issue(SID)
        script = self.script()
        self.assertEqual(self.run_drain(), 0, self.logged)
        [argv] = self.notifications
        self.assertEqual(argv[0], "/notifier")
        self.assertIn("1 new submission downloaded", argv[argv.index("-message") + 1])
        self.assertEqual(argv[argv.index("-execute") + 1], f"/usr/bin/python3 {script} --open")
        self.assertNotIn(SID, " ".join(argv), "the notification says nothing a submitter wrote")

    def test_a_quiet_pass_says_nothing(self):
        self.submission()
        self.github.issue(SID)
        self.script()
        self.run_drain()
        self.notifications.clear()
        self.run_drain()
        self.assertEqual(self.notifications, [])

    def test_without_review_py_it_is_a_plain_notification(self):
        self.submission()
        self.github.issue(SID)
        self.env["STAR_HORIZON_REVIEW_SCRIPT"] = os.path.join(self.tmp, "nowhere.py")
        self.run_drain()
        self.assertNotIn("-execute", self.notifications[0])

    def test_it_can_be_switched_off_and_a_failure_does_not_fail_the_pass(self):
        self.submission()
        self.github.issue(SID)
        self.env["STAR_HORIZON_NOTIFY"] = "0"
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.notifications, [])
        shutil.rmtree(self.folder())
        self.submission(sid="fedcba9876543210")
        self.github.issue("fedcba9876543210")
        del self.env["STAR_HORIZON_NOTIFY"]
        self.notifier_status = 1
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertTrue(any("notification not shown" in line for line in self.logged))


class DrainReleases(Base):
    def test_complete_multi_part_release_is_drained(self):
        data = self.submission()
        self.github.issue(SID)
        self.assertEqual(self.run_drain(), 0, self.logged)

        for path, content in data.items():
            target = os.path.join(self.folder(), path)
            if path == "thumbnail.jpg":
                self.assertFalse(os.path.exists(target))
                continue
            with open(target, "rb") as f:
                self.assertEqual(sha(f.read()), sha(content), path)
        with open(os.path.join(self.folder(), "submission.json"), "rb") as f:
            self.assertEqual(f.read(), self.document)
        self.assertEqual(sorted(os.listdir(self.folder())),
                         ["auto-masks", "frames", "frames-reduced", "masks", "submission.json"])
        self.assertEqual(self.incoming(), [SID])
        self.assertEqual(self.ingests(),
                         [[self.bench, "ingest", "review", "--only", SID, "--root", self.root]])
        self.assertEqual([c for c in self.commands if c[0][0] != "/notifier"][-1][1]["STAR_USE_GPU_FOR_MERGE"], "0")
        [report] = self.github.bodies()
        self.assertIn(f"{SID}: ok", report)
        self.assertIn("overlay: ", report)
        self.assertEqual(self.github.releases, [])
        self.assertEqual(self.github.issues[0]["state"], "open")

    def test_a_submission_without_an_automatic_mask_is_drained(self):
        self.submission(edit=lambda d: d.update(auto_mask=None))
        self.github.issue(SID)
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.incoming(), [SID])

    def test_a_submission_with_an_interaction_record_is_drained(self):
        def interaction(d):
            entry = {"file": "masks/horizon.png", "sha256": d["masks"][0]["sha256"]}
            first = {"file": "interaction/a-first.tif", "sha256": sha(b"first mask")}
            d.update(schema=2, interaction=[{"frame": "a.tif", "method": "combined-band",
                                             "star_version": "0.12.7", "band": entry, "first_mask": first}])

        def add(listing):
            listing["files"].append({"index": len(listing["files"]), "path": "interaction/a-first.tif",
                                     "size": 10, "sha256": sha(b"first mask"), "parts": 1,
                                     "assets": ["f099.p0000"]})

        self.submission(edit=interaction, edit_listing=add,
                        edit_assets=lambda a: a + [("f099.p0000", b"first mask")])
        self.github.issue(SID)
        self.assertEqual(self.run_drain(), 0, self.logged)
        with open(os.path.join(self.folder(), "interaction", "a-first.tif"), "rb") as f:
            self.assertEqual(f.read(), b"first mask")

    def test_release_without_an_issue_is_left_alone(self):
        self.submission()
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(len(self.github.releases), 1)
        self.assertEqual(self.github.downloads, [])
        self.assertEqual(self.incoming(), [])
        self.assertEqual(self.ingests(), [])

    def test_lists_are_paginated(self):
        for i in range(100):
            self.github.release(f"{i:016x}", [])
            self.github.issue(f"{i:016x}", state="closed")
        self.submission(edit_assets=lambda a: [(f"extra{i}", b"x") for i in range(100)] + a)
        number = self.github.issue(SID)
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.incoming(), [SID])
        self.assertEqual(len(self.github.bodies(number)), 1)

    def assert_refused(self, expected):
        """Two passes: nothing filed, release kept, one comment."""
        number = self.github.issue(SID)
        self.assertEqual(self.run_drain(), 1)
        downloads = len(self.github.downloads)
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.incoming(), [])
        self.assertEqual(len(self.github.releases), 1)
        [comment] = self.github.bodies(number)
        self.assertTrue(comment.startswith("<!-- star-drain:bad:"), comment)
        self.assertIn(expected, comment)
        self.assertEqual(len(self.github.downloads), downloads, "a bad release is not downloaded again")
        self.assertEqual(self.ingests(), [])

    def test_mismatch_with_files_json(self):
        def corrupt(assets):
            return [(n, b"X" * len(d) if n == "f001.p0000" else d) for n, d in assets]
        self.submission(edit_assets=corrupt)
        self.assert_refused("sha256 mismatch for frames/b.tif: files.json")

    def test_mismatch_with_submission_json(self):
        self.submission(edit=lambda d: d["masks"][0].update(sha256="0" * 64))
        self.assert_refused("sha256 mismatch for masks/horizon.png: submission.json")

    def test_mismatch_of_the_thumbnail(self):
        self.submission(edit_assets=lambda a: [(n, b"THUMB" if n == "thumbnail.jpg" else d) for n, d in a])
        self.assert_refused("sha256 mismatch for thumbnail.jpg")

    def test_unsafe_paths(self):
        for path in ("../escape", "frames/../../escape", "frames/.hidden", "review/a", "/etc/passwd",
                     "frames/a/b", "frames\\a", "frames/a\nb", "frames/\ud800", "frames/" + "x" * 201,
                     "frames/B.tif"):
            with self.subTest(path=path):
                self.setUp()
                self.submission(edit_listing=lambda x: x["files"][0].update(path=path))
                self.assert_refused("path")
                self.assertEqual(os.listdir(self.tmp).count("escape"), 0)
                self.assertFalse(os.path.exists(os.path.join(self.root, "escape")))

    def test_bad_metadata(self):
        cases = [
            (dict(edit=lambda d: d.update(id=OTHER)), "another id"),
            (dict(edit_listing=lambda x: x.update(id=OTHER)), "another id"),
            (dict(edit_listing=lambda x: x["files"][0].update(size=3_000_000_000)), "size of"),
            (dict(edit_listing=lambda x: x["files"][0].update(size=1)), "bytes, not 1"),
            (dict(edit_listing=lambda x: x["files"][0]["assets"].append("gone")), "lacks asset"),
            (dict(edit=lambda d: d["frames"][0].update(file="frames/none")), "was not uploaded"),
            (dict(edit=lambda d: d["frames"][0].pop("sha256")), "lacks its file or sha256"),
            (dict(edit=lambda d: d.update(schema=3)), "not schema 1 or 2"),
            (dict(edit=lambda d: d.update(schema=2)), "neither null nor a non-empty list"),
            (dict(edit=lambda d: d.update(schema=2, interaction=[])), "neither null nor a non-empty list"),
            (dict(edit=lambda d: d.update(schema=2, interaction=[{"frame": "a.tif"}])),
             "lacks its band or first_mask"),
            (dict(edit=lambda d: d.update(schema=2, interaction=[{"band": None, "first_mask": None}])),
             "lacks its file or sha256"),
            (dict(edit_assets=lambda a: a[1:]), "no submission.json"),
            (dict(edit=lambda d: d.update(auto_mask=d["auto_mask"][0])), "neither null nor a list"),
            (dict(edit=lambda d: d["auto_mask"][0].update(sha256="0" * 64)),
             "sha256 mismatch for auto-masks/horizon.png"),
        ]
        for edits, expected in cases:
            with self.subTest(expected=expected):
                self.setUp()
                self.submission(**edits)
                self.assert_refused(expected)

    def test_a_download_never_passes_the_declared_size(self):
        self.submission()
        self.github.issue(SID)
        asset = next(a for a in self.github.assets[self.github.releases[0]["id"]] if a["name"] == "f000.p0000")
        self.github.content[asset["id"]] = b"much longer than four bytes"
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(self.incoming(), [])
        self.assertIn("longer than", self.github.bodies()[0])

    def test_a_network_failure_is_retried_and_commented_once(self):
        self.submission()
        self.github.issue(SID)
        self.github.fail[("GET", r"/releases/assets/")] = 502
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.incoming(), [])
        [comment] = self.github.bodies()
        self.assertTrue(comment.startswith("<!-- star-drain:error:"))
        self.github.fail.clear()
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.incoming(), [SID])
        self.assertEqual(self.github.releases, [])

    def test_changing_tool_output_is_still_commented_once(self):
        self.submission()
        self.github.issue(SID)
        self.broken["review"] = (1, "failed in /tmp/worktree-1")
        self.assertEqual(self.run_drain(), 1)
        self.broken["review"] = (1, "failed in /tmp/worktree-2")
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(len(self.github.bodies()), 1)
        self.broken["review"] = (2, "another exit status")
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(len(self.github.bodies()), 2)

    def test_a_failed_review_keeps_the_release_and_the_verified_folder(self):
        self.submission()
        self.github.issue(SID)
        self.broken["review"] = (1, "boom ``` @someone")
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(len(self.github.releases), 1)
        self.assertEqual(self.incoming(), [SID])
        self.assertIn("````text\n", self.github.bodies()[0])
        self.broken.clear()
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.github.releases, [])

    def test_an_existing_folder_is_never_overwritten(self):
        self.submission()
        self.github.issue(SID)
        self.drained()
        mine = os.path.join(self.folder(), "submission.json")
        with open(mine, "w") as f:
            f.write("mine")
        self.assertEqual(self.run_drain(), 1)
        with open(mine) as f:
            self.assertEqual(f.read(), "mine")
        self.assertEqual(self.incoming(), [SID])
        self.assertEqual(len(self.github.releases), 1)
        self.assertIn("differs from the release", self.github.bodies()[0])

    def test_a_release_already_in_the_corpus_is_only_deleted(self):
        self.submission()
        self.github.issue(SID, state="closed")
        os.makedirs(os.path.join(self.root, "corpus", "moving", SID))
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.github.releases, [])
        self.assertEqual(self.github.downloads, [])

    def test_a_repeated_failure_is_in_the_status_file_on_every_pass(self):
        self.submission()
        self.github.issue(SID)
        self.broken["review"] = (1, "boom")
        for code in (1, 0, 0):
            self.assertEqual(self.run_drain(), code, self.logged)
            status = self.status()
            self.assertEqual((status["schema"], status["ok"], status["drained"]), (1, False, []))
            self.assertRegex(status["finished_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
            [error] = status["errors"]
            self.assertEqual((error["id"], error["what"]), (SID, f"download and check `{SID}`"))
            self.assertEqual(error["message"], "ingest review failed with exit status 1:")
        self.assertEqual(len(self.github.bodies()), 1)
        self.broken.clear()
        self.assertEqual(self.run_drain(), 0, self.logged)
        status = self.status()
        self.assertEqual((status["ok"], status["drained"], status["errors"]), (True, [SID], []))
        self.assertEqual(os.listdir(os.path.join(self.root, "reports")), ["drain-status.json"])

    def test_a_status_file_that_cannot_be_written_does_not_fail_the_pass(self):
        with open(os.path.join(self.root, "reports"), "w"):
            pass
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertTrue(any("could not write drain-status.json" in line for line in self.logged))

    def test_one_failure_does_not_stop_the_others(self):
        self.submission(edit=lambda d: d.update(id="x"))
        self.submission(OTHER)
        self.github.issue(SID)
        self.github.issue(OTHER)
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(self.incoming(), [OTHER])

    def test_someone_elses_marker_does_not_silence_the_drain(self):
        self.submission()
        self.github.issue(SID)
        self.github.comments[1].append({"body": "<!-- star-drain:bad:0 -->", "author_association": "NONE"})
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.incoming(), [SID])


class Accept(Base):
    def test_accept_arguments(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:approximate", "tag:trees", "tag:aurora"))
        self.env.pop("STAR_HORIZON_MANIFEST")
        self.assertEqual(self.run_drain(), 0, self.logged)
        # the manifest of the main checkout, not of the checkout the schedule runs in
        self.assertFalse(self.manifest.startswith(drain.REPO_DIR + os.sep))
        self.assertEqual(self.ingests(), [[
            self.bench, "ingest", "accept", SID, "--precision", "approximate", "--tags", "aurora,trees",
            "--manifest", self.manifest, "--root", self.root]])
        self.assertEqual(self.github.issues[0]["state"], "closed")
        self.assertIn("Commit the manifest", self.github.bodies()[0])

    def test_accept_without_tags(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:exact"))
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertNotIn("--tags", self.ingests()[0])
        self.assertNotIn("--force", self.ingests()[0])

    def decision(self):
        path = drain.decision_path(self.root, SID)
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            json.dump({"frames": [{"applies_to": "a.tif", "precision": "exact", "tags": []}]}, f)
        return path

    def test_a_decision_file_is_passed_to_ingest_and_removed_once_accepted(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:exact"))
        path = self.decision()
        self.assertEqual(self.run_drain(), 0, self.logged)
        [argv] = self.ingests()
        self.assertEqual(argv[argv.index("--mask-details") + 1], path)
        self.assertFalse(os.path.exists(path))

    def test_without_a_decision_file_labels_alone_accept(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:exact"))
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertNotIn("--mask-details", self.ingests()[0])
        self.assertTrue(os.path.isdir(os.path.join(self.root, "corpus", "stationary", SID)))

    def test_a_failed_accept_keeps_the_decision_file(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:exact"))
        path = self.decision()
        self.broken["accept"] = (1, "hard check failure")
        self.assertEqual(self.run_drain(), 1)
        self.assertTrue(os.path.exists(path))

    def test_rejecting_removes_the_decision_file(self):
        self.drained()
        self.github.issue(SID, ("rejected",))
        path = self.decision()
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertFalse(os.path.exists(path))

    def test_drain_and_accept_in_one_pass(self):
        self.submission()
        self.github.issue(SID, ("accepted", "precision:exact"))
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual([c[2] for c in self.ingests()], ["review", "accept"])
        self.assertEqual(self.github.releases, [])

    def test_precision_missing_or_doubled_asks_once(self):
        for extra in ((), ("precision:exact", "precision:approximate")):
            with self.subTest(extra=extra):
                self.setUp()
                self.drained()
                self.github.issue(SID, ("accepted",) + extra)
                self.assertEqual(self.run_drain(), 0)
                self.assertEqual(self.run_drain(), 0)
                self.assertEqual(self.ingests(), [])
                [comment] = self.github.bodies()
                self.assertIn("precision:exact", comment)
                self.assertEqual(self.github.issues[0]["state"], "open")
                self.assertEqual(self.incoming(), [SID])

    def test_not_drained_is_left(self):
        self.github.issue(SID, ("accepted", "precision:exact"))
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual((self.ingests(), self.github.bodies()), ([], []))
        self.assertEqual(self.github.issues[0]["state"], "open")

    def test_already_in_the_corpus_is_closed(self):
        os.makedirs(os.path.join(self.root, "corpus", "stationary", SID))
        self.github.issue(SID, ("accepted",))
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.ingests(), [])
        self.assertEqual(self.github.issues[0]["state"], "closed")

    def test_a_failed_accept_is_commented_once_and_left_open(self):
        self.drained()
        self.github.issue(SID, ("accepted", "precision:exact"))
        self.broken["accept"] = (1, "hard check failure")
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(self.run_drain(), 0)
        [comment] = self.github.bodies()
        self.assertIn("hard check failure", comment)
        self.assertEqual(self.github.issues[0]["state"], "open")


class Catalogue(Base):
    def named(self, name="10_17_2026-a7riiia-1"):
        self.submission(edit=lambda d: d.update(sequence={"name": name, "kind": "stationary"}))
        return self.github.issue(SID)

    def record(self):
        with open(os.path.join(self.root, "catalog", f"{SID}.json")) as f:
            return json.load(f)

    def test_a_drained_upload_keeps_its_camera_after_it_is_accepted_and_renamed(self):
        number = self.named()
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual((self.record()["camera"], self.record()["camera_source"]), ("Sony a7R IIIA", "name"))
        # as `ingest accept` does for a user upload
        path = os.path.join(self.folder(), "submission.json")
        with open(path) as f:
            document = json.load(f)
        document["sequence"]["name"] = "upload-052357c95241"
        with open(path, "w") as f:
            json.dump(document, f)
        self.github.label(number, "precision:exact", "accepted")
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertTrue(os.path.isdir(os.path.join(self.root, "corpus", "stationary", SID)))
        self.assertEqual(self.record()["camera"], "Sony a7R IIIA")

    def test_an_upload_drained_before_the_catalogue_gets_its_record_before_it_is_accepted(self):
        self.drained()
        with open(os.path.join(self.folder(), "submission.json"), "w") as f:
            json.dump({"sequence": {"name": "03_01_2025-a9-1"}}, f)
        self.github.issue(SID, ["precision:exact", "accepted"])
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.record()["camera"], "Sony a9")

    def test_a_record_that_cannot_be_written_does_not_fail_the_pass(self):
        with open(os.path.join(self.root, "catalog"), "w"):
            pass
        self.named()
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertTrue(any("catalogue record" in line for line in self.logged), self.logged)

    def test_a_rejected_submission_loses_its_record(self):
        number = self.named()
        self.run_drain()
        self.github.label(number, "rejected")
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertFalse(os.path.exists(os.path.join(self.root, "catalog", f"{SID}.json")))


class Reject(Base):
    def test_rejected_deletes_the_folder_and_closes(self):
        self.drained()
        self.github.issue(SID, ("rejected",))
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.ingests(), [[
            self.bench, "ingest", "reject", SID, "--reason", "rejected label on issue #1",
            "--root", self.root]])
        self.assertEqual(self.incoming(), [])
        self.assertEqual(self.github.issues[0]["state"], "closed")
        self.assertEqual(len(self.github.bodies()), 1)

    def test_rejected_before_it_was_drained(self):
        self.submission()
        self.github.issue(SID, ("rejected",))
        self.assertEqual(self.run_drain(), 0, self.logged)
        self.assertEqual(self.github.downloads, [])
        self.assertEqual(self.github.releases, [])
        self.assertEqual(self.incoming(), [])
        self.assertEqual(self.ingests(), [])
        self.assertEqual(self.github.issues[0]["state"], "closed")

    def test_a_failed_reject_keeps_everything(self):
        self.submission()
        self.drained()
        self.github.issue(SID, ("rejected",))
        self.broken["reject"] = (1, "read only")
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(len(self.github.releases), 1)
        self.assertEqual(self.github.downloads, [])
        self.assertEqual(self.github.issues[0]["state"], "open")

    def test_both_labels_do_nothing(self):
        self.drained()
        self.github.issue(SID, ("rejected", "accepted", "precision:exact"))
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.ingests(), [])
        self.assertEqual(len(self.github.bodies()), 1)
        self.assertEqual(self.incoming(), [SID])
        self.assertEqual(self.github.issues[0]["state"], "open")


class Secrets(Base):
    def test_the_authorization_header_is_not_redirected(self):
        self.submission()
        self.github.issue(SID)
        self.assertEqual(self.run_drain(), 0)
        for request in self.github.requests:
            self.assertEqual(request.unredirected_hdrs["Authorization"], f"Bearer {TOKEN}")
            self.assertNotIn("Authorization", request.headers)
        download = next(r for r in self.github.requests if "/releases/assets/" in r.full_url)
        followed = urllib.request.HTTPRedirectHandler().redirect_request(
            download, None, 302, "Found", {}, "https://objects.example.com/signed")
        self.assertFalse(followed.has_header("Authorization"))

    def test_the_token_appears_nowhere(self):
        self.submission()
        self.github.issue(SID)
        self.broken["review"] = (1, f"leaked {TOKEN}")
        self.run_drain()
        self.assertNotIn(TOKEN, "".join(self.github.bodies() + self.logged))
        self.assertIn("[token]", self.github.bodies()[0])
        for argv, env in self.commands:
            self.assertNotIn(TOKEN, " ".join(argv) + json.dumps(env))

    def test_the_status_file_never_holds_the_token(self):
        self.submission()
        self.github.issue(SID)
        # past the message's limit too, so a cut cannot leave half a token behind
        for padding in (0, drain.MAX_STATUS_MESSAGE - 40):
            def leak(argv, cwd=None, env=None):
                if argv[1:2] == ["ingest"]:
                    raise OSError("x" * padding + f" leaked {TOKEN}")
                return self.runner(argv, cwd=cwd, env=env)

            drain.main(env=self.env, opener=self.github, runner=leak, cache_dir=self.cache,
                       log=self.logged.append)
            with open(os.path.join(self.root, "reports", "drain-status.json")) as f:
                written = f.read()
            self.assertNotIn(TOKEN[:8], written)
            self.assertLessEqual(len(self.status()["errors"][0]["message"]), drain.MAX_STATUS_MESSAGE)

    def test_an_api_failure_is_reported_without_the_token(self):
        self.github.issue(SID)
        self.github.fail[("POST", r"^/graphql$")] = 401
        self.assertEqual(self.run_drain(), 1)
        self.assertIn("401", self.logged[-1])
        self.assertNotIn(TOKEN, "".join(self.logged))

    def test_no_or_unusable_token(self):
        for token in ("", "two\nlines"):
            self.token = token
            self.assertEqual(self.run_drain(), 1)
            self.assertIn("Keychain", self.logged[-1])
            self.assertNotIn("lines", self.logged[-1])
        self.assertEqual(self.github.requests, [])


class Discovery(Base):
    def test_more_than_a_page_of_issues_and_a_draft_the_list_does_not_show(self):
        for i in range(130):
            self.github.issue(f"{i:016x}", state="closed")
        last = f"{130:016x}"
        self.github.issue(last)
        self.github.release(last, [])
        client = drain.GitHub(TOKEN, drain.DEFAULT_REPO, opener=self.github)
        self.assertEqual(len(client.issues()), 131)
        self.assertEqual(client.issues()[-1]["state"], "open")
        self.assertEqual([r["tag_name"] for r in client.draft_releases([last, SID])], [f"incoming-{last}"])
        # GET /releases lists no draft (GitHub, 2026-12-02), so nothing but the tag lookup finds one
        self.assertEqual(client._all("/releases"), [])


class Setup(Base):
    def test_missing_root_fails(self):
        self.env["STAR_HORIZON_CORPUS"] = os.path.join(self.tmp, "nowhere")
        self.assertEqual(self.run_drain(), 1)
        self.assertIn("nowhere", self.logged[-1])
        self.assertEqual(self.github.requests, [])
        self.assertFalse(os.path.exists(self.env["STAR_HORIZON_CORPUS"]))

    def test_missing_manifest_fails(self):
        os.remove(self.manifest)
        self.assertEqual(self.run_drain(), 1)
        self.assertEqual(self.github.requests, [])
        [error] = self.status()["errors"]
        self.assertEqual(error["id"], "")
        self.assertIn("manifest not found", error["message"])

    def test_a_pass_that_stops_early_writes_the_status(self):
        self.token = ""
        self.assertEqual(self.run_drain(), 1)
        self.assertFalse(self.status()["ok"])
        self.assertIn("Keychain", self.status()["errors"][0]["message"])
        self.token = TOKEN
        self.github.fail[("POST", r"^/graphql$")] = 401
        self.assertEqual(self.run_drain(), 1)
        [error] = self.status()["errors"]
        self.assertEqual(error["id"], "")
        self.assertIn("401", error["message"])

    def test_a_named_bench_that_cannot_run_is_built_instead(self):
        plain = os.path.join(self.tmp, "not executable")
        with open(plain, "w"):
            pass
        for named in (os.path.join(self.tmp, "gone"), plain, self.tmp):
            with self.subTest(named=named):
                shutil.rmtree(self.cache, ignore_errors=True)
                self.env["STAR_HORIZON_BENCH"] = named
                sid = f"{len(self.github.issues):016x}"
                self.submission(sid)
                self.github.issue(sid)
                self.commands.clear()
                self.assertEqual(self.run_drain(), 0, self.logged)
                self.assertTrue(any(c[0] == "/usr/bin/swift" for c, _ in self.commands))
                self.assertEqual(self.ingests()[0][:3],
                                 [os.path.join(self.cache, "build", "release", "horizon_test_bench"),
                                  "ingest", "review"])
                self.assertEqual(self.status()["drained"], [sid])

    def test_outside_a_schedule_the_build_is_queued_through_mason(self):
        del self.env["STAR_HORIZON_BENCH"]

        def build():
            shutil.rmtree(self.cache, ignore_errors=True)
            self.commands.clear()
            drain.Bench(self.env, self.runner, self.cache, self.logged.append).path()
            [argv] = [c for c, _ in self.commands if "/usr/bin/swift" in c]
            return argv

        self.assertEqual(build()[0], "/usr/bin/swift")
        del self.env["MASON_BASE_SHA"]
        self.assertEqual(build()[:6], ["/mason", "run", "--needs", "compile", "--", "/usr/bin/swift"])
        del self.env["MASON_BIN"]
        self.commands.clear()
        shutil.rmtree(self.cache)
        queued = []

        def record(argv, cwd=None, env=None):
            if "/usr/bin/swift" not in argv:
                return self.runner(argv, cwd=cwd, env=env)
            queued.append(argv)
            return subprocess.CompletedProcess(argv, 0, "", "")

        drain.Bench(self.env, record, self.cache, self.logged.append).path()
        self.assertEqual(queued[0][0], os.path.expanduser("~/.config/mason/bin/mason"))

    def test_a_second_drain_does_nothing(self):
        os.makedirs(self.cache)
        with open(os.path.join(self.cache, "lock"), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertEqual(self.run_drain(), 0)
        self.assertEqual(self.github.requests, [])
        self.assertFalse(os.path.exists(os.path.join(self.root, "reports")))

    def test_wait_lets_a_decision_through_once_the_other_pass_is_done(self):
        os.makedirs(self.cache)
        self.drained()
        self.github.issue(SID, ("rejected",))
        with open(os.path.join(self.cache, "lock"), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            release = threading.Timer(0.3, lambda: fcntl.flock(lock, fcntl.LOCK_UN))
            release.start()
            self.addCleanup(release.cancel)
            code = drain.main(env=self.env, opener=self.github, runner=self.runner, cache_dir=self.cache,
                              log=self.logged.append, argv=["--wait", "20"])
        self.assertEqual(code, 0, self.logged)
        self.assertFalse(os.path.exists(self.folder()))
        self.assertEqual(self.github.issues[0]["state"], "closed")

    def test_wait_gives_up_when_the_lock_stays_held(self):
        os.makedirs(self.cache)
        with open(os.path.join(self.cache, "lock"), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            code = drain.main(env=self.env, opener=self.github, runner=self.runner, cache_dir=self.cache,
                              log=self.logged.append, argv=["--wait", "0.2"])
        self.assertEqual(code, 0)
        self.assertEqual(self.github.requests, [])
        self.assertIn("another drain is running", self.logged[-1])

    def test_nothing_to_do_builds_nothing(self):
        del self.env["STAR_HORIZON_BENCH"]
        self.assertEqual(self.run_drain(), 0)
        self.assertEqual([c for c, _ in self.commands if c[0] != "/usr/bin/security"], [])

    def test_the_bench_is_built_once_per_source_revision(self):
        del self.env["STAR_HORIZON_BENCH"]

        def pass_with_work():
            sid = f"{len(self.github.issues):016x}"
            self.drained(sid)
            self.github.issue(sid, ("rejected",))
            self.commands.clear()
            self.assertEqual(self.run_drain(), 0, self.logged)
            return [c for c, _ in self.commands if c[0] in ("/usr/bin/swift", "/bin/bash")]

        link, build = pass_with_work()
        self.assertEqual(link, ["/bin/bash", ".mason/scripts/link-artifacts.sh"])
        self.assertEqual(build[:4], ["/usr/bin/swift", "build", "-c", "release"])
        self.assertIn(os.path.join(self.cache, "build"), build)
        self.assertEqual(self.ingests()[0][0],
                         os.path.join(self.cache, "build", "release", "horizon_test_bench"))
        self.assertEqual(pass_with_work(), [])
        self.revision = "def\n"
        self.assertEqual(len(pass_with_work()), 2)


if __name__ == "__main__":
    unittest.main()
