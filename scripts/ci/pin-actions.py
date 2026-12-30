#!/usr/bin/env python3
"""Keep every third-party `uses:` in .github/workflows and .github/actions pinned to a full commit SHA,
and every workflow bounded: a time limit on each job and a top-level `permissions:`.

  --check   exit 1 and list each `uses:` that is not `./...` or `owner/repo[/path]@<40 hex>`, each job
            without `timeout-minutes` (a job that calls a reusable workflow cannot have one) and each
            workflow without top-level `permissions:`
  --pin     resolve each `owner/repo@ref` with `gh api` and rewrite it as `@<sha> # <ref>`
            (`# was @main, pinned <date>` for moving refs). Updating pins = re-run --pin
            against the new refs.
"""
import datetime
import glob
import os
import re
import subprocess
import sys

USES = re.compile(r"^(?P<head>\s*(?:-\s+)?uses:\s*)(?P<spec>[^\s#]+)(?P<tail>\s*(?:#.*)?)$")
SHA = re.compile(r"^[0-9a-f]{40}$")
MOVING = {"latest", "main", "master", "stable", "develop"}
# a mapping key: its indent, its name
KEY = re.compile(r"^(?P<indent> *)(?P<key>[\w-]+):(?:\s|$)")


def split_spec(spec):
    name, _, ref = spec.partition("@")
    return name, ref


def is_pinned(spec):
    if spec.startswith("./"):
        return True
    name, ref = split_spec(spec)
    return bool(ref) and bool(SHA.match(ref))


def workflow_files(root):
    return sorted(glob.glob(os.path.join(root, ".github", "workflows", "*.y*ml")))


def action_files(root):
    return sorted(glob.glob(os.path.join(root, ".github", "actions", "**", "action.y*ml"), recursive=True))


def jobs(lines):
    """(line number, name, job-level keys) of each job of a block-style workflow."""
    found = []
    inside = False
    job_indent = key_indent = None
    for n, line in enumerate(lines, 1):
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        indent = len(line) - len(line.lstrip(" "))
        if indent == 0:
            inside = line.startswith("jobs:")
            job_indent = None
            continue
        if not inside:
            continue
        m = KEY.match(line)
        job_indent = job_indent or indent
        if indent == job_indent:
            if m:
                found.append((n, m.group("key"), set()))
                key_indent = None
        elif found:
            key_indent = key_indent or indent
            if m and indent == key_indent:
                found[-1][2].add(m.group("key"))
    return found


def check(root):
    bad = []
    workflows = workflow_files(root)
    for path in workflows + action_files(root):
        name = os.path.relpath(path, root)
        with open(path) as f:
            lines = f.read().split("\n")
        for n, line in enumerate(lines, 1):
            m = USES.match(line)
            if m and not is_pinned(m.group("spec").strip("'\"")):
                bad.append(f"unpinned: {name}:{n}: {m.group('spec')}")
        if path not in workflows:
            continue
        if not any(line.startswith("permissions:") for line in lines):
            bad.append(f"no top-level permissions: {name}")
        for n, job, keys in jobs(lines):
            if not keys & {"timeout-minutes", "uses"}:
                bad.append(f"no timeout-minutes: {name}:{n}: {job}")
    for b in bad:
        print(b)
    return 1 if bad else 0


def gh_resolve(owner_repo, ref):
    repo = "/".join(owner_repo.split("/")[:2])
    out = subprocess.run(
        ["gh", "api", f"repos/{repo}/commits/{ref}", "--jq", ".sha"],
        check=True, capture_output=True, text=True,
    )
    return out.stdout.strip()


def pin_text(text, resolve, today):
    cache = {}
    out = []
    for line in text.split("\n"):
        m = USES.match(line)
        if m:
            spec = m.group("spec").strip("'\"")
            if not is_pinned(spec):
                name, ref = split_spec(spec)
                key = (name, ref)
                if key not in cache:
                    cache[key] = resolve(name, ref)
                comment = f"was @{ref}, pinned {today}" if ref in MOVING else ref
                line = f"{m.group('head')}{name}@{cache[key]} # {comment}"
        out.append(line)
    return "\n".join(out)


def pin(root, resolve=gh_resolve, today=None):
    today = today or datetime.date.today().isoformat()
    for path in workflow_files(root) + action_files(root):
        with open(path) as f:
            text = f.read()
        new = pin_text(text, resolve, today)
        if new != text:
            with open(path, "w") as f:
                f.write(new)


def main(argv):
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    root = os.path.normpath(root)
    if argv[1:] == ["--check"]:
        return check(root)
    if argv[1:] == ["--pin"]:
        pin(root)
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
