#!/usr/bin/env bash
# s2703 exit check for task #2740: uiOutlierWindowRows no longer compares the two frames' counts.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
fail() { echo "s2703: $*" >&2; exit 1; }
for f in gherkin/features/uiOutlierWindowRows.feature \
  gherkin/StarGherkin/Sources/StarGherkinKernel/Generated/Features.generated.swift \
  star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/generated/Features.kt; do
  :
done
grep -q 'stops saying what I noted' gherkin/features/uiOutlierWindowRows.feature && fail "feature still compares counts"
grep -q 'outlierWindowGroupIds' star-desktop/src/main/kotlin/com/star/desktop/ui/windows/OutlierWindowView.kt || fail "helper missing"
test -f star-desktop/src/test/kotlin/com/star/desktop/ui/windows/OutlierWindowRowsTest.kt || fail "test missing"
gherkin/generate.sh
git diff --exit-code -- gherkin || fail "generated Gherkin sources differ from the features"
echo S2703-OK
