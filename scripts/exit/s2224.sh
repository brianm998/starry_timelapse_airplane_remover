#!/usr/bin/env bash
# s2224 exit check for task #2185: the desktop ui shard's two reds on develop (uiMultiChoiceOtherFrames, uiOutlierWindowRows).
# Greps the harness and feature changes, then regenerates the Gherkin sources and requires them unchanged. No GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
fail() { echo "s2224: $*" >&2; exit 1; }
f=gherkin/features/uiOutlierWindowRows.feature
grep -q 'holds the number' "$f" && fail "$f still pins a count"
grep -q 'stops saying what I noted' "$f" || fail "$f does not use the noted count"
grep -q '"idStopsSayingNoted"' gherkin/steps.json || fail "steps.json lacks idStopsSayingNoted"
grep -q '\.idStopsSayingNoted:' gui/starUITests/GuiFeatureRunner.swift || fail "GuiFeatureRunner lacks idStopsSayingNoted"
d=star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/DesktopFeatureRunner.kt
grep -q 'StepAction.ID_STOPS_SAYING_NOTED to' "$d" || fail "DesktopFeatureRunner lacks ID_STOPS_SAYING_NOTED"
grep -q 'keyHostFocus?.requestFocus()' "$d" || fail "DesktopFeatureRunner does not refocus KeyHost"
gherkin/generate.sh
git diff --exit-code -- gherkin || fail "generated Gherkin sources differ from the features"
echo S2224-OK
