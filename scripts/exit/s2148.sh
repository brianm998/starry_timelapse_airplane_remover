#!/usr/bin/env bash
# s2148 exit check for task #2124: the two feature files hold the new steps and the generated sources agree.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(git rev-parse --show-toplevel)"
f=gherkin/features
grep -q '"outlier.window.count" stops saying "Information about 18 outlier groups"' $f/uiOutlierWindowRows.feature
! grep -q 'holds the number 16' $f/uiOutlierWindowRows.feature
[ "$(grep -c '"multichoice.summary" is not shown' $f/uiMultiChoiceOtherFrames.feature)" -ge 2 ]
gherkin/generate.sh
git diff --exit-code -- gherkin star-desktop/src/gherkinTest
echo ok
