# 1612: a9-1 staircase range cap

Rule changed: `CombinedHorizonDetector.quietRunRangeFraction` 1.5% -> 2.8% (per-frame chain only;
`chainSteps == false` never chains, so it is byte-identical to #1616).

Status: unmeasured. The planned stage instrumentation and the `corpus-eval --split dev` before and
after numbers (a9-1 per-frame p95 4.105, columns_off 14.983) were not collected, because this
session's `run_check` accepted no check name. Run the corpus gate before landing.
Rejected without measuring: a smaller flag margin for chains, and re-judging after the first pass.
