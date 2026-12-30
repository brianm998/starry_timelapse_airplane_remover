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
"""

from __future__ import annotations

import argparse
import html
import http.server
import json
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


class ReviewError(Exception):
    """A request that cannot be carried out; the text is shown to the reviewer."""


MANIFEST = "horizon_test_bench/corpus/manifest.json"


def run_drain_pass(env, extra=None):
    """One drain pass in a child process; returns (exit code, its output). `extra` is added to its environment."""
    done = subprocess.run([sys.executable, os.path.join(HERE, "drain.py")], env={**env, **(extra or {})},
                          capture_output=True, text=True, timeout=3 * 3600)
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
                   for kind in ("stationary", "moving") for name in (sid, f"upload-{sid}"))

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
        note = ""
        if staged:
            ids = self.landing.collect(*staged)
            if ids:
                try:
                    task = self.landing.file_task(ids)
                    note = (f" MASON task #{task} lands its manifest entry and baseline." if task
                            else " Its landing task is already open.")
                except Exception as e:  # mason down, a bad state file: the entries are kept for the nightly run
                    note = (f" Its manifest entry is kept in {self.landing.entries_dir}, but the landing task could "
                            f"not be filed ({e}).")
        return {"ok": ok, "issue": number, "output": output,
                "message": (("Accepted" if decision == "accept" else "Rejected") + f" {sid}." + note) if ok else
                           "The labels are on the issue, but the drain pass did not finish the job; "
                           "see its output. The next hourly pass will try again." + note}


def clean_tags(value):
    return [t for t in value if isinstance(t, str) and TAG.match(t)] if isinstance(value, list) else []


def mask_entries(sub, kind, pictures, sample_tags):
    """One entry per mask of a moving submission, in the submission's order: the frame it applies to, the picture
    `ingest review` drew of it ("" when there is none) and the precision and tags it would be accepted with."""
    masks = sub.get("masks")
    if kind != "moving" or not isinstance(masks, list):
        return []
    files = {}
    for frame in sub.get("frames") if isinstance(sub.get("frames"), list) else []:
        if isinstance(frame, dict) and isinstance(frame.get("file"), str):
            name = frame.get("name") if isinstance(frame.get("name"), str) else os.path.basename(frame["file"])
            files.setdefault(name, frame["file"])
    fallback = sub.get("precision") if sub.get("precision") in drain.PRECISIONS else ""
    out, used = [], set()
    for index, mask in enumerate(masks):
        if not isinstance(mask, dict) or not isinstance(mask.get("applies_to"), str):
            continue
        applies_to = mask["applies_to"]
        file = files.get(applies_to) or (next(iter(files.values()), None) if applies_to == "all" else None)
        picture = ""
        if file:
            # as IngestReview names them: the frame's stem, with the mask's position when that is taken
            stem = os.path.splitext(os.path.basename(file))[0]
            if stem in used:
                stem += f"-mask{index}"
            used.add(stem)
            picture = stem + ".png" if stem + ".png" in pictures else ""
        out.append({
            "applies_to": applies_to,
            "picture": picture,
            "precision": mask["precision"] if mask.get("precision") in drain.PRECISIONS else fallback,
            "tags": clean_tags(mask["tags"]) if isinstance(mask.get("tags"), list) else list(sample_tags),
        })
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


def main(argv=None, env=None, runner=drain.run_command):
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
