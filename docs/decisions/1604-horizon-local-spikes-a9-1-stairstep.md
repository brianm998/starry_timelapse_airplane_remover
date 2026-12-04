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

Round 3 (gate red on the temporal aggregate): the staircase chain also ran in the temporal detector's guess
(`TemporalHorizonDetector.workingLine` calls `CombinedHorizonDetector.detect` on the median frame) and flattened real
a7sii terrain. Measured by test-horizon-corpus at 726fc76ea: stationary/temporal/exact mean_error_pct 0.441 -> 0.495
(tolerance +0.05), all from p0-09_16_2023-a7sii-1 temporal (mean 1.176 -> 1.339, p95 8.657 -> 9.172). a9-1 per-frame
p95 4.162 -> 4.105 and every other sample equal or better.
Fix: `Params.chainStairSteps` (default true) feeds `suppressSpikes(chainSteps:)` and `repairDetachedFlatRuns(chainSteps:)`.
The temporal guess sets it false, so it keeps the #1616 single-run behaviour (its numbers return to the pre-chain
values); the per-frame path keeps the chain, so the a9-1 gain stays. Test: testStaircaseKeptWhenChainingOff.
Re-measure at the next test-horizon-corpus run: temporal aggregate mean must be <= 0.490, a9-1 p95 < 4.162.

Round 4 (gate still red at c50cadf00, same a7sii temporal numbers 1.339/9.172): turning the chain off was not enough,
because the narrow width/20 reference window (also new in this task) still ran for single runs and shifted the
temporal guess. Diagnosis: the rounds shared one cause, the temporal path was never back at #1616 behaviour.
Fix: with `chainSteps` false the reference window is the #1616 one (every trusted column within a third of the
width), so the temporal guess is identical to #1616; the narrow window applies only to the per-frame chain.
Re-measure at the next test-horizon-corpus run: temporal aggregate mean must be back at 0.441, a9-1 p95 < 4.162.
