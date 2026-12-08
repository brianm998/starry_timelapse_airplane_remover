#!/usr/bin/env bash
# s2133 exit check for task #2110: in CI mode ensure-decision-trees-debug.sh trusts a restored library; locally it rebuilds.
set -euo pipefail
src="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/.mason/scripts" "$tmp/StarDecisionTrees/Sources" "$tmp/StarDecisionTrees/lib/debug/macos" "$tmp/StarDecisionTrees/include/debug/macos"
cp "$src/.mason/scripts/ensure-decision-trees-debug.sh" "$tmp/.mason/scripts/"
cd "$tmp/StarDecisionTrees"
touch lib/debug/macos/libStarDecisionTrees.a include/debug/macos/StarDecisionTrees.swiftmodule
sleep 1
touch Package.swift makeList.pl Sources/a.swift
printf '#!/bin/bash\necho FAKEBUILD\n' > build_debug_lib.sh; chmod +x build_debug_lib.sh
[ "$(uname -s)" = Darwin ] || { echo "s2133 skipped: not macOS"; exit 0; }
ci=$(GITHUB_ACTIONS=true bash ../.mason/scripts/ensure-decision-trees-debug.sh); echo "$ci" | grep -q "up to date" || { echo FAIL ci; exit 1; }
loc=$(env -u GITHUB_ACTIONS bash ../.mason/scripts/ensure-decision-trees-debug.sh); echo "$loc" | grep -q "rebuilding" || { echo FAIL local; exit 1; }
echo "s2133 OK"
