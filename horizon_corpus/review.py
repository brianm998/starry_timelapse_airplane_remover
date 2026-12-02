#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Review the horizon submissions the drain has downloaded, in a browser on this Mac (README.md in this folder).

    python3 horizon_corpus/review.py [--port 8765]

It serves one page on 127.0.0.1 listing every `incoming/<id>/` folder with its overlay pictures, metadata and
the issue it belongs to. Accept or Reject does what labelling the issue does, without the GitHub web page: it adds
the labels (`precision:*`, `tag:*`, then `accepted`, or `rejected`) with the drain's token and runs one drain
pass, which ingests or rejects the sample, comments on the issue and closes it. There is one code path for both.

It never opens a browser by itself. Only this Mac can reach it, and a POST needs the token printed in the page.
Standard library only, Python 3.9 or newer.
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
import urllib.parse

import drain

HERE = os.path.dirname(os.path.abspath(__file__))
SID = re.compile(r"^[0-9a-f]{16}$")
PICTURE = re.compile(r"^[A-Za-z0-9_.-]{1,100}\.png$")
TAG = re.compile(r"^[a-z0-9_]{1,40}$")
#: The scene tags the app offers (HorizonSubmissionPrompt.tags); a submission's own tags are offered too.
TAGS = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
        "lit_foreground", "dark_foreground", "water", "city_lights"]
DECISIONS = ("accept", "reject")


class ReviewError(Exception):
    """A request that cannot be carried out; the text is shown to the reviewer."""


def run_drain_pass(env):
    """One drain pass in a child process; returns (exit code, its output)."""
    done = subprocess.run([sys.executable, os.path.join(HERE, "drain.py")], env=env, capture_output=True,
                          text=True, timeout=3 * 3600)
    return done.returncode, (done.stdout + done.stderr).strip()


class Reviewer:
    def __init__(self, github, root, run_pass):
        self.github = github
        self.root = root
        self.run_pass = run_pass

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

    def decide(self, sid, decision, precision=None, tags=()):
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
        if decision == "accept":
            if precision not in drain.PRECISIONS:
                raise ReviewError("choose exact or approximate before accepting")
            chosen = sorted({t for t in tags if isinstance(t, str) and TAG.match(t)})
            # the other labels first, so that a pass cannot run between them and `accepted`
            self.github.add_labels(number, [f"precision:{precision}"] + [f"tag:{t}" for t in chosen])
            self.github.add_labels(number, ["accepted"])
        else:
            self.github.add_labels(number, ["rejected"])
        code, output = self.run_pass()
        done = self.in_corpus(sid) if decision == "accept" else not os.path.lexists(self.incoming(sid))
        return {"ok": code == 0 and done, "issue": number, "output": output,
                "message": ("Accepted" if decision == "accept" else "Rejected") + f" {sid}."
                           if code == 0 and done else
                           "The labels are on the issue, but the drain pass did not finish the job; "
                           "see its output. The next hourly pass will try again."}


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
            f'<div class="pics">{pics}</div>{notes}'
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
            path = urllib.parse.urlsplit(self.path).path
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
            if not secrets.compare_digest(self.headers.get("X-Review-Token") or "", token):
                return self.reply(403, json.dumps({"error": "bad token: reload the page"}), "application/json")
            try:
                length = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(min(length, 100_000)))
                if not isinstance(body, dict):
                    raise ValueError
            except ValueError:
                return self.reply(400, json.dumps({"error": "bad request"}), "application/json")
            try:
                result = reviewer.decide(body.get("id"), body.get("decision"), body.get("precision"),
                                         body.get("tags") if isinstance(body.get("tags"), list) else [])
                return self.reply(200, json.dumps(result), "application/json")
            except ReviewError as e:
                return self.reply(400, json.dumps({"error": str(e)}), "application/json")
            except (drain.DrainError, OSError, subprocess.SubprocessError) as e:
                return self.reply(502, json.dumps({"error": f"failed: {e}"}), "application/json")

    return Handler


def main(argv=None, env=None, runner=drain.run_command):
    parser = argparse.ArgumentParser(description="Review the downloaded horizon submissions in a browser.")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args(argv)
    env = dict(os.environ if env is None else env)
    try:
        root = os.path.abspath(env.get("STAR_HORIZON_CORPUS") or drain.DEFAULT_ROOT)
        if not os.path.isdir(os.path.join(root, "incoming")):
            raise drain.DrainError(f"horizon corpus not found: {root}/incoming does not exist")
        repo = env.get("STAR_HORIZON_REPO") or drain.DEFAULT_REPO
        github = drain.GitHub(drain.keychain_token(runner), repo)
    except drain.DrainError as e:
        print(f"review failed: {e}", file=sys.stderr)
        return 1
    token = secrets.token_urlsafe(24)
    reviewer = Reviewer(github, root, lambda: run_drain_pass(env))
    hosts = {f"127.0.0.1:{args.port}", f"localhost:{args.port}"}
    server = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(reviewer, repo, token, hosts))
    print(f"Reviewing horizon submissions at http://127.0.0.1:{args.port}/  (Ctrl-C to stop)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
