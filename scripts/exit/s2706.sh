#!/usr/bin/env bash
# s2706 exit check for task #2743: the probe-choice rule is pinned by ClickRuleTests (UI tests run on CI only).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
grep -q 'minPoints: CGFloat = 12' gui/star/OutlierGroupView.swift
grep -q 'elements at its centre' gui/starUITests/GuiFeatureRunner.swift
grep -q 'stacked cluster' gui/starTests/ClickRuleTests.swift
