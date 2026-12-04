# 1604 — a9-1 stair-stepped high stretch

Cluster `exact/local-spikes/untagged`, sample p0-07_11_2026-a9-1 (per-frame), report 2026-12-03:
p95_error_pct 4.162, columns_off_pct 14.983 (measured at 9e4849d, before #1616).

Cause: the right-hand stretch (x about 1030-1600) sits 5-8% of height above the painted line as flat runs at
y~932 and y~910, then ~887 with 1-2px steps. #1616's repair cut a run at every move over 1px, so the stair-steps
never reached width/40, and its reference (median within a third of the width) held mountain columns that made
the "4% above" test fail.

Change (CombinedHorizonDetector.repairDetachedFlatRuns):
- candidates are single 1px-flat runs of at least width/40 (as before) **or** chains of shorter 1px-flat steps
  (each at least width/160, joined by at most width/160 defined transition columns) that span width/40 with a
  total range within 1.5% of the height (`quietRunRangeFraction`);
- a candidate is flagged when its median is more than 4% of height above the median of the nearest columns that
  belong to no candidate (up to width/20 each side, within a third of the width);
- flagged runs are replaced by linear continuation between the nearest defined, unflagged columns (flat at an edge).
Unchanged: above-only rule, nil columns end a run and stay nil.

Rejected: growing a run while its plain max-min stays within 1.5% of the height (the first two attempts). On any
smooth skyline that covers almost every column (a ridge of 40px amplitude splits into quiet runs end to end), so
no trusted columns are left to judge against and nothing is repaired; CI red on testDetachedFlatHighRunRepaired,
testFlatRunAtImageEdgeRepaired and the stair-step test. A smooth ridge's 1px plateaus are only a few columns long
away from its crests, so requiring flat *steps* separates a staircase artefact from real terrain.

Tests: HorizonSpikeGuardTests. testStairSteppedHighRunRepaired (30-column, 2px steps) fails on the #1616 code
(checked with a standalone harness of both versions: base fails only that test, the new code passes all) and
passes now; the jittery-cliff case jitters by 80px.

Numbers: not measured in this step. `corpus-eval --split dev` could not run in the task shell (no network for SwiftPM
packages), so before/after figures are to come from the test-horizon-corpus gate at the test step.
