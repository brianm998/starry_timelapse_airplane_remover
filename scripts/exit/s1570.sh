#!/usr/bin/env bash
# s1570 exit check for task #1578: the render-wedge detector consults the waitFor poll time and the dump is flushed before halt.
set -euo pipefail
f=star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/DesktopFeatureRunner.kt
grep -q 'lastPollNs > drawSinceNs' "$f" || { echo "FAIL: renderWedged ignores the poll time"; exit 1; }
grep -q 'watchdog?.polled()' "$f" || { echo "FAIL: waitFor does not report polls"; exit 1; }
grep -q 'System.err.flush()' "$f" || { echo "FAIL: wedge branch does not flush stderr"; exit 1; }
echo "s1570 OK"
