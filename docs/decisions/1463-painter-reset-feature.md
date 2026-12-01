# 1463 — the painter feature follows Reset and Start over

Date: 2026-11-30. Task #1462. Stage note: docs/stages/s1473.md.

## Decisions

- **The feature changes, not the product.** Both clients ship two buttons in refinement: Reset goes back to the first
  detected horizon and stays there, Start over goes back to band selection. Their tooltips say so. Making Reset
  return to band selection again would undo that and duplicate Start over.
- **One scenario covers both buttons.** Reset keeps the brush on Ground; Start over, then a new band, puts it back on
  Sky. The generator allows one scenario per feature, and only existing step texts are used.
