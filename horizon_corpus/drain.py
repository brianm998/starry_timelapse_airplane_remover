#!/usr/bin/env python3
"""Drain horizon submissions from GitHub to the corpus on the NAS (README.md in this folder).

One pass, run hourly on the owner's Mac. In order: issues labelled `rejected` are rejected; every complete
draft release `incoming-<id>` is downloaded to `incoming/<id>/`, verified, checked, reported on its issue and
deleted; issues labelled `accepted` are ingested.

Everything a submitter sent is untrusted (relay/PROTOCOL.md): names, sizes and hashes are checked here.
The GitHub token comes from the Keychain, is sent only to the API host, and is never printed.

Standard library only; runs with macOS's /usr/bin/python3 (3.9).
"""

from __future__ import annotations

import argparse
import contextlib
import datetime
import fcntl
import hashlib
import http.client
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
import urllib.error
import urllib.request

import catalog

API = "https://api.github.com"
DEFAULT_ROOT = "/mammoth/star_horizon_test_data"
DEFAULT_REPO = "brianm998/star-horizon-test-data"
KEYCHAIN_SERVICE = "star-horizon-drain"
LABEL = "horizon-submission"
NOTIFIER = "/usr/local/bin/terminal-notifier"
REPO_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE_DIR = os.path.expanduser("~/Library/Caches/star-horizon-drain")
#: The packages the bench is built from: a change to one of them rebuilds it.
BENCH_SOURCES = ("horizon_test_bench", "StarCore", "StarCpp", "logging")
#: Only markers in comments by these count, so nobody else can silence the drain.
TRUSTED = ("OWNER", "MEMBER", "COLLABORATOR")
PRECISIONS = ("exact", "approximate")

# relay/PROTOCOL.md, "Limits"
THUMBNAIL = "thumbnail.jpg"
FOLDERS = ("frames", "frames-reduced", "masks", "auto-masks", "interaction")
SCHEMAS = (1, 2)
MAX_FILE_BYTES = 2_000_000_000
MAX_SUBMISSION_BYTES = 20_000_000_000
MAX_FILES = 998
MAX_THUMBNAIL_BYTES = 1_000_000
MAX_METADATA_BYTES = 8 * 1024 * 1024  # submission.json and files.json
MAX_COMMENT_TEXT = 30_000
CHUNK = 1 << 20
MAX_STATUS_MESSAGE = 300

TITLE = re.compile(r"^Horizon submission ([0-9a-f]{16}) ")
TAG = re.compile(r"^incoming-([0-9a-f]{16})$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")


class DrainError(Exception):
    """Something that may work next time: the network, the NAS or a tool."""


class ContentError(DrainError):
    """The submission itself is bad: downloading it again cannot help."""


# ---------------------------------------------------------------------------------------------- GitHub


class GitHub:
    def __init__(self, token, repo, opener=None):
        self._token = token
        self._repo = repo
        self._base = f"{API}/repos/{repo}"
        self._opener = opener or urllib.request.build_opener()

    def _open(self, method, path, body=None, accept="application/vnd.github+json"):
        data = None if body is None else json.dumps(body).encode()
        url = path if path.startswith("https://") else self._base + path
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Accept", accept)
        request.add_header("User-Agent", "horizon-drain")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        # unredirected: an asset download redirects to another host, which must not see the token
        request.add_unredirected_header("Authorization", f"Bearer {self._token}")
        try:
            return self._opener.open(request, timeout=120)
        except urllib.error.HTTPError as e:
            e.close()
            raise DrainError(f"GitHub answered {e.code} to {method} {path}") from None
        except (OSError, http.client.HTTPException) as e:
            raise DrainError(f"{method} {path} failed: {e}") from None

    def _json(self, method, path, body=None):
        with self._open(method, path, body) as response:
            try:
                return json.loads(response.read())
            except (OSError, http.client.HTTPException, ValueError) as e:
                raise DrainError(f"bad answer to {method} {path}: {e}") from None

    def _all(self, path):
        join = "&" if "?" in path else "?"
        out, page = [], 1
        while True:
            batch = self._json("GET", f"{path}{join}per_page=100&page={page}")
            out += batch
            if len(batch) < 100:
                return out
            page += 1

    def draft_releases(self, sids):
        """The draft release `incoming-<sid>` of each id that has one, as {id, tag_name, draft}.

        GET /releases does not list drafts in this repository, even for its owner (found on the first real
        submission, 2026-12-02), so each is looked up by its tag with GraphQL; its id then works with the REST calls.
        `sids` are 16 hex digits (TITLE), so they are safe in a query.
        """
        owner, _, name = self._repo.partition("/")
        found = []
        sids = list(sids)
        for start in range(0, len(sids), 50):
            chunk = sids[start:start + 50]
            fields = " ".join(f'r{i}: release(tagName: "incoming-{sid}") {{ databaseId isDraft tagName }}'
                              for i, sid in enumerate(chunk))
            query = f"query {{ repository(owner: {json.dumps(owner)}, name: {json.dumps(name)}) {{ {fields} }} }}"
            repository = self._graphql(query).get("repository")
            if not isinstance(repository, dict):
                raise DrainError("GitHub's GraphQL lookup of the draft releases failed")
            for i in range(len(chunk)):
                release = repository.get(f"r{i}")
                if release and release.get("databaseId") is not None:
                    found.append({"id": release["databaseId"], "tag_name": release.get("tagName"),
                                  "draft": bool(release.get("isDraft"))})
        return found

    def assets(self, release_id):
        return self._all(f"/releases/{release_id}/assets")

    def _graphql(self, query):
        answer = self._json("POST", f"{API}/graphql", {"query": query})
        data = (answer or {}).get("data") if isinstance(answer, dict) else None
        if not isinstance(data, dict) or answer.get("errors"):
            raise DrainError("GitHub's GraphQL query failed")
        return data

    def issues(self):
        """The issues labelled `horizon-submission`, in the REST shape (number, state, title, labels).

        GET /issues omitted a new issue for at least 13 minutes (found on the first real submission, 2026-12-02,
        when #3 existed and was listed by GraphQL but not by REST), so the list comes from GraphQL.
        """
        owner, _, name = self._repo.partition("/")
        out, cursor = [], None
        while True:
            after = f", after: {json.dumps(cursor)}" if cursor else ""
            data = self._graphql(
                f"query {{ repository(owner: {json.dumps(owner)}, name: {json.dumps(name)}) {{ "
                f"issues(first: 100, labels: [{json.dumps(LABEL)}], states: [OPEN, CLOSED]{after}) {{ "
                f"pageInfo {{ hasNextPage endCursor }} "
                f"nodes {{ number title state labels(first: 50) {{ nodes {{ name }} }} }} }} }} }}")
            issues = ((data.get("repository") or {}).get("issues")) or {}
            for node in issues.get("nodes") or []:
                out.append({"number": node["number"], "title": node.get("title") or "",
                            "state": str(node.get("state") or "").lower(),
                            "labels": [{"name": n["name"]} for n in (node.get("labels") or {}).get("nodes") or []]})
            page = issues.get("pageInfo") or {}
            if not page.get("hasNextPage") or not page.get("endCursor"):
                return out
            cursor = page["endCursor"]

    def comments(self, number):
        return self._all(f"/issues/{number}/comments")

    def comment(self, number, body):
        self._json("POST", f"/issues/{number}/comments", {"body": body})

    def add_labels(self, number, labels):
        self._json("POST", f"/issues/{number}/labels", {"labels": list(labels)})

    def close(self, number):
        self._json("PATCH", f"/issues/{number}", {"state": "closed"})

    def delete_release(self, release_id):
        self._open("DELETE", f"/releases/{release_id}").close()

    def download(self, asset_id, out, limit):
        """Appends an asset to `out`, never writing more than `limit` bytes; returns the count."""
        path = f"/releases/assets/{asset_id}"
        written = 0
        with self._open("GET", path, accept="application/octet-stream") as response:
            while True:
                try:
                    chunk = response.read(CHUNK)
                except (OSError, http.client.HTTPException) as e:
                    raise DrainError(f"download of asset {asset_id} broke off: {e}") from None
                if not chunk:
                    return written
                written += len(chunk)
                if written > limit:
                    raise DrainError(f"asset {asset_id} is longer than the {limit} bytes expected")
                out.write(chunk)


# ---------------------------------------------------------------------------------------------- files


def safe_path(path):
    """`thumbnail.jpg`, or one plain name inside one of the submission's folders."""
    if path == THUMBNAIL:
        return True
    if not isinstance(path, str):
        return False
    folder, slash, name = path.partition("/")
    if not slash or folder not in FOLDERS or not 0 < len(name) <= 200 or name.startswith("."):
        return False
    return not any(c in "/\\" or unicodedata.category(c) in ("Cc", "Cs") for c in name)


def is_count(value, low, high):
    return type(value) is int and low <= value <= high


def parse_metadata(data, name, release_id_text):
    try:
        document = json.loads(data.decode("utf-8"))
    except (ValueError, RecursionError) as e:
        raise ContentError(f"{name} is not JSON: {e}") from None
    if not isinstance(document, dict):
        raise ContentError(f"{name} is not a JSON object")
    if document.get("id") != release_id_text:
        raise ContentError(f"{name} has another id than the release")
    return document


def check_listing(listing):
    """The files of `files.json`, validated."""
    files = listing.get("files")
    if listing.get("protocol") != 1 or not isinstance(files, list) or not 0 < len(files) <= MAX_FILES:
        raise ContentError("files.json is not a protocol 1 file list")
    seen, total = set(), 0
    for f in files:
        if not isinstance(f, dict) or not safe_path(f.get("path")):
            shown = f.get("path") if isinstance(f, dict) else f
            raise ContentError(f"unsafe or unknown path: {json.dumps(shown)[:200]}")
        path = f["path"]
        key = unicodedata.normalize("NFC", path).casefold()
        if key in seen:
            raise ContentError(f"duplicate path: {path}")
        seen.add(key)
        limit = MAX_THUMBNAIL_BYTES if path == THUMBNAIL else MAX_FILE_BYTES
        if not is_count(f.get("size"), 1, limit):
            raise ContentError(f"size of {path} is missing or over {limit} bytes")
        total += f["size"]
        if not isinstance(f.get("sha256"), str) or not SHA256.match(f["sha256"]):
            raise ContentError(f"sha256 of {path} is not 64 lowercase hex digits")
        names = f.get("assets")
        if not isinstance(names, list) or not names or not all(isinstance(n, str) for n in names):
            raise ContentError(f"{path} lists no assets")
    if total > MAX_SUBMISSION_BYTES:
        raise ContentError(f"submission is over {MAX_SUBMISSION_BYTES} bytes")
    if sum(len(f["assets"]) for f in files) > MAX_FILES:
        raise ContentError(f"files.json lists over {MAX_FILES} assets")
    return files


def interaction_files(submission):
    """The file entries of schema 2's interaction records."""
    if submission.get("schema") == 1:
        return []
    records = submission.get("interaction", False)
    if records is None:
        return []
    if not isinstance(records, list) or not records:
        raise ContentError("interaction in submission.json is neither null nor a non-empty list")
    out = []
    for record in records:
        if not isinstance(record, dict) or "band" not in record or "first_mask" not in record:
            raise ContentError("an interaction record in submission.json lacks its band or first_mask")
        if record["band"] is not None:
            out.append(record["band"])
        out.append(record["first_mask"])
    return out


def references(submission):
    """(file, sha256) of every frame, mask, automatic mask and interaction file submission.json names."""
    frames, masks = submission.get("frames"), submission.get("masks")
    if submission.get("schema") not in SCHEMAS or not isinstance(frames, list) or not isinstance(masks, list) \
            or not frames or not masks:
        raise ContentError("submission.json is not schema 1 or 2 with frames and masks")
    auto = submission.get("auto_mask")
    if auto is not None and not isinstance(auto, list):
        raise ContentError("auto_mask in submission.json is neither null nor a list")
    out = []
    for entry in frames + masks + (auto or []) + interaction_files(submission):
        if not isinstance(entry, dict) or not isinstance(entry.get("file"), str) \
                or not isinstance(entry.get("sha256"), str):
            raise ContentError("a frame, mask or interaction file in submission.json lacks its file or sha256")
        out.append((entry["file"], entry["sha256"].lower()))
    return out


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(CHUNK), b""):
            digest.update(chunk)
    return digest.hexdigest()


def check_hashes(submission_refs, files, actual):
    """`actual` maps path to the sha256 of the bytes on disk."""
    for f in files:
        if actual[f["path"]] != f["sha256"]:
            raise ContentError(f"sha256 mismatch for {f['path']}: files.json says {f['sha256']}, "
                               f"the file is {actual[f['path']]}")
    for path, sha in submission_refs:
        if path == THUMBNAIL or path not in actual:
            raise ContentError(f"submission.json names {path!r}, which was not uploaded")
        if actual[path] != sha:
            raise ContentError(f"sha256 mismatch for {path}: submission.json says {sha[:80]!r}, "
                               f"the file is {actual[path]}")


def remove_tree(path):
    if os.path.islink(path) or os.path.isfile(path):
        os.remove(path)
    elif os.path.isdir(path):
        shutil.rmtree(path)


def real_dir(path):
    return os.path.isdir(path) and not os.path.islink(path)


def decision_path(root, sid):
    """Where review.py leaves a submission's per-frame decision for `ingest accept --mask-details`."""
    return os.path.join(root, "reports", "decisions", f"{sid}.json")


def remove_decision(root, sid):
    try:
        os.remove(decision_path(root, sid))
    except FileNotFoundError:
        pass


# ---------------------------------------------------------------------------------------------- tools


def run_command(argv, cwd=None, env=None):
    return subprocess.run(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                          encoding="utf-8", errors="replace", check=False)


def fenced(text):
    """Untrusted text in a code fence, where it can neither format, link nor mention anyone."""
    if len(text) > MAX_COMMENT_TEXT:
        text = text[:MAX_COMMENT_TEXT] + "\n[truncated]"
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    fence = "`" * max(3, longest + 1)
    return f"{fence}text\n{text}\n{fence}"


def run_tool(runner, env, argv, what):
    """Runs a command from the checkout with the CPU merge; returns its standard output."""
    env = dict(env, STAR_USE_GPU_FOR_MERGE="0")
    try:
        done = runner(argv, cwd=REPO_DIR, env=env)
    except OSError as e:
        raise DrainError(f"{what} could not run: {e}") from None
    if done.returncode != 0:
        tail = (done.stdout + done.stderr).strip()[-4000:]
        raise DrainError(f"{what} failed with exit status {done.returncode}:\n{tail}")
    return done.stdout


class Bench:
    """The horizon_test_bench binary. Needs no GitHub token."""

    def __init__(self, env, runner=run_command, cache_dir=CACHE_DIR, log=print):
        self.env = env
        self.runner = runner
        self.cache_dir = cache_dir
        self.log = log
        self._path = None

    def path(self):
        """The binary STAR_HORIZON_BENCH names if it can be run, else the one in the cache folder, built
        when missing or older than its sources. A command schedule runs in a throwaway worktree, so the
        build lives in the cache folder.
        """
        if self._path:
            return self._path
        named = self.env.get("STAR_HORIZON_BENCH")
        if named:
            # the tools run in REPO_DIR, so that is where a relative path starts
            binary = os.path.join(REPO_DIR, named)
            if os.path.isfile(binary) and os.access(binary, os.X_OK):
                self._path = binary
                return binary
            self.log(f"STAR_HORIZON_BENCH is not an executable file: {named}; building instead")
        self._path = self._build()
        return self._path

    def _tool(self, argv, what):
        return run_tool(self.runner, self.env, argv, what)

    def _build(self):
        revisions = self._tool(
            ["/usr/bin/git", "rev-parse"] + [f"HEAD:{d}" for d in BENCH_SOURCES], "git rev-parse")
        build = os.path.join(self.cache_dir, "build")
        stamp = os.path.join(self.cache_dir, "build.stamp")
        binary = os.path.join(build, "release", "horizon_test_bench")
        try:
            with open(stamp) as f:
                built = f.read()
        except OSError:
            built = None
        if built == revisions and os.path.exists(binary):
            return binary
        self.log("building horizon_test_bench")
        os.makedirs(self.cache_dir, exist_ok=True)
        # from nothing: a build folder remembers the paths of the worktree that filled it
        remove_tree(stamp)
        remove_tree(build)
        self._tool(["/bin/bash", ".mason/scripts/link-artifacts.sh"], "link-artifacts")
        command = ["/usr/bin/swift", "build", "-c", "release", "--disable-build-manifest-caching",
                   "--package-path", "horizon_test_bench", "--scratch-path", build]
        # MASON sets MASON_BASE_SHA for a schedule, which already holds the compile slot
        if "MASON_BASE_SHA" not in self.env:
            mason = self.env.get("MASON_BIN") or os.path.expanduser("~/.config/mason/bin/mason")
            command = [mason, "run", "--needs", "compile", "--"] + command
        self._tool(command, "the horizon_test_bench build")
        with open(stamp, "w") as f:
            f.write(revisions)
        return binary


def write_status(root, drained, errors, log):
    """Replaces `<root>/reports/drain-status.json`, which records how the last pass went. Never fails."""
    status = {"schema": 1,
              "finished_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
              "ok": not errors, "drained": drained, "errors": errors}
    scratch = None
    try:
        reports = os.path.join(root, "reports")
        os.makedirs(reports, exist_ok=True)
        handle, scratch = tempfile.mkstemp(prefix=".drain-status.", dir=reports)
        with os.fdopen(handle, "w", encoding="utf-8") as f:
            os.fchmod(f.fileno(), 0o644)
            json.dump(status, f, indent=2)
            f.write("\n")
        os.replace(scratch, os.path.join(reports, "drain-status.json"))
    except OSError as e:
        log(f"could not write drain-status.json: {e}")
        if scratch and os.path.exists(scratch):
            os.remove(scratch)


def status_error(sid, what, message):
    """One entry of the status file's `errors`; `message` must be redacted already."""
    first = (message.splitlines() or [""])[0]
    return {"id": sid, "what": what, "message": first[:MAX_STATUS_MESSAGE]}


class Drain:
    def __init__(self, github, token, root, manifest, env, runner, cache_dir, log):
        self.github = github
        self.root = root
        self.manifest = manifest
        self.env = env
        self.runner = runner
        self.bench = Bench(env, runner, cache_dir, self.log)
        self._token = token
        self._log = log
        self.failed = False
        self.drained = []  # the ids downloaded in this pass
        self.errors = []  # every failure of this pass, for drain-status.json

    def redact(self, text):
        return text.replace(self._token, "[token]")

    def log(self, text):
        self._log(self.redact(text))

    # ------------------------------------------------------------------------------------ the bench

    def ingest(self, *arguments):
        binary = self.bench.path()
        return run_tool(self.runner, self.env, [binary, "ingest", *arguments, "--root", self.root],
                        f"ingest {arguments[0]}")

    # ------------------------------------------------------------------------------------- comments

    def marked(self, number, prefix):
        return any(c.get("author_association") in TRUSTED and (c.get("body") or "").startswith(prefix)
                   for c in self.github.comments(number))

    def say(self, number, kind, text, key=None):
        """Comments `text` unless a comment with the same `kind` and `key` (by default the text itself)
        is there already; true when it was posted."""
        text = self.redact(text)
        key = text if key is None else self.redact(key)
        marker = f"<!-- star-drain:{kind}:{hashlib.sha256(key.encode('utf-8', 'replace')).hexdigest()[:16]} -->"
        if self.marked(number, marker):
            return False
        self.github.comment(number, f"{marker}\n{text}")
        return True

    def attempt(self, sid, number, what, action):
        """Runs one item; a failure is commented once and does not stop the others."""
        try:
            action()
        except (DrainError, OSError) as e:
            self.log(f"{what} failed: {e}")
            self.errors.append(status_error(sid, what, self.redact(str(e))))
            bad = isinstance(e, ContentError)
            advice = ("The submission is not downloaded again; delete this comment to retry, or label the "
                      "issue `rejected`." if bad else "It is tried again on the next pass.")
            # keyed on the first line, which names the failed step: a tool's output differs on every pass
            key = "\n".join([what] + str(e).splitlines()[:1])
            try:
                if self.say(number, "bad" if bad else "error",
                            f"The drain could not {what}. {advice}\n\n{fenced(self.redact(str(e)))}", key):
                    self.failed = True
            except DrainError as again:
                self.log(f"could not comment on issue #{number}: {again}")
                self.errors.append(status_error(sid, f"comment on issue #{number}", self.redact(str(again))))
                self.failed = True

    # -------------------------------------------------------------------------------------- folders

    def incoming(self, name):
        return os.path.join(self.root, "incoming", name)

    def in_corpus(self, sid):
        return any(real_dir(os.path.join(self.root, "corpus", kind, sid))
                   for kind in ("stationary", "moving"))

    # ---------------------------------------------------------------------------------------- drain

    def fetch(self, assets, sid):
        """Downloads, verifies and files one release as `incoming/<sid>`.

        A folder already there is verified against the release and never overwritten.
        """
        by_name = {a["name"]: a for a in assets if a.get("state") == "uploaded"}
        partial = self.incoming(f".{sid}.partial")
        target = self.incoming(sid)
        remove_tree(partial)
        os.mkdir(partial)
        try:
            raw = {}
            for name in ("submission.json", "files.json"):
                asset = by_name.get(name)
                if asset is None or not is_count(asset.get("size"), 1, MAX_METADATA_BYTES):
                    raise ContentError(f"the release has no {name} of a believable size")
                scratch = os.path.join(partial, name)
                with open(scratch, "xb") as out:
                    if self.github.download(asset["id"], out, asset["size"]) != asset["size"]:
                        raise DrainError(f"download of {name} was cut short")
                with open(scratch, "rb") as f:
                    raw[name] = f.read()
            os.remove(os.path.join(partial, "files.json"))
            submission = parse_metadata(raw["submission.json"], "submission.json", sid)
            files = check_listing(parse_metadata(raw["files.json"], "files.json", sid))
            refs = references(submission)
            for f in files:
                missing = [n for n in f["assets"] if n not in by_name]
                if missing:
                    raise ContentError(f"the release lacks asset {missing[0][:100]!r} of {f['path']}")
                held = sum(by_name[n]["size"] for n in f["assets"])
                if held != f["size"]:
                    raise ContentError(f"the assets of {f['path']} hold {held} bytes, not {f['size']}")

            if os.path.lexists(target):
                self.verify_existing(target, raw["submission.json"], refs, files)
                return
            actual = {}
            for f in files:
                path = os.path.join(partial, *f["path"].split("/"))
                os.makedirs(os.path.dirname(path), exist_ok=True)
                left = f["size"]
                with open(path, "xb") as out:
                    for name in f["assets"]:
                        asset = by_name[name]
                        got = self.github.download(asset["id"], out, min(left, asset["size"]))
                        if got != asset["size"]:
                            raise DrainError(f"download of {f['path']} was cut short")
                        left -= got
                actual[f["path"]] = sha256_of(path)
            check_hashes(refs, files, actual)
            thumbnail = os.path.join(partial, THUMBNAIL)
            if os.path.exists(thumbnail):
                os.remove(thumbnail)
            # submission.json is already in the folder, byte for byte
            os.rename(partial, target)
        finally:
            remove_tree(partial)

    def verify_existing(self, target, submission, refs, files):
        """Raises unless `incoming/<id>` holds what the release does."""
        differs = (f"{target} already exists and differs from the release; it is left as it is. "
                   "Move it away to download again")
        try:
            if not real_dir(target):
                raise DrainError(f"{differs}: it is not a folder")
            with open(os.path.join(target, "submission.json"), "rb") as f:
                if f.read() != submission:
                    raise DrainError(f"{differs}: submission.json")
            actual = {}
            for f in files:
                if f["path"] == THUMBNAIL:
                    continue
                path = os.path.join(target, *f["path"].split("/"))
                if os.path.islink(path) or os.path.islink(os.path.dirname(path)):
                    raise DrainError(f"{differs}: {f['path']} is a link")
                actual[f["path"]] = sha256_of(path)
        except OSError as e:
            raise DrainError(f"{differs}: {e}") from None
        for f in files:
            if f["path"] != THUMBNAIL and actual[f["path"]] != f["sha256"]:
                raise DrainError(f"{differs}: {f['path']}")

    def drain(self, release, sid, issue):
        number = issue["number"]
        if self.marked(number, "<!-- star-drain:bad:"):
            self.log(f"{sid}: reported as bad on issue #{number}; skipped")
            return
        self.fetch(self.github.assets(release["id"]), sid)
        # now: accepting replaces a user upload's names, and the camera is only in them
        catalog.ensure(self.root, sid, self.incoming(sid), self.log)
        report = self.ingest("review", "--only", sid)
        self.say(number, "report",
                 f"Downloaded to `{self.incoming(sid)}` and verified. Checks:\n\n{fenced(report.strip())}\n\n"
                 "To accept, add the label `precision:exact` or `precision:approximate` (and any `tag:*` "
                 "labels), then `accepted`. To discard it, add `rejected`.")
        self.github.delete_release(release["id"])
        self.drained.append(sid)
        self.log(f"{sid}: drained")

    # --------------------------------------------------------------------------------------- labels

    def reject(self, sid, number, drafts):
        if self.in_corpus(sid):
            self.say(number, "rejected", f"`{sid}` is already in the corpus, so nothing was removed from it. "
                                         "Remove it by hand, or take the `rejected` label off.")
            return
        remove_tree(self.incoming(f".{sid}.partial"))
        had = os.path.lexists(self.incoming(sid))
        if had:
            self.ingest("reject", sid, "--reason", f"rejected label on issue #{number}")
        remove_decision(self.root, sid)
        catalog.remove(self.root, sid, self.log)
        for release in drafts:
            self.github.delete_release(release["id"])
        self.say(number, "rejected", f"Rejected `{sid}`: " + (
            "its folder is deleted." if had else "it was not on the NAS."))
        self.github.close(number)
        self.log(f"{sid}: rejected")

    def accept(self, sid, number, labels):
        if self.in_corpus(sid):
            remove_decision(self.root, sid)
            self.say(number, "accepted", f"`{sid}` is in the corpus.")
            self.github.close(number)
            return
        if not real_dir(self.incoming(sid)):
            self.log(f"{sid}: accepted, but not downloaded yet")
            return
        chosen = [p for p in PRECISIONS if f"precision:{p}" in labels]
        if len(chosen) != 1:
            self.say(number, "needs-precision",
                     "To accept this submission, give it exactly one of the labels `precision:exact` and "
                     "`precision:approximate`. Nothing was done.")
            return
        arguments = ["accept", sid, "--precision", chosen[0]]
        tags = sorted(label[4:].strip() for label in labels if label.startswith("tag:") and label[4:].strip())
        if tags:
            arguments += ["--tags", ",".join(tags)]
        catalog.ensure(self.root, sid, self.incoming(sid), self.log)  # before the names are replaced
        # per-frame values, which labels cannot carry; none when accepted by labels on GitHub
        details = decision_path(self.root, sid)
        if os.path.isfile(details):
            arguments += ["--mask-details", details]
        output = self.ingest(*arguments, "--manifest", self.manifest)
        remove_decision(self.root, sid)
        self.say(number, "accepted",
                 f"Accepted `{sid}` into the corpus.\n\n{fenced(output.strip())}\n\n"
                 f"Commit the manifest: `{self.manifest}`")
        self.github.close(number)
        self.log(f"{sid}: accepted")

    # ------------------------------------------------------------------------------------- one pass

    def run(self):
        issues = {}
        for issue in sorted(self.github.issues(), key=lambda i: i["number"]):
            match = TITLE.match(issue.get("title") or "")
            if match:
                issues.setdefault(match.group(1), issue)
        drafts = {}
        for release in self.github.draft_releases(issues):
            match = TAG.match(release.get("tag_name") or "")
            if match and release.get("draft"):
                drafts.setdefault(match.group(1), []).append(release)
        labels = {sid: {label["name"] for label in i.get("labels", [])} for sid, i in issues.items()}
        open_ids = [sid for sid, i in issues.items() if i.get("state") == "open"]

        for sid in open_ids:
            if "rejected" not in labels[sid]:
                continue
            number = issues[sid]["number"]
            if "accepted" in labels[sid]:
                self.attempt(sid, number, f"act on `{sid}`", lambda: self.say(
                    number, "conflict",
                    "This issue is labelled both `accepted` and `rejected`; remove one. Nothing was done."))
            else:
                self.attempt(sid, number, f"reject `{sid}`",
                             lambda: self.reject(sid, number, drafts.pop(sid, [])))

        for sid, releases in list(drafts.items()):
            issue = issues.get(sid)
            if issue is None:
                continue  # not complete yet
            number = issue["number"]
            if self.in_corpus(sid):
                for release in releases:
                    self.attempt(sid, number, f"delete the release of `{sid}`",
                                 lambda: self.github.delete_release(release["id"]))
                continue
            rejected_only = "rejected" in labels[sid] and "accepted" not in labels[sid]
            if sid not in open_ids or rejected_only:
                self.log(f"{sid}: issue #{number} is closed or rejected; release left alone")
                continue
            # a second release of one id is verified against the first one's folder
            for release in releases:
                self.attempt(sid, number, f"download and check `{sid}`",
                             lambda: self.drain(release, sid, issue))

        for sid in open_ids:
            if "accepted" in labels[sid] and "rejected" not in labels[sid]:
                number = issues[sid]["number"]
                self.attempt(sid, number, f"accept `{sid}`",
                             lambda: self.accept(sid, number, labels[sid]))
        if self.drained:
            self.notify(self.drained)
        return 1 if self.failed else 0

    def review_script(self):
        """review.py in the main checkout (this one may be a throwaway), or what STAR_HORIZON_REVIEW_SCRIPT names."""
        named = self.env.get("STAR_HORIZON_REVIEW_SCRIPT")
        if named:
            return named
        main = os.path.dirname(os.path.dirname(os.path.dirname(self.manifest)))
        return os.path.join(main, "horizon_corpus", "review.py")

    def notify(self, ids):
        """A desktop notification that submissions wait for review. Clicking it starts review.py and opens the
        browser on it, when terminal-notifier and review.py are there. Never fails the pass."""
        if self.env.get("STAR_HORIZON_NOTIFY") == "0":
            return
        tool = self.env.get("STAR_HORIZON_NOTIFIER") or NOTIFIER
        count = len(ids)
        argv = [tool, "-title", "Horizon submissions to review", "-group", "star-horizon-review",
                "-message", f"{count} new submission{'s' if count != 1 else ''} downloaded. Click to review."]
        script = self.review_script()
        if os.path.isfile(script):
            argv += ["-execute", f"/usr/bin/python3 {shlex.quote(script)} --open"]
        try:
            done = self.runner(argv)
            if done.returncode != 0:
                self.log(f"notification not shown (exit {done.returncode})")
        except (OSError, subprocess.SubprocessError) as e:
            self.log(f"notification not shown: {e}")


# ---------------------------------------------------------------------------------------------- main


def keychain_token(runner):
    done = runner(["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"])
    token = done.stdout.strip()
    # anything but printable ASCII would be quoted back by the HTTP library's error
    if done.returncode != 0 or not re.fullmatch(r"[!-~]+", token):
        # the output is not shown: it may hold the secret
        raise DrainError(f"no GitHub token: Keychain item '{KEYCHAIN_SERVICE}' could not be read "
                         f"(security exit status {done.returncode}); see horizon_corpus/README.md")
    return token


def manifest_path(env, runner):
    """The manifest in the main checkout: this checkout may be thrown away, with what it holds."""
    path = env.get("STAR_HORIZON_MANIFEST")
    if not path:
        done = runner(["/usr/bin/git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                      cwd=REPO_DIR)
        if done.returncode != 0 or not done.stdout.strip():
            raise DrainError(f"cannot find the main checkout: {done.stderr.strip()}")
        path = os.path.join(os.path.dirname(done.stdout.strip()),
                            "horizon_test_bench", "corpus", "manifest.json")
    path = os.path.abspath(path)
    if not os.path.isfile(path):
        raise DrainError(f"corpus manifest not found: {path}")
    return path


@contextlib.contextmanager
def drain_lock(cache_dir, wait=0.0):
    """The lock that keeps two passes (or a pass and a local decision) apart. Waits up to `wait` seconds for
    it; yields False when another holder still has it then."""
    os.makedirs(cache_dir, exist_ok=True)
    with open(os.path.join(cache_dir, "lock"), "w") as lock:
        deadline = time.monotonic() + wait
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                left = deadline - time.monotonic()
                if left <= 0:
                    yield False
                    return
                time.sleep(min(left, 0.5))
        yield True


def main(env=None, opener=None, runner=run_command, cache_dir=CACHE_DIR, log=None, argv=()):
    parser = argparse.ArgumentParser(description="Drain horizon submissions from GitHub to the corpus.")
    parser.add_argument("--wait", type=float, default=0.0, metavar="SECONDS",
                        help="wait this long for another pass to finish (default: do nothing if one runs)")
    args = parser.parse_args(list(argv))
    env = dict(os.environ if env is None else env)
    log = log or (lambda text: print(text, flush=True))
    token = root = one_pass = None
    try:
        corpus = os.path.abspath(env.get("STAR_HORIZON_CORPUS") or DEFAULT_ROOT)
        if not os.path.isdir(os.path.join(corpus, "incoming")):
            raise DrainError(f"horizon corpus not found: {corpus}/incoming does not exist "
                             "(set STAR_HORIZON_CORPUS; the corpus is on the owner's Mac)")
        root = corpus
        manifest = manifest_path(env, runner)
        token = keychain_token(runner)
        with drain_lock(cache_dir, args.wait) as locked:
            if not locked:
                log("another drain is running")
                return 0
            github = GitHub(token, env.get("STAR_HORIZON_REPO") or DEFAULT_REPO, opener)
            one_pass = Drain(github, token, root, manifest, env, runner, cache_dir, log)
            code = one_pass.run()
            # still under the lock, so an older pass cannot overwrite a newer one's status
            write_status(root, one_pass.drained, one_pass.errors, log)
            return code
    except (DrainError, OSError) as e:
        text = str(e).replace(token, "[token]") if token else str(e)
        log("drain failed: " + text)
        if root:
            drained, errors = (one_pass.drained, one_pass.errors) if one_pass else ([], [])
            write_status(root, drained, errors + [status_error("", "run the drain", text)], log)
        return 1


if __name__ == "__main__":
    sys.exit(main(argv=sys.argv[1:]))
