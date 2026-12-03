# 1604 — a9-1 stair-stepped high stretch

Cluster `exact/local-spikes/untagged`, sample p0-07_11_2026-a9-1 (per-frame), report 2026-12-03:
p95_error_pct 4.162, columns_off_pct 14.983 (measured at 9e4849d, before #1616).

Cause: the right-hand stretch (x about 1030-1600) sits 5-8% of height above the painted line as flat runs at
y~932 and y~910, then ~887 with 1-2px steps. #1616's repair cut a run at every move over 1px, so the stair-steps
never reached width/40, and its reference (median within a third of the width) held mountain columns that made
the "4% above" test fail.

Change (CombinedHorizonDetector.repairDetachedFlatRuns):
- a run grows while its max-min stays within 1.5% of the height (`quietRunRangeFraction`);
- a run is flagged when its median is more than 4% of height above the median of the nearest trusted columns
  (up to width/20 each side, within a third of the width); flagged runs stop counting as trusted, over up to four
  passes, so a high step does not vouch for its neighbour;
- flagged runs are replaced by linear continuation between the nearest trusted columns (flat at an edge).
Unchanged: above-only rule, nil columns end a run and stay nil.

Tests: HorizonSpikeGuardTests (stair-step repaired, gentle slope untouched; the jittery-cliff case now jitters by
80px, since 4px jitter is quiet by the new definition).

Numbers: not measured in this step. `corpus-eval --split dev` could not run in the task shell (no network for SwiftPM
packages), so before/after figures are to come from the test-horizon-corpus gate at the test step.
