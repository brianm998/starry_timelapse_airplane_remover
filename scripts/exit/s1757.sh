#!/usr/bin/env bash
# s1757 exit check for task #1966: the outlier-window feature is wired in both clients and the id is registered.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(git rev-parse --show-toplevel)"
test -f gherkin/features/uiOutlierWindowRows.feature
grep -q '"outlier.window.count"' gherkin/ui/ids.json
grep -rq 'outlier.window.count' gui/star/OutlierGroupTable.swift
grep -rq 'outlier.window.count' star-desktop/src/main/kotlin/com/star/desktop/ui/windows/OutlierWindowView.kt
if git ls-files -s | grep -q '^120000.*star-desktop/\(opencv\|StarDecisionTrees\|external_binaries\)'; then
  echo "FAIL: machine-specific artifact symlinks are tracked"; exit 1
fi
echo "s1757 OK"
