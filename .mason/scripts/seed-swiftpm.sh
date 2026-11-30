#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Seed a package's SwiftPM scratch directory with the bare repositories of its remote dependencies,
# taken from this machine's SwiftPM cache. Where https is refused (task sessions), a fresh scratch
# directory cannot clone them, and a committed Package.resolved alone is not enough; with the
# repositories in place `swift ... --skip-update` needs no network (docs/decisions/1425).
#
# usage: seed-swiftpm.sh <package-dir> [scratch-dir]     (scratch-dir defaults to <package-dir>/.build)
# STAR_SWIFTPM_CACHE overrides the cache's repositories directory.
# Only missing repositories are copied. No cache, or no cached copy of a pin, is not a failure: SwiftPM
# can still fetch where that is allowed. A missing Package.resolved or a failed copy is one.
set -euo pipefail
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: seed-swiftpm.sh <package-dir> [scratch-dir]" >&2
  exit 2
fi
cache=${STAR_SWIFTPM_CACHE:-$HOME/Library/Caches/org.swift.swiftpm/repositories}
exec python3 - "$1/Package.resolved" "$cache" "${2:-$1/.build}/repositories" <<'PY'
import json, os, shutil, subprocess, sys, tempfile

resolved, cache, dest = sys.argv[1:]
if not os.path.isfile(resolved):
    sys.exit(f"seed-swiftpm: {resolved} does not exist")
with open(resolved) as f:
    wanted = [pin["location"] for pin in json.load(f)["pins"]]

cached = {}  # origin url -> directory name in the cache
for name in sorted(os.listdir(cache)) if os.path.isdir(cache) else []:
    config = os.path.join(cache, name, "config")
    if os.path.isfile(config):
        url = subprocess.run(["git", "config", "-f", config, "remote.origin.url"], capture_output=True, text=True)
        cached.setdefault(url.stdout.strip(), name)

for url in wanted:
    name = cached.get(url)
    if name is None:
        print(f"seed-swiftpm: {url} is not in {cache}; leaving it to SwiftPM")
        continue
    target = os.path.join(dest, name)
    if os.path.exists(target):
        continue
    os.makedirs(dest, exist_ok=True)
    # Copy beside the target and rename, so an interrupted copy never looks like a repository.
    tmp = tempfile.mkdtemp(prefix=".seed-", dir=dest)
    try:
        shutil.copytree(os.path.join(cache, name), tmp, symlinks=True, dirs_exist_ok=True)
        os.rename(tmp, target)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"seed-swiftpm: copied {name}")
PY
