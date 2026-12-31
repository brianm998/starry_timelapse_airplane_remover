#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Review the horizon submissions the drain has downloaded, in a browser on this Mac (README.md in this folder).

    python3 horizon_corpus/review.py [--port 8765]

It serves one page on 127.0.0.1 listing every `incoming/<id>/` folder with its overlay pictures, metadata and
the issue it belongs to. Accept or Reject does what labelling the issue does, without the GitHub web page: it adds
the labels (`precision:*`, `tag:*`, then `accepted`, or `rejected`) with the drain's token and runs one drain
pass, which ingests or rejects the sample, comments on the issue and closes it. There is one code path for both.

    python3 horizon_corpus/review.py --open

starts it if it is not running (it then stops after 30 idle minutes) and opens the browser on it: what the drain's
desktop notification runs when you click it.

Accepting leaves the main checkout alone. `ingest accept` writes into a scratch copy of origin/develop's manifest, the
new entries are kept in <corpus>/reports/landing/<id>.entry.json, and one MASON task per review lands them with the
baseline (`mason task add`, as horizon_corpus/nightly.py does). A manual run never opens a browser by itself. Only this
Mac can reach the page, and a POST needs the token in it. Standard library only, Python 3.9 or newer.

    python3 horizon_corpus/review.py list --json
    python3 horizon_corpus/review.py decide --json < request.json

are the same two things for another program (the Horizon Review app): one JSON object on standard output, everything
else on standard error. They also cover the owner's own drafts in incoming/, which have no GitHub issue.

    python3 horizon_corpus/review.py corpus --json
    python3 horizon_corpus/review.py catalog-set --json < request.json

list the accepted corpus and set a submission's or sample's camera and notes (catalog.py).

    python3 horizon_corpus/review.py revise --json < request.json

replaces a waiting submission's mask, or puts the submitted one back (`ingest revise-mask`).
"""

from __future__ import annotations

import argparse
import contextlib
import html
import http.server
import json
import math
import os
import re
import secrets
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

import catalog
import drain
import nightly

HERE = os.path.dirname(os.path.abspath(__file__))
SID = re.compile(r"^[0-9a-f]{16}$")
FILE_SAFE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,199}$")
PICTURE = re.compile(r"^[A-Za-z0-9_.-]{1,100}\.png$")
TAG = re.compile(r"^[a-z0-9_]{1,40}$")
#: The scene tags the app offers (HorizonSubmissionPrompt.tags); a submission's own tags are offered too.
TAGS = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
        "lit_foreground", "dark_foreground", "water", "city_lights"]
DECISIONS = ("accept", "reject")
MAX_FRAME_TAGS = 30  # Submission.maxMaskTags
#: A per-frame decision for hundreds of frames is far longer than a sample-level one.
MAX_REQUEST_BYTES = 4_000_000
HEALTH = "horizon-review"
IDLE_EXIT_WHEN_OPENED = 1800
#: `source` of the owner's drafts, which have no GitHub issue.
LOCAL_SOURCE = "owner-import-p0"
#: How long a decision waits for a drain pass that holds the lock.
LOCK_WAIT = 1800
COMMANDS = ("list", "decide", "corpus", "catalog-set", "revise")
KINDS = ("stationary", "moving")


class ReviewError(Exception):
    """A request that cannot be carried out; the text is shown to the reviewer."""


MANIFEST = "horizon_test_bench/corpus/manifest.json"


def run_drain_pass(env, extra=None):
    """One drain pass in a child process; returns (exit code, its output). `extra` is added to its environment."""
    done = subprocess.run([sys.executable, os.path.join(HERE, "drain.py"), "--wait", str(LOCK_WAIT)],
                          env={**env, **(extra or {})}, capture_output=True, text=True, timeout=3 * 3600)
    return done.returncode, (done.stdout + done.stderr).strip()


class Landing:
    """Gets accepted samples to the base branch without touching the main checkout.

    `stage()` writes a scratch manifest from origin/develop for the drain's `ingest accept`; `collect()` turns what
    it added into <corpus>/reports/landing/<id>.entry.json; `file_task()` queues the MASON task that lands them.
    """

    def __init__(self, root, main_repo, file_task, git=None):
        self.entries_dir = os.path.join(root, "reports", "landing")
        self.main_repo = main_repo
        self.file_task = file_task
        self.git = git or self._git

    def _git(self, *args):
        done = subprocess.run(["/usr/bin/git", "-C", self.main_repo, *args], capture_output=True, text=True, timeout=120)
        if done.returncode != 0:
            raise ReviewError(f"git {args[0]} failed: {done.stderr.strip()[:300]}")
        return done.stdout

    def stage(self):
        """(path of a scratch manifest, the ids it already lists)."""
        try:
            self.git("fetch", "--quiet", "origin", "develop")
        except (ReviewError, OSError, subprocess.SubprocessError):
            pass  # an older origin/develop only makes the task's copy step do more
        text = self.git("show", f"origin/develop:{MANIFEST}")
        try:
            known = {s["id"] for s in json.loads(text)["samples"]}
        except (ValueError, KeyError, TypeError):
            raise ReviewError("origin/develop's manifest could not be read") from None
        os.makedirs(self.entries_dir, exist_ok=True)
        handle, path = tempfile.mkstemp(prefix="staging-", suffix=".json", dir=self.entries_dir)
        with os.fdopen(handle, "w", encoding="utf-8") as f:
            f.write(text)
        return path, known

    def collect(self, path, known):
        """The ids `ingest accept` added to the scratch manifest; their entries are saved, the scratch removed."""
        try:
            with open(path, encoding="utf-8") as f:
                samples = json.load(f)["samples"]
            new = [s for s in samples if isinstance(s, dict) and s.get("id") not in known]
            for sample in new:
                if not FILE_SAFE.match(str(sample["id"])):
                    continue
                target = os.path.join(self.entries_dir, f"{sample['id']}.entry.json")
                with open(target + ".tmp", "w", encoding="utf-8") as f:
                    json.dump(sample, f, indent=2, sort_keys=True)
                    f.write("\n")
                os.replace(target + ".tmp", target)
            return [s["id"] for s in new]
        except (OSError, ValueError, KeyError, TypeError):
            return []
        finally:
            try:
                os.remove(path)
            except OSError:
                pass


class Reviewer:
    def __init__(self, github, root, run_pass, landing=None):
        self.github = github
        self.root = root
        self.run_pass = run_pass
        self.landing = landing
        self.busy = threading.Lock()

    def incoming(self, *parts):
        return os.path.join(self.root, "incoming", *parts)

    def in_corpus(self, sid):
        return any(os.path.isdir(os.path.join(self.root, "corpus", kind, name))
                   for kind in KINDS for name in (sid, f"upload-{sid}"))

    def pending(self):
        """The downloaded submissions waiting for a decision, oldest first."""
        issues = {}
        for issue in self.github.issues():
            match = drain.TITLE.match(issue.get("title") or "")
            if match:
                issues.setdefault(match.group(1), issue)
        out = []
        base = self.incoming()
        for name in sorted(os.listdir(base)) if os.path.isdir(base) else []:
            folder = os.path.join(base, name)
            if not SID.match(name) or not drain.real_dir(folder):
                continue
            try:
                with open(os.path.join(folder, "submission.json"), encoding="utf-8") as f:
                    sub = json.load(f)
            except (OSError, ValueError):
                continue
            if not isinstance(sub, dict):
                continue
            issue = issues.get(name)
            sequence = sub.get("sequence") if isinstance(sub.get("sequence"), dict) else {}
            review = os.path.join(folder, "review")
            pictures = sorted(p for p in os.listdir(review) if PICTURE.match(p)) if os.path.isdir(review) else []
            tags = [t for t in (sub.get("tags") or []) if isinstance(t, str) and TAG.match(t)]
            out.append({
                "findings": read_findings(review),
                "masks": mask_entries(sub, str(sequence.get("kind") or ""), pictures, tags),
                "id": name,
                "created": str(sub.get("created") or ""),
                "kind": str(sequence.get("kind") or ""),
                "sequence": str(sequence.get("name") or ""),
                "size": f"{sequence.get('width')}x{sequence.get('height')}",
                "frames": len(sub.get("frames") or []),
                "submitted_precision": sub.get("precision") if sub.get("precision") in drain.PRECISIONS else "",
                "tags": tags,
                "notes": str(sub.get("notes") or ""),
                "pictures": pictures,
                "issue": issue["number"] if issue else None,
                "state": issue.get("state") if issue else None,
                "labels": sorted(label["name"] for label in issue.get("labels", [])) if issue else [],
                "in_corpus": self.in_corpus(name),
            })
        out.sort(key=lambda s: (s["created"], s["id"]))
        return out

    def decide(self, sid, decision, precision=None, tags=(), frames=None):
        """Carries out one decision. `frames` ([{applies_to, precision, tags}], moving submissions) gives per-frame
        values on accept; a mask it does not name keeps its own, and `precision` and `tags` are then not used."""
        if not isinstance(sid, str) or not SID.match(sid):
            raise ReviewError("not a submission id")
        if decision not in DECISIONS:
            raise ReviewError("decide accept or reject")
        item = next((s for s in self.pending() if s["id"] == sid), None)
        if item is None:
            raise ReviewError(f"{sid} is not waiting for a decision here")
        if item["issue"] is None or item["state"] != "open":
            raise ReviewError(f"{sid} has no open issue to carry the decision")
        number = item["issue"]
        if not self.busy.acquire(blocking=False):
            raise ReviewError("another decision is being carried out; wait for it to finish")
        try:
            return self._decide(item, decision, precision, tags, frames)
        finally:
            self.busy.release()

    def _decide(self, item, decision, precision, tags, frames):
        sid, number = item["id"], item["issue"]
        details = None
        if decision == "accept" and frames is not None:
            details = frame_details(item, frames, precision)
            precision = "approximate" if any(f["precision"] == "approximate" for f in details) else "exact"
            tags = [t for f in details for t in f["tags"]]
        if decision == "accept" and precision not in drain.PRECISIONS:
            raise ReviewError("choose exact or approximate before accepting")
        staged = self.landing.stage() if decision == "accept" and self.landing else None
        path = drain.decision_path(self.root, sid)
        earlier = None
        try:
            # the latest decision is the one that counts, so an earlier one's file never outlives it
            earlier = read_bytes(path)
            if details is None:
                drain.remove_decision(self.root, sid)
            else:
                # before any label: a drain pass may act as soon as `accepted` is there
                write_atomically(path, (json.dumps({"frames": details}, indent=2) + "\n").encode())
            if decision == "accept":
                chosen = sorted({t for t in tags if isinstance(t, str) and TAG.match(t)})
                # the other labels first, so that a pass cannot run between them and `accepted`
                self.github.add_labels(number, [f"precision:{precision}"] + [f"tag:{t}" for t in chosen])
                self.github.add_labels(number, ["accepted"])
            else:
                self.github.add_labels(number, ["rejected"])
        except BaseException:
            # back to what was there: an earlier decision's labels may still be on the issue
            if earlier is None:
                drain.remove_decision(self.root, sid)
            else:
                write_atomically(path, earlier)
            if staged:
                self.landing.collect(*staged)  # nothing was accepted: removes the scratch file
            raise
        code, output = self.run_pass({"STAR_HORIZON_MANIFEST": staged[0]} if staged else {})
        done = self.in_corpus(sid) if decision == "accept" else not os.path.lexists(self.incoming(sid))
        ok = code == 0 and done
        note = land(self.landing, staged) if staged else ""
        return {"ok": ok, "issue": number, "output": output,
                "message": (("Accepted" if decision == "accept" else "Rejected") + f" {sid}." + note) if ok else
                           "The labels are on the issue, but the drain pass did not finish the job; "
                           "see its output. The next hourly pass will try again." + note}


def land(landing, staged):
    """Saves what `ingest accept` added to the staged manifest and files the task that lands it; returns what to
    add to the reviewer's message."""
    ids = landing.collect(*staged)
    if not ids:
        return ""
    try:
        task = landing.file_task(ids)
    except Exception as e:  # mason down, a bad state file: the entries are kept for the nightly run
        return f" Its manifest entry is kept in {landing.entries_dir}, but the landing task could not be filed ({e})."
    return f" MASON task #{task} lands its manifest entry and baseline." if task else " Its landing task is already open."


def clean_tags(value):
    return [t for t in value if isinstance(t, str) and TAG.match(t)] if isinstance(value, list) else []


def mask_entries(sub, kind, pictures, sample_tags):
    """One entry per mask of a moving submission, in the submission's order: the frame it applies to, the picture
    `ingest review` drew of it ("" when there is none) and the precision and tags it would be accepted with."""
    if kind != "moving":
        return []
    return [entry for _, entry in mask_values(sub, pictures, sample_tags)]


def mask_values(sub, pictures, sample_tags, default_applies_to=None):
    """(mask, entry) of every mask of a submission of either kind that names what it applies to."""
    masks = sub.get("masks")
    if not isinstance(masks, list):
        return []
    files = {}
    for frame in sub.get("frames") if isinstance(sub.get("frames"), list) else []:
        if isinstance(frame, dict) and isinstance(frame.get("file"), str):
            name = frame.get("name") if isinstance(frame.get("name"), str) else os.path.basename(frame["file"])
            files.setdefault(name, frame["file"])
    fallback = sub.get("precision") if sub.get("precision") in drain.PRECISIONS else ""
    out, used = [], set()
    for index, mask in enumerate(masks):
        if not isinstance(mask, dict):
            continue
        applies_to = mask.get("applies_to", default_applies_to)
        if not isinstance(applies_to, str):
            continue
        file = files.get(applies_to) or (next(iter(files.values()), None) if applies_to == "all" else None)
        picture = ""
        if file:
            # as IngestReview names them: the frame's stem, with the mask's position when that is taken
            stem = os.path.splitext(os.path.basename(file))[0]
            if stem in used:
                stem += f"-mask{index}"
            used.add(stem)
            picture = stem + ".png" if stem + ".png" in pictures else ""
        out.append((mask, {
            "applies_to": applies_to,
            "picture": picture,
            "precision": mask["precision"] if mask.get("precision") in drain.PRECISIONS else fallback,
            "tags": clean_tags(mask["tags"]) if isinstance(mask.get("tags"), list) else list(sample_tags),
        }))
    return out


def frame_details(item, frames, fallback_precision):
    """The decision file's entries, one per mask of `item`: what `frames` says, else the mask's effective values
    (and `fallback_precision` where it has none). Raises for anything `frames` should not hold."""
    if not item["masks"]:
        raise ReviewError("only a moving submission takes per-frame values")
    if not isinstance(frames, list) or not frames:
        raise ReviewError("frames is not a non-empty list")
    known = {m["applies_to"] for m in item["masks"]}
    given = {}
    for entry in frames:
        applies_to = entry.get("applies_to") if isinstance(entry, dict) else None
        if not isinstance(applies_to, str) or applies_to not in known:
            raise ReviewError(f"no mask applies to {str(applies_to)[:200]!r}")
        if applies_to in given:
            raise ReviewError(f"{applies_to[:200]!r} is given twice")
        if entry.get("precision") not in drain.PRECISIONS:
            raise ReviewError(f"{applies_to[:200]!r}: choose exact or approximate")
        tags = entry.get("tags")
        if not isinstance(tags, list) or len(tags) > MAX_FRAME_TAGS or clean_tags(tags) != tags:
            raise ReviewError(f"{applies_to[:200]!r}: tags are not at most {MAX_FRAME_TAGS} of a-z, 0-9 and _")
        given[applies_to] = (entry["precision"], tags)
    out, seen = [], set()
    for mask in item["masks"]:
        applies_to = mask["applies_to"]
        if applies_to in seen:
            continue
        seen.add(applies_to)
        precision, tags = given.get(applies_to, (mask["precision"] or fallback_precision, mask["tags"]))
        if precision not in drain.PRECISIONS:
            raise ReviewError(f"{applies_to[:200]!r}: choose exact or approximate")
        out.append({"applies_to": applies_to, "precision": precision, "tags": sorted(set(tags))})
    return out


def read_bytes(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except FileNotFoundError:
        return None


def write_atomically(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    handle, scratch = tempfile.mkstemp(prefix=".decision.", dir=os.path.dirname(path))
    try:
        with os.fdopen(handle, "wb") as f:
            os.fchmod(f.fileno(), 0o644)
            f.write(data)
        os.replace(scratch, path)
    finally:
        if os.path.exists(scratch):
            os.remove(scratch)


PAGE = """<!doctype html><html><head><meta charset="utf-8"><title>horizon submissions</title>
<style>
body { font-family: -apple-system, sans-serif; background: #111; color: #ddd; margin: 16px 24px; }
a { color: #8bf; }
.card { border: 1px solid #444; border-radius: 8px; padding: 12px 16px; margin: 0 0 20px; }
.card h2 { margin: 0 0 4px; font-size: 18px; } .meta { color: #9a9a9a; font-size: 13px; margin-bottom: 8px; }
.pics img { max-width: 48%; margin: 2px; border: 1px solid #333; }
.row { margin: 8px 0; } label { margin-right: 14px; white-space: nowrap; }
button { font-size: 15px; padding: 6px 18px; margin-right: 10px; border-radius: 6px; border: 1px solid #666;
         background: #2a2a2a; color: #eee; cursor: pointer; }
button.accept { background: #1d5a2c; } button.reject { background: #6a2020; }
.msg { margin-top: 8px; white-space: pre-wrap; font-size: 13px; } .bad { color: #f88; } .good { color: #8f8; }
</style></head><body>
<h1>horizon submissions: @@COUNT@@ waiting</h1>
<p class="meta">Accept ingests the sample into the corpus; Reject deletes it. Both close the issue on GitHub.
Accepting also needs the manifest committed afterwards (<code>horizon_test_bench/corpus/manifest.json</code>).</p>
@@CARDS@@
<script>
const TOKEN = @@TOKEN@@;
async function decide(button, id, decision) {
  const card = document.getElementById("c" + id), msg = card.querySelector(".msg");
  const precision = (card.querySelector("input[name=precision]:checked") || {}).value || null;
  const tags = [...card.querySelectorAll("input.tag:checked")].map(x => x.value);
  if (decision === "reject" && !confirm("Reject " + id + "? Its files are deleted.")) return;
  if (decision === "accept" && !precision) { msg.className = "msg bad"; msg.textContent = "Choose exact or approximate."; return; }
  card.querySelectorAll("button").forEach(b => b.disabled = true);
  msg.className = "msg"; msg.textContent = "Working: this runs a drain pass, which can take a minute...";
  try {
    const r = await fetch("/api/decide", {method: "POST", headers: {"Content-Type": "application/json", "X-Review-Token": TOKEN},
                                          body: JSON.stringify({id, decision, precision, tags})});
    const body = await r.json();
    msg.className = "msg " + (r.ok && body.ok ? "good" : "bad");
    msg.textContent = (body.message || body.error || "failed") + (body.output ? "\\n\\n" + body.output : "");
    if (r.ok && body.ok) setTimeout(() => card.remove(), 1500); else card.querySelectorAll("button").forEach(b => b.disabled = false);
  } catch (e) { msg.className = "msg bad"; msg.textContent = String(e); card.querySelectorAll("button").forEach(b => b.disabled = false); }
}
</script></body></html>"""


def read_findings(review_dir):
    """The check findings `ingest review` wrote beside the pictures: finding lines and the corpus samples
    the footage duplicates. Anything unreadable is no findings; the drain's comment still has them."""
    try:
        with open(os.path.join(review_dir, "findings.json"), encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {"lines": [], "duplicate_of": {}, "first_fit": []}
    if not isinstance(data, dict):
        return {"lines": [], "duplicate_of": {}, "first_fit": []}
    lines = [x for x in data.get("findings") or [] if isinstance(x, str)]
    dup = data.get("duplicate_of")
    dup = {k: v for k, v in dup.items() if isinstance(k, str) and isinstance(v, int)} if isinstance(dup, dict) else {}
    fit = [x for x in data.get("first_fit") or [] if isinstance(x, dict)] if isinstance(data.get("first_fit"), list) else []
    return {"lines": lines, "duplicate_of": dup, "first_fit": fit}


def _number(value):
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def first_fit_line(record):
    """(text, bad) for one first-fit record, or None when it carries no figures. `bad` is over the nightly's miss
    thresholds (horizon_corpus/nightly.py)."""
    head = f"first fit (star {record.get('star_version')}, {record.get('method')}): "
    mean, p95, off = (_number(record.get(k)) for k in ("mean_error_pct", "p95_error_pct", "columns_off_pct"))
    if mean is not None and p95 is not None:
        text = f"mean {mean:.1f}%, p95 {p95:.1f}%" + (f", {off:.0f}% of columns off" if off is not None else "")
        return head + text, mean > nightly.EXACT_MEAN_PCT or p95 > nightly.EXACT_P95_PCT
    miss, leak = _number(record.get("sky_miss_pct")), _number(record.get("ground_leak_pct"))
    if miss is None and leak is None:
        return None
    parts = []
    if miss is not None:
        parts.append(f"sky miss {miss:.1f}%")
    if leak is not None:
        parts.append(f"ground leak {leak:.1f}%")
    over = any(v is not None and v > nightly.APPROXIMATE_PCT for v in (miss, leak))
    return head + ", ".join(parts), over


def first_fit_html(findings):
    items = []
    for record in findings.get("first_fit") or []:
        line = first_fit_line(record)
        if line:
            items.append(f'<div class="row{" bad" if line[1] else ""}">{html.escape(line[0])}</div>')
    return "".join(items)


def findings_html(findings):
    e = html.escape
    items = []
    for line in findings["lines"]:
        bad = ' class="bad"' if "nearDuplicate" in line else ""
        items.append(f"<li{bad}>{e(line)}</li>")
    for sid, count in sorted(findings["duplicate_of"].items()):
        items.append(f'<li class="bad">same footage as corpus sample {e(sid)} ({count} frame(s))</li>')
    return f'<div class="row">checks: <ul>{"".join(items)}</ul></div>' if items else ""


def card(item, repo):
    e = html.escape
    sid = item["id"]
    pics = "".join(f'<a href="/img/{sid}/{e(p)}" target="_blank"><img src="/img/{sid}/{e(p)}" loading="lazy" '
                   f'alt="{e(p)}"></a>' for p in item["pictures"]) or "<i>no overlay pictures</i>"
    link = (f'<a href="https://github.com/{e(repo)}/issues/{item["issue"]}" target="_blank">issue #{item["issue"]}</a>'
            if item["issue"] else "no issue")
    default = item["submitted_precision"] or ""
    radios = "".join(f'<label><input type="radio" name="precision" value="{p}"{" checked" if p == default else ""}> {p}'
                     f'</label>' for p in drain.PRECISIONS)
    tags = "".join(f'<label><input type="checkbox" class="tag" value="{t}"{" checked" if t in item["tags"] else ""}> {t}'
                   f'</label>' for t in TAGS + [t for t in item["tags"] if t not in TAGS])
    state = "" if item["state"] == "open" else f' <b class="bad">(issue is {e(str(item["state"]))})</b>'
    notes = f'<div class="row">notes: {e(item["notes"])}</div>' if item["notes"] else ""
    buttons = ('<button class="accept" onclick="decide(this, \'%s\', \'accept\')">Accept</button>'
               '<button class="reject" onclick="decide(this, \'%s\', \'reject\')">Reject</button>' % (sid, sid)
               if item["issue"] and item["state"] == "open" else "")
    return (f'<div class="card" id="c{sid}"><h2>{sid}</h2><div class="meta">{e(item["kind"])}, {e(item["size"])}, '
            f'{item["frames"]} frame(s), {e(item["sequence"])} · {e(item["created"])} · {link}{state} · '
            f'labels: {e(", ".join(item["labels"]) or "none")}</div>'
            f'<div class="pics">{pics}</div>{findings_html(item["findings"])}{first_fit_html(item["findings"])}{notes}'
            f'<div class="row">precision: {radios}</div><div class="row">tags: {tags}</div>'
            f'<div class="row">{buttons}</div><div class="msg"></div></div>')


def make_handler(reviewer, repo, token, hosts):
    class Handler(http.server.BaseHTTPRequestHandler):
        server_version = "horizon-review"

        def log_message(self, *args):
            pass

        def reply(self, status, body, kind="text/html; charset=utf-8", head_only=False):
            data = body if isinstance(body, bytes) else body.encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            if not head_only:
                self.wfile.write(data)

        def host_ok(self):
            return (self.headers.get("Host") or "").lower() in hosts

        def do_GET(self):
            if not self.host_ok():
                return self.reply(403, "wrong host")
            self.server.last_request = time.monotonic()
            path = urllib.parse.urlsplit(self.path).path
            if path == "/health":
                return self.reply(200, HEALTH, "text/plain")
            if path == "/":
                try:
                    items = reviewer.pending()
                except (drain.DrainError, OSError) as e:
                    return self.reply(502, f"could not read the submissions: {html.escape(str(e))}")
                cards = "".join(card(i, repo) for i in items) or "<p>Nothing is waiting.</p>"
                # the cards go in last, so nothing a submitter wrote is read as a placeholder
                page = (PAGE.replace("@@COUNT@@", str(len(items))).replace("@@TOKEN@@", json.dumps(token))
                        .replace("@@CARDS@@", cards))
                return self.reply(200, page)
            m = re.fullmatch(r"/img/([0-9a-f]{16})/([A-Za-z0-9_.-]{1,100}\.png)", path)
            if m:
                folder = os.path.realpath(reviewer.incoming(m.group(1), "review"))
                file = os.path.realpath(os.path.join(folder, m.group(2)))
                if os.path.dirname(file) == folder and os.path.isfile(file):
                    with open(file, "rb") as f:
                        return self.reply(200, f.read(), "image/png")
            return self.reply(404, "not found")

        def do_POST(self):
            if not self.host_ok() or self.path != "/api/decide":
                return self.reply(403 if not self.host_ok() else 404, "no")
            self.server.last_request = time.monotonic()
            if not secrets.compare_digest(self.headers.get("X-Review-Token") or "", token):
                return self.reply(403, json.dumps({"error": "bad token: reload the page"}), "application/json")
            try:
                length = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(min(length, MAX_REQUEST_BYTES)))
                if not isinstance(body, dict):
                    raise ValueError
            except ValueError:
                return self.reply(400, json.dumps({"error": "bad request"}), "application/json")
            try:
                result = reviewer.decide(body.get("id"), body.get("decision"), body.get("precision"),
                                         body.get("tags") if isinstance(body.get("tags"), list) else [],
                                         body.get("frames"))
                return self.reply(200, json.dumps(result), "application/json")
            except ReviewError as e:
                return self.reply(400, json.dumps({"error": str(e)}), "application/json")
            except (drain.DrainError, OSError, subprocess.SubprocessError) as e:
                return self.reply(502, json.dumps({"error": f"failed: {e}"}), "application/json")

    return Handler


def is_running(port, fetch=None):
    """Whether a review page is already answering on `port`."""
    fetch = fetch or (lambda url: urllib.request.urlopen(url, timeout=3).read().decode())
    try:
        return fetch(f"http://127.0.0.1:{port}/health").strip() == HEALTH
    except (OSError, ValueError):
        return False


LOG_PATH = os.path.join(tempfile.gettempdir(), "star-horizon-review.log")


def spawn_server(port):
    """The page's server, detached from whoever started it, stopping itself when it is no longer used."""
    with open(LOG_PATH, "ab") as log:
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "--port", str(port),
                          "--idle-exit", str(IDLE_EXIT_WHEN_OPENED)],
                         stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)


def open_review(port, running=is_running, spawn=None, opener=None, wait=15.0, sleep=time.sleep):
    """Make sure the page is being served, starting it if not, and open the browser on it. 0 on success."""
    url = f"http://127.0.0.1:{port}/"
    if not running(port):
        (spawn or (lambda: spawn_server(port)))()
        deadline = time.monotonic() + wait
        while not running(port):
            if time.monotonic() > deadline:
                print(f"the review page did not start; see {LOG_PATH}", file=sys.stderr)
                return 1
            sleep(0.3)
    (opener or (lambda u: subprocess.run(["/usr/bin/open", u], check=False)))(url)
    return 0


def watch_idle(server, reviewer, seconds, poll=15.0):
    """Stops `server` once nothing has asked it for `seconds` and no decision is being carried out."""
    def loop():
        while True:
            time.sleep(poll)
            if reviewer.busy.locked():
                server.last_request = time.monotonic()
            elif time.monotonic() - server.last_request > seconds:
                server.shutdown()
                return
    threading.Thread(target=loop, daemon=True).start()


def main_checkout(runner):
    """The main checkout, where the repository's common git dir lives."""
    done = runner(["/usr/bin/git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=drain.REPO_DIR)
    if done.returncode != 0 or not done.stdout.strip():
        raise drain.DrainError(f"cannot find the main checkout: {done.stderr.strip()}")
    return os.path.dirname(done.stdout.strip())


def nightly_filer(main, root, env):
    """File the landing task the way horizon_corpus/nightly.py does: its state file, its task body."""
    def file_task(ids):
        import datetime

        import nightly  # imported late: it needs a newer Python than the drain's 3.9 when run on its own

        runner = nightly.Nightly(repo=Path(main), root=Path(root), env=env, date=datetime.date.today().isoformat(),
                                 mason=nightly.mason_cli(env), evaluate=lambda out: None)
        return runner.file_landing_for(ids, Path(root) / "reports" / "landing")

    return file_task


# ------------------------------------------------------------------------------------- list and decide, as JSON


def safe_file(folder, path):
    """A submission's own path to a file of it: what the drain allows, and no link leading out of the folder."""
    return (drain.safe_path(path)
            and os.path.realpath(os.path.join(folder, path)).startswith(os.path.realpath(folder) + os.sep))


def submission_files(folder, sub, pictures, tags):
    """(frames, masks, interaction) as `list` gives them. Raises ReviewError for a shape or path that cannot be
    trusted."""
    def checked(path):
        if not safe_file(folder, path):
            raise ReviewError(f"unsafe file path in submission.json: {json.dumps(path)[:200]}")
        return path

    def records(key, optional=False):
        value = sub.get(key)
        if value is None and optional:
            return []
        if not isinstance(value, list) or not all(isinstance(v, dict) for v in value):
            raise ReviewError(f"{key} in submission.json is not a list of objects")
        return value

    frames = [{"name": f["name"] if isinstance(f.get("name"), str) else os.path.basename(checked(f.get("file"))),
               "file": checked(f.get("file")), "index": _integer(f.get("index")), "role": _text(f.get("role"))}
              for f in records("frames")]
    for mask in records("masks"):
        checked(mask.get("file"))
    kind = (sub.get("sequence") or {}).get("kind") if isinstance(sub.get("sequence"), dict) else None
    masks = [{"file": mask["file"], **entry}
             for mask, entry in mask_values(sub, pictures, tags, "all" if kind == "stationary" else None)]
    interaction = []
    for record in records("interaction", optional=True):
        files = {}
        for key in ("band", "first_mask"):
            entry = record.get(key)
            files[key] = None if entry is None else checked(entry.get("file") if isinstance(entry, dict) else entry)
        interaction.append({"frame": _text(record.get("frame")), "method": _text(record.get("method")),
                            "star_version": _text(record.get("star_version")), **files})
    return frames, masks, interaction


def _integer(value):
    return value if type(value) is int else None


def _text(value):
    return value if isinstance(value, str) else None


def json_safe(value):
    """`value` with what a strict JSON reader refuses (NaN, infinities, lone surrogates) taken out."""
    if isinstance(value, str):
        return value.encode("utf-8", "replace").decode("utf-8")
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, dict):
        return {json_safe(k): json_safe(v) for k, v in value.items()}
    return [json_safe(v) for v in value] if isinstance(value, list) else value


class Commands:
    """What the commands do. GitHub is only asked by `list`, `decide` and `revise`, the last two only for uploads."""

    def __init__(self, env, runner=drain.run_command, opener=None, cache_dir=None, landing=None, run_pass=None,
                 log=None, lock_wait=LOCK_WAIT):
        self.env = env
        self.runner = runner
        self.opener = opener
        self.cache_dir = cache_dir or drain.CACHE_DIR
        self.landing = landing
        self.run_pass = run_pass or (lambda extra=None: run_drain_pass(env, extra))
        self.log = log or (lambda text: print(text, file=sys.stderr, flush=True))
        self.lock_wait = lock_wait
        self.repo = env.get("STAR_HORIZON_REPO") or drain.DEFAULT_REPO
        self.root = os.path.abspath(env.get("STAR_HORIZON_CORPUS") or drain.DEFAULT_ROOT)

    def check_root(self):
        if not os.path.isdir(os.path.join(self.root, "incoming")):
            raise drain.DrainError(f"horizon corpus not found: {self.root}/incoming does not exist")

    def github(self):
        return drain.GitHub(drain.keychain_token(self.runner), self.repo, self.opener)

    def make_landing(self):
        if self.landing is None:
            main = main_checkout(self.runner)
            self.landing = Landing(self.root, main, nightly_filer(main, self.root, self.env))
        return self.landing

    def reviewer(self, github=None, landing=None):
        return Reviewer(github, self.root, self.run_pass, landing)

    # ----------------------------------------------------------------------------------------- list

    def list(self):
        self.check_root()
        issues, error = {}, None
        try:
            for issue in self.github().issues():
                match = drain.TITLE.match(issue.get("title") or "")
                if match:
                    issues.setdefault(match.group(1), issue)
        except (drain.DrainError, OSError) as e:
            error = str(e)
            self.log(f"GitHub could not be asked: {error}")
        entries = []
        for name in sorted(os.listdir(os.path.join(self.root, "incoming"))):
            item = self.entry(name, issues, error)
            if item:
                entries.append(self.catalogued(name, item))
        entries.sort(key=lambda e: (e["created"] or "", e["id"]))
        return {"schema": 1, "github_error": error, "submissions": entries}

    def catalogued(self, name, item):
        """`entry` with what the catalogue says of it, as `list` gives it."""
        record = self.record(name, item["folder"])
        return {**item, "camera": record["camera"], "camera_source": record["camera_source"],
                "owner_notes": record["notes"]}

    def entry(self, name, issues, github_error):
        """What `list` says of incoming/<name>, or None when it is not a submission."""
        folder = os.path.join(self.root, "incoming", name)
        upload = bool(SID.match(name))
        if not (upload or FILE_SAFE.match(name)) or not drain.real_dir(folder):
            return None
        document = os.path.join(folder, "submission.json")
        try:
            with open(document, encoding="utf-8") as f:
                sub = json.load(f)
            if not isinstance(sub, dict):
                raise ValueError("not a JSON object")
        except (OSError, ValueError, RecursionError) as e:
            if not upload and not os.path.lexists(document):
                return None
            sub, broken = {}, f"submission.json cannot be read: {e}"
        else:
            broken = None
            if not upload and sub.get("source") != LOCAL_SOURCE:
                return None

        sequence = sub.get("sequence") if isinstance(sub.get("sequence"), dict) else {}
        review = os.path.join(folder, "review")
        pictures = sorted(p for p in os.listdir(review) if PICTURE.match(p)) if os.path.isdir(review) else []
        tags = clean_tags(sub.get("tags"))
        frames, masks, interaction = [], [], []
        if not broken:
            try:
                frames, masks, interaction = submission_files(folder, sub, pictures, tags)
            except ReviewError as e:
                broken = str(e)
        for mask in masks:
            # `ingest revise-mask` keeps the submitted mask there
            if os.path.isfile(os.path.join(folder, "masks-submitted", os.path.basename(mask["file"]))):
                mask["revised"] = True
        findings = read_findings(review)
        for record in findings["first_fit"]:
            line = first_fit_line(record)
            record["text"], record["bad"] = line if line else (None, False)
        problems = sub.get("import_problems")
        issue = issues.get(name) if upload else None

        why_not = broken
        if why_not is None and not os.path.isfile(os.path.join(review, "findings.json")):
            why_not = "the checks have not run (review/findings.json is missing)"
        if why_not is None and upload:
            if github_error is not None:
                why_not = "GitHub could not be reached, so an upload cannot be decided"
            elif issue is None or issue.get("state") != "open":
                why_not = "it has no open issue to carry the decision"
        if why_not is None and self.reviewer().in_corpus(name):
            why_not = "it is already in the corpus"

        return {
            "id": name,
            "origin": "github" if upload else "local",
            "folder": folder,
            "created": _text(sub.get("created")),
            "kind": _text(sequence.get("kind")),
            "sequence": _text(sequence.get("name")),
            "width": _integer(sequence.get("width")),
            "height": _integer(sequence.get("height")),
            "bit_depth": _integer(sequence.get("bit_depth")),
            "format": _text(sequence.get("format")),
            "frame_count": _integer(sequence.get("frame_count")),
            "precision": sub.get("precision") if sub.get("precision") in drain.PRECISIONS else None,
            "tags": tags,
            "notes": _text(sub.get("notes")) or "",
            "import_problems": [p if isinstance(p, str) else json.dumps(p) for p in problems]
                               if isinstance(problems, list) else [],
            "findings": findings,
            "frames": frames,
            "masks": masks,
            "interaction": interaction,
            "issue": issue["number"] if issue else None,
            "issue_url": f"https://github.com/{self.repo}/issues/{issue['number']}" if issue else None,
            "state": issue.get("state") if issue else None,
            "can_decide": why_not is None,
            "why_not": why_not,
        }

    # --------------------------------------------------------------------------------------- revise

    def revise(self, request):
        """{ok, message, output, submission} for {id, mask, from} or {id, mask, revert: true}; raises for a request
        that is refused. `submission` is the fresh `list` entry."""
        if not isinstance(request, dict):
            raise ReviewError("the request is not a JSON object")
        sid, mask = request.get("id"), request.get("mask")
        source, revert = request.get("from"), request.get("revert", False)
        if not isinstance(mask, str) or not mask.startswith("masks/"):
            raise ReviewError("the request names no mask in masks/")
        if revert not in (True, False) or (source is None) != revert:
            raise ReviewError("give either from, an image, or revert: true")
        if source is not None and not (isinstance(source, str) and os.path.isabs(source)):
            raise ReviewError("from is not an absolute path")
        self.check_root()
        unknown = ReviewError(f"{str(sid)[:200]!r} is not waiting for a decision here")
        if not isinstance(sid, str) or not FILE_SAFE.match(sid) or self.entry(sid, {}, None) is None:
            raise unknown
        upload = bool(SID.match(sid))
        github = self.github() if upload else None
        issues = {}
        with drain.drain_lock(self.cache_dir, self.lock_wait) as locked:
            if not locked:
                raise ReviewError("a drain pass is still running; try again when it has finished")
            if not drain.real_dir(os.path.join(self.root, "incoming", sid)):
                raise unknown
            if upload:
                # while the release exists, every pass compares the folder with it, and an edit would fail each one
                if github.draft_releases([sid]):
                    raise ReviewError(f"{sid} still has its draft release on GitHub: the drain has not finished "
                                      "with it; try again after the next pass")
                for issue in github.issues():
                    match = drain.TITLE.match(issue.get("title") or "")
                    if match:
                        issues.setdefault(match.group(1), issue)
            binary = drain.Bench(self.env, self.runner, self.cache_dir, self.log).path()
            arguments = ["--revert"] if revert else ["--from", source]
            output = drain.run_tool(self.runner, self.env,
                                    [binary, "ingest", "revise-mask", sid, "--mask", mask, *arguments,
                                     "--root", self.root], "ingest revise-mask")
            item = self.entry(sid, issues, None)
        verb = "Restored the submitted mask" if revert else "Saved the mask"
        return {"ok": True, "message": f"{verb} of {sid}.", "output": output.strip(),
                "submission": self.catalogued(sid, item) if item else None}

    # --------------------------------------------------------------------------- corpus and catalogue

    def record(self, sid, folder):
        """The catalogue record of `sid`, made from `folder` when it is missing."""
        catalog.ensure(self.root, sid, folder, self.log)
        return catalog.read(self.root, sid)

    def manifest_samples(self):
        """({id: sample} of origin/develop's manifest, as last fetched; why it could not be read or None)."""
        try:
            text = self.make_landing().git("show", f"origin/develop:{MANIFEST}")
            return {s["id"]: s for s in json.loads(text)["samples"]}, None
        except (ReviewError, drain.DrainError, OSError, subprocess.SubprocessError,
                ValueError, KeyError, TypeError) as e:
            self.log(f"origin/develop's manifest could not be read: {e}")
            return {}, str(e) or type(e).__name__

    def corpus(self):
        self.check_root()
        manifest, error = self.manifest_samples()
        samples = []
        for kind in KINDS:
            base = os.path.join(self.root, "corpus", kind)
            for name in sorted(os.listdir(base)) if os.path.isdir(base) else []:
                folder = os.path.join(base, name)
                if not name.startswith(".") and drain.real_dir(folder):
                    samples.append(self.sample(name, kind, folder, manifest.get(name)))
        samples.sort(key=lambda s: (s["created"] or "", s["id"]))
        return {"schema": 1, "manifest_error": error, "samples": samples}

    def sample(self, name, kind, folder, listed):
        """What `corpus` says of corpus/<kind>/<name>; `listed` is its manifest entry, or None. One that cannot be
        read still comes, with `error` saying why."""
        sub, frames, masks, interaction, reduced, error = {}, [], [], [], [], None
        try:
            with open(os.path.join(folder, "submission.json"), encoding="utf-8") as f:
                document = json.load(f)
            if not isinstance(document, dict):
                raise ValueError("not a JSON object")
            sub = document
            frames, masks, interaction = submission_files(folder, sub, [], clean_tags(sub.get("tags")))
        except (OSError, ValueError, RecursionError, ReviewError) as e:
            error = f"submission.json cannot be read: {e}"
        try:
            copies = os.path.join(folder, "frames-reduced")
            names = sorted(os.listdir(copies)) if os.path.isdir(copies) else []
            reduced = [f"frames-reduced/{n}" for n in names if safe_file(folder, f"frames-reduced/{n}")]
        except OSError as e:
            error = error or f"frames-reduced cannot be read: {e}"
        sequence = sub.get("sequence") if isinstance(sub.get("sequence"), dict) else {}
        # the manifest is what the gate scores; it may group a sample other than its submission.json does
        values = listed if listed is not None else sub
        record = self.record(name, folder)
        return {
            "id": name,
            "folder": folder,
            "kind": kind,
            "created": _text(sub.get("created")),
            "source": _text(sub.get("source")),
            "width": _integer(sequence.get("width")),
            "height": _integer(sequence.get("height")),
            "bit_depth": _integer(sequence.get("bit_depth")),
            "format": _text(sequence.get("format")),
            "frame_count": _integer(sequence.get("frame_count")),
            "precision": values.get("precision") if values.get("precision") in drain.PRECISIONS else None,
            "tags": clean_tags(values.get("tags")),
            "notes": _text(sub.get("notes")) or "",
            "scene_group": _text(values.get("scene_group")),
            "split": _text(listed.get("split")) if listed is not None else None,
            "in_manifest": listed is not None,
            "frames": frames,
            "reduced_frames": reduced,
            "masks": masks,
            "interaction": interaction,
            "camera": record["camera"],
            "camera_source": record["camera_source"],
            "owner_notes": record["notes"],
            "error": error,
        }

    def catalog_set(self, request):
        """{ok, message, output} for {id, camera, notes}; raises for a request that is refused."""
        if not isinstance(request, dict) or not {"id", "camera", "notes"} <= set(request):
            raise ReviewError("the request is not a JSON object with id, camera and notes")
        sid = request["id"]
        camera, notes = catalog.check(request["camera"], request["notes"])
        self.check_root()
        places = [("incoming",)] + [("corpus", kind) for kind in KINDS]
        folder = next((path for path in (os.path.join(self.root, *place, sid) for place in places)
                       if drain.real_dir(path)), None) if isinstance(sid, str) and FILE_SAFE.match(sid) else None
        if folder is None:
            raise ReviewError(f"{str(sid)[:200]!r} is neither in incoming/ nor in corpus/")
        catalog.ensure(self.root, sid, folder, self.log)  # so an unchanged camera keeps its source
        catalog.set_values(self.root, sid, camera, notes, confirmed=request.get("confirm_camera") is True)
        return {"ok": True, "message": f"Saved {sid}.", "output": ""}

    # --------------------------------------------------------------------------------------- decide

    def decide(self, request):
        """{ok, message, output} for one request; raises for one that cannot be carried out."""
        if not isinstance(request, dict):
            raise ReviewError("the request is not a JSON object")
        sid, decision = request.get("id"), request.get("decision")
        precision, frames = request.get("precision"), request.get("frames")
        tags = request.get("tags") if isinstance(request.get("tags"), list) else []
        if decision not in DECISIONS:
            raise ReviewError("decide accept or reject")
        self.check_root()
        unknown = ReviewError(f"{str(sid)[:200]!r} is not waiting for a decision here")
        if not isinstance(sid, str) or not FILE_SAFE.match(sid):
            raise unknown
        upload = bool(SID.match(sid))
        github, issues, error = None, {}, None
        if upload:
            github = self.github()
            for issue in github.issues():
                match = drain.TITLE.match(issue.get("title") or "")
                if match:
                    issues.setdefault(match.group(1), issue)
        item = self.entry(sid, issues, error)
        if item is None:
            raise unknown
        if not item["can_decide"]:
            raise ReviewError(f"{sid} cannot be decided: {item['why_not']}")
        if upload:
            landing = self.make_landing() if decision == "accept" else None
            result = self.reviewer(github, landing).decide(sid, decision, precision, tags, frames)
            return {key: result[key] for key in ("ok", "message", "output")}
        return self.decide_local(item, decision, precision, tags, frames)

    def decide_local(self, item, decision, precision, tags, frames):
        """A draft of the owner's: `ingest` directly, under the drain's lock so no pass builds or moves meanwhile."""
        sid = item["id"]
        details = None
        if decision == "accept":
            if frames is not None:
                moving = {"masks": item["masks"] if item["kind"] == "moving" else []}
                details = frame_details(moving, frames, precision)
                precision = "approximate" if any(f["precision"] == "approximate" for f in details) else "exact"
                tags = [t for f in details for t in f["tags"]]
            if precision not in drain.PRECISIONS:
                raise ReviewError("choose exact or approximate before accepting")
        landing = self.make_landing() if decision == "accept" else None
        with drain.drain_lock(self.cache_dir, self.lock_wait) as locked:
            if not locked:
                raise ReviewError("a drain pass is still running; try again when it has finished")
            folder = os.path.join(self.root, "incoming", sid)
            if not drain.real_dir(folder):
                raise ReviewError(f"{sid} is not waiting for a decision here")
            binary = drain.Bench(self.env, self.runner, self.cache_dir, self.log).path()
            staged = landing.stage() if landing else None
            path = drain.decision_path(self.root, sid)
            note = ""
            try:
                if decision == "reject":
                    arguments = ["reject", sid, "--reason", "rejected in review"]
                else:
                    arguments = ["accept", sid, "--precision", precision]
                    chosen = sorted(set(clean_tags(tags)))
                    if chosen:
                        arguments += ["--tags", ",".join(chosen)]
                    if details is not None:
                        write_atomically(path, (json.dumps({"frames": details}, indent=2) + "\n").encode())
                        arguments += ["--mask-details", path]
                    arguments += ["--manifest", staged[0]]
                output = drain.run_tool(self.runner, self.env, [binary, "ingest", *arguments, "--root", self.root],
                                        f"ingest {decision}")
                if decision == "reject":
                    catalog.remove(self.root, sid, self.log)
            finally:
                # no later pass retries a local decision, so nothing of it is left behind
                drain.remove_decision(self.root, sid)
                if staged:
                    note = land(landing, staged)
        ok = self.reviewer().in_corpus(sid) if decision == "accept" else not os.path.lexists(folder)
        verb = "Accepted" if decision == "accept" else "Rejected"
        return {"ok": ok, "output": output.strip(),
                "message": f"{verb} {sid}." + note if ok else f"ingest {decision} did not finish the job." + note}


def command_line(argv, env=None, runner=drain.run_command, stdin=None, stdout=None, **options):
    """The `--json` commands. Only the answer goes to `stdout`."""
    parser = argparse.ArgumentParser(prog="review.py")
    parser.add_argument("command", choices=COMMANDS)
    parser.add_argument("--json", action="store_true", required=True, help="the only output format")
    args = parser.parse_args(argv)
    env = dict(os.environ if env is None else env)
    stdin, stdout = stdin or sys.stdin, stdout or sys.stdout
    failures = (ReviewError, catalog.CatalogError, drain.DrainError, OSError, subprocess.SubprocessError, ValueError)
    code = 0
    with contextlib.redirect_stdout(sys.stderr):
        commands = Commands(env, runner, **options)
        if args.command in ("list", "corpus"):
            try:
                answer = commands.list() if args.command == "list" else commands.corpus()
            except failures as e:
                print(f"review failed: {e}", file=sys.stderr)
                return 1
        else:
            act = {"decide": commands.decide, "catalog-set": commands.catalog_set,
                   "revise": commands.revise}[args.command]
            try:
                answer = act(json.loads(stdin.read(MAX_REQUEST_BYTES)))
            except failures as e:
                first, _, rest = str(e).partition("\n")
                answer = {"ok": False, "message": first, "output": rest}
            code = 0 if answer["ok"] else 1
    stdout.write(json.dumps(json_safe(answer), allow_nan=False) + "\n")
    stdout.flush()
    return code


def main(argv=None, env=None, runner=drain.run_command):
    argv = sys.argv[1:] if argv is None else list(argv)
    if argv[:1] and argv[0] in COMMANDS:
        return command_line(argv, env, runner)
    parser = argparse.ArgumentParser(description="Review the downloaded horizon submissions in a browser.")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--open", action="store_true", help="start the page if needed and open the browser on it")
    parser.add_argument("--idle-exit", type=int, default=0, metavar="SECONDS",
                        help="stop after this long without a request (0: never)")
    args = parser.parse_args(argv)
    if args.open:
        return open_review(args.port)
    env = dict(os.environ if env is None else env)
    try:
        root = os.path.abspath(env.get("STAR_HORIZON_CORPUS") or drain.DEFAULT_ROOT)
        if not os.path.isdir(os.path.join(root, "incoming")):
            raise drain.DrainError(f"horizon corpus not found: {root}/incoming does not exist")
        repo = env.get("STAR_HORIZON_REPO") or drain.DEFAULT_REPO
        github = drain.GitHub(drain.keychain_token(runner), repo)
        main = main_checkout(runner)
    except drain.DrainError as e:
        print(f"review failed: {e}", file=sys.stderr)
        return 1
    token = secrets.token_urlsafe(24)
    landing = Landing(root, main, nightly_filer(main, root, env))
    reviewer = Reviewer(github, root, lambda extra=None: run_drain_pass(env, extra), landing)
    hosts = {f"127.0.0.1:{args.port}", f"localhost:{args.port}"}
    try:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(reviewer, repo, token, hosts))
    except OSError as e:
        print(f"review failed: port {args.port}: {e}", file=sys.stderr)
        return 1
    server.last_request = time.monotonic()
    if args.idle_exit > 0:
        watch_idle(server, reviewer, args.idle_exit)
    print(f"Reviewing horizon submissions at http://127.0.0.1:{args.port}/  (Ctrl-C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
