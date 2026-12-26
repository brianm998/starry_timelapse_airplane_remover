#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Seed a package's SwiftPM scratch directory with the bare repositories of its remote dependencies,
# taken from this machine's SwiftPM cache. Where https is refused (task sessions), a fresh scratch
# directory cannot clone them, and a committed Package.resolved alone is not enough; with the
# repositories in place `swift ... --skip-update` needs no network (docs/decisions/1425).
#
# usage: seed-swiftpm.sh <package-dir> [scratch-dir]     (scratch-dir defaults to <package-dir>/.build)
# STAR_SWIFTPM_CACHE overrides the cache's repositories directory. A pin that cache lacks is then looked up
# in the node's artifacts directory (STAR_ARTIFACTS, else /Volumes/rp/git/star-artifacts) under
# swiftpm/repositories, as link-artifacts.sh falls back there: a MASON node's user has no cache of its own
# (docs/decisions/1129, "SwiftPM on a node").
# Only missing repositories are copied. No cache, or no cached copy of a pin, is not a failure: SwiftPM
# can still fetch where that is allowed. A missing Package.resolved or a failed copy is one.
set -euo pipefail
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: seed-swiftpm.sh <package-dir> [scratch-dir]" >&2
  exit 2
fi
cache=${STAR_SWIFTPM_CACHE:-$HOME/Library/Caches/org.swift.swiftpm/repositories}
node_cache=${STAR_ARTIFACTS:-/Volumes/rp/git/star-artifacts}/swiftpm/repositories
exec python3 - "$1/Package.resolved" "$cache" "${2:-$1/.build}/repositories" "$node_cache" <<'PY'
import json, os, shutil, subprocess, sys, tempfile

resolved, cache, dest, node_cache = sys.argv[1:]
if not os.path.isfile(resolved):
    sys.exit(f"seed-swiftpm: {resolved} does not exist")
with open(resolved) as f:
    wanted = [pin["location"] for pin in json.load(f)["pins"]]

cached = {}  # origin url -> (cache directory, directory name in it); the first cache wins
for where in (cache, node_cache):
    for name in sorted(os.listdir(where)) if os.path.isdir(where) else []:
        config = os.path.join(where, name, "config")
        if os.path.isfile(config):
            url = subprocess.run(["git", "config", "-f", config, "remote.origin.url"], capture_output=True, text=True)
            cached.setdefault(url.stdout.strip(), (where, name))

for url in wanted:
    found = cached.get(url)
    if found is None:
        print(f"seed-swiftpm: {url} is not in {cache} or {node_cache}; leaving it to SwiftPM")
        continue
    where, name = found
    target = os.path.join(dest, name)
    if os.path.exists(target):
        continue
    os.makedirs(dest, exist_ok=True)
    # Copy beside the target and rename, so an interrupted copy never looks like a repository.
    tmp = tempfile.mkdtemp(prefix=".seed-", dir=dest)
    try:
        # Lock files are skipped: another git or SwiftPM process using the cache creates and removes them
        # mid-copy, which fails copytree, and a copied lock would be stale here.
        shutil.copytree(os.path.join(where, name), tmp, symlinks=True, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns("*.lock"))
        os.rename(tmp, target)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"seed-swiftpm: copied {name}")
PY
