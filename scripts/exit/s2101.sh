#!/usr/bin/env bash
# s2101 exit check for task #2079: gui-prepare.sh strips StarIcon on a hosted runner older than macOS 26 and
# otherwise leaves the pbxproj alone. No xcodebuild.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/.mason/scripts" "$tmp/scripts/ci" "$tmp/gui/star.xcodeproj"
cp "$root/.mason/scripts/gui-prepare.sh" "$tmp/.mason/scripts/"
cp "$root/scripts/ci/strip-app-icon.sh" "$tmp/scripts/ci/"
cp "$root/gui/star.xcodeproj/project.pbxproj" "$tmp/gui/star.xcodeproj/"
printf '#!/bin/bash\nexit 0\n' > "$tmp/.mason/scripts/link-artifacts.sh"
cp "$tmp/.mason/scripts/link-artifacts.sh" "$tmp/.mason/scripts/ensure-decision-trees-debug.sh"
chmod +x "$tmp"/.mason/scripts/*.sh
orig="$tmp/orig.pbxproj"; cp "$tmp/gui/star.xcodeproj/project.pbxproj" "$orig"
p="$tmp/gui/star.xcodeproj/project.pbxproj"

env -u GITHUB_ACTIONS bash "$tmp/.mason/scripts/gui-prepare.sh" >/dev/null 2>&1
cmp "$orig" "$p" || { echo "FAIL: pbxproj changed outside GitHub Actions"; exit 1; }

major="$(/usr/bin/sw_vers -productVersion | cut -d. -f1 || echo 0)"
if [ "$major" -lt 26 ]; then
  out="$(GITHUB_ACTIONS=true bash "$tmp/.mason/scripts/gui-prepare.sh" 2>/dev/null)"
  [ "$(grep -c StarIcon "$p" || true)" = 0 ] || { echo "FAIL: StarIcon remains"; exit 1; }
  if [ -n "$out" ] && echo "$out" | grep -qv '^EXCLUDED_SOURCE_FILE_NAMES='; then echo "FAIL: stdout has other lines"; exit 1; fi
  GITHUB_ACTIONS=true bash "$tmp/.mason/scripts/gui-prepare.sh" >/dev/null 2>&1 || { echo "FAIL: not idempotent"; exit 1; }
else
  echo "macOS $major >= 26: strip case skipped"
fi
echo "s2101 OK"
