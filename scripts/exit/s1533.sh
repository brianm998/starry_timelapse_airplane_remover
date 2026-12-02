#!/usr/bin/env bash
# s1533 exit check for task #1536: the merged duplicate tests are gone and their helpers live once.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
[ ! -e daemon/Tests/StarDaemonTests/WarningPassingConditionTests.swift ] || { echo "FAIL: WarningPassingConditionTests still there"; exit 1; }
[ ! -e gui/starTests/OutlierColumnsTests.swift ] || { echo "FAIL: OutlierColumnsTests still there"; exit 1; }
if grep -rn OutlierColumnsTests gui gherkin star-desktop >/dev/null; then echo "FAIL: stale OutlierColumnsTests reference"; exit 1; fi
n="$(grep -ln deletingLastPathComponent cli/Tests/starTests/*.swift | wc -l | tr -d ' ')"
[ "$n" = 1 ] || { echo "FAIL: $n cli test files locate sources"; exit 1; }
echo "s1533 OK"
