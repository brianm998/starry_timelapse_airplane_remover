#!/usr/bin/env bash
# s3794 exit check for task #3720: both Linux .debs take their libc6 floor from the binaries they ship.
# Needs no dpkg, binutils or build.
set -euo pipefail
cd "$(dirname "$0")/../.."

bash scripts/test_deb_glibc_floor.sh
for f in release_linux.sh star-desktop/packaging/fix-deb-modes.sh; do
    bash -n "$f"
    if grep -q '2\.17' "$f"; then echo "FAIL: $f hard-codes a glibc version"; exit 1; fi
    grep -q 'deb-glibc-floor\.sh' "$f" || { echo "FAIL: $f does not derive the floor"; exit 1; }
done
echo "s3794 OK"
