#!/usr/bin/env bash
# s3987 exit check for task #3835: both Linux .debs declare the shared libraries of the binaries they ship.
# Needs no dpkg, binutils or build.
set -euo pipefail
cd "$(dirname "$0")/../.."

bash scripts/test_deb_shlib_depends.sh
bash scripts/exit/s3794.sh
bash -n scripts/deb-shlib-depends.sh
for f in release_linux.sh star-desktop/packaging/fix-deb-modes.sh; do
    bash -n "$f"
    grep -q 'deb-shlib-depends\.sh' "$f" || { echo "FAIL: $f does not derive the library Depends"; exit 1; }
done
echo "s3987 OK"
