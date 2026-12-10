#!/usr/bin/env bash
# s2223 exit check for task #2184: the desktop Gherkin host gives keys back to its key handler when nothing is focused,
# and uiOutlierWindowRows pins no outlier count. Greps only; no build, no star run.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: $*"; exit 1; }
F=gherkin/features/uiOutlierWindowRows.feature
R=star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/DesktopFeatureRunner.kt
[ "$(grep -c 'holds the number' "$F" || true)" = 0 ] || fail "$F still pins a count"
grep -q 'Information about 18' "$F" && fail "$F still names frame 0's macOS count"
grep -q '"idStopsSayingNoted"' gherkin/steps.json || fail "steps.json has no idStopsSayingNoted"
grep -q 'idStopsSayingNoted' gui/starUITests/GuiFeatureRunner.swift || fail "the gui runner does not implement idStopsSayingNoted"
grep -q 'ID_STOPS_SAYING_NOTED' "$R" || fail "the desktop runner does not implement ID_STOPS_SAYING_NOTED"
grep -q 'isFocused()' "$R" || fail "pressKey does not check for a focused node"
grep -q 'hostFocus.requestFocus()' "$R" || fail "pressKey does not request the host's focus"
grep -q 'idStopsSayingNoted' gherkin/StarGherkin/Sources/StarGherkinKernel/Generated/StepAction.generated.swift || fail "generated Swift StepAction is stale"
grep -q 'ID_STOPS_SAYING_NOTED' star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/generated/StepAction.kt || fail "generated Kotlin StepAction is stale"
echo "s2223 OK"
