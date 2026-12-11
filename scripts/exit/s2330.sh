#!/bin/bash
# Exit check for s2330 (task #2293): uiReprocessNonContiguous holds its run until the modal has been seen. Static: no build, no star run.
set -euo pipefail
cd "$(dirname "$0")/../.."

feature=gherkin/features/uiReprocessNonContiguous.feature
awk '
  !/^ +(Given|And|When|Then) / { next }
  /processes one frame at a time/           { slow = 1 }
  /run is held after its first frame/       { hold = 1 }
  /I open the processed copy/               { if (!slow || !hold) bad = 1 }
  /I press "return"/                        { pressed = 1 }
  /the held run is released/                { if (!pressed) bad = 1; released = 1 }
  /I wait for processing to finish/         { if (!released) bad = 1; waited = 1 }
  END { exit (hold && released && waited && !bad) ? 0 : 1 }
' "$feature" || { echo "FAIL: $feature does not hold the run before opening and release it before waiting"; exit 1; }

for generated in \
    star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/generated/Features.kt \
    gherkin/StarGherkin/Sources/StarGherkinKernel/Generated/Features.generated.swift; do
    awk '
      /uiReprocessNonContiguous = Feature/ { inside = 1; next }
      inside && /= Feature\(/             { inside = 0 }
      inside && /HOLD_RUN|\.holdRun/       { h = 1 }
      inside && /RELEASE_RUN|\.releaseRun/ { r = 1 }
      END { exit (h && r) ? 0 : 1 }
    ' "$generated" || { echo "FAIL: $generated lacks the hold/release steps under uiReprocessNonContiguous"; exit 1; }
done
echo "s2330 OK"
