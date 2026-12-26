#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exit check for docs/stages/s4074.md: seed-swiftpm.sh leaves the cache's lock files out of its copy.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

repo=$tmp/cache/dep-abc
git init --quiet --bare "$repo"
git config -f "$repo/config" remote.origin.url https://example.invalid/dep
# Unreadable locks fail a copy every time, as a lock that vanishes mid-copy does now and then.
mkdir -p "$repo/refs/heads"
touch "$repo/HEAD.lock" "$repo/refs/heads/main.lock"
chmod 000 "$repo/HEAD.lock" "$repo/refs/heads/main.lock"
mkdir "$tmp/pkg"
echo '{"pins":[{"location":"https://example.invalid/dep"}]}' > "$tmp/pkg/Package.resolved"

STAR_SWIFTPM_CACHE="$tmp/cache" STAR_ARTIFACTS="$tmp/none" \
  bash .mason/scripts/seed-swiftpm.sh "$tmp/pkg" "$tmp/scratch"

fail() { echo "s4074: $1" >&2; exit 1; }
seeded=$tmp/scratch/repositories
[ -f "$seeded/dep-abc/HEAD" ] || fail "the seeded repository has no HEAD"
[ -f "$seeded/dep-abc/config" ] || fail "the seeded repository has no config"
[ -z "$(find "$tmp/scratch" -name '*.lock')" ] || fail "a lock file was copied"
[ -z "$(find "$seeded" -name '.seed-*')" ] || fail "a temp directory was left behind"
[ -e "$repo/HEAD.lock" ] && [ -e "$repo/refs/heads/main.lock" ] || fail "the cache's locks were touched"
echo "s4074 OK"
