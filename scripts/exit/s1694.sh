#!/usr/bin/env bash
# s1694 exit check for task #1729: the processing wait draws nothing. Static check; the real proof is the
# windows-2022 Gherkin/desktop shard 1 on CI (no RENDER WEDGE, four features pass).
set -euo pipefail
f=star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/DesktopFeatureRunner.kt
body="$(sed -n '/private fun waitForProcessing(/,/^    }$/p' "$f")"
[ -n "$body" ] || { echo "FAIL: waitForProcessing missing"; exit 1; }
if echo "$body" | grep -qE 'waitUntil|fetchSemanticsNodes|waitFor\('; then echo "FAIL: waitForProcessing renders"; exit 1; fi
echo "$body" | grep -q 'autoAdvance = false' || { echo "FAIL: clock not held"; exit 1; }
echo "s1694 OK (CI-only verification still due)"
