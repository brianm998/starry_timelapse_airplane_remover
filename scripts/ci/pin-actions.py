#!/usr/bin/env python3
"""Keep every third-party `uses:` in .github/workflows pinned to a full commit SHA.

  --check   exit 1 and list each `uses:` that is not `./...` or `owner/repo[/path]@<40 hex>`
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


def split_spec(spec):
    name, _, ref = spec.partition("@")
    return name, ref


def is_pinned(spec):
    if spec.startswith("./"):
        return True
    name, ref = split_spec(spec)
    return bool(ref) and bool(SHA.match(ref))


def workflow_files(root):
    return sorted(glob.glob(os.path.join(root, ".github", "workflows", "*.yml")))


def check(root):
    bad = []
    for path in workflow_files(root):
        with open(path) as f:
            for n, line in enumerate(f, 1):
                m = USES.match(line.rstrip("\n"))
                if m and not is_pinned(m.group("spec").strip("'\"")):
                    bad.append(f"{os.path.relpath(path, root)}:{n}: {m.group('spec')}")
    for b in bad:
        print("unpinned:", b)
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
    for path in workflow_files(root):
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
