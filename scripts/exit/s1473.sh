#!/bin/bash
# Exit check for s1473 (task #1462): uiPainterOpens clicks Start over before it expects band selection again.
# Static: no build, no star run.
set -euo pipefail
cd "$(dirname "$0")/../.."

feature=gherkin/features/uiPainterOpens.feature
# After the first band, "painter.band" is shown only once Start over has been clicked.
awk '
  /I paint a band across/            { painted = 1 }
  /I click "painter.start_over"/     { over = 1 }
  painted && /"painter.band" is shown/ { if (!over) bad = 1; else good = 1 }
  END { exit (good && !bad) ? 0 : 1 }
' "$feature" || { echo "FAIL: $feature expects painter.band again without clicking painter.start_over"; exit 1; }

for generated in \
    star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/generated/Features.kt \
    gherkin/StarGherkin/Sources/StarGherkinKernel/Generated/Features.generated.swift; do
    # The lines from this feature's declaration to the next feature's.
    awk '
      /uiPainterOpens/ && !seen          { seen = 1; inside = 1 }
      inside && /painter\.start_over/    { found = 1 }
      inside && /uiPainterOpensInEditMode/    { inside = 0 }
      END { exit found ? 0 : 1 }
    ' "$generated" || { echo "FAIL: $generated has no painter.start_over under uiPainterOpens"; exit 1; }
done
echo "s1473 OK"
