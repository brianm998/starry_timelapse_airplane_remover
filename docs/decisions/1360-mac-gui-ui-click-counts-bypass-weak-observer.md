# 1360: a click's decision counts bypass the weak observer link

Status: hypothesis. Final proof is CI only (ui tests never run locally).

## Problem
`uiOutlierClickKeeps` / `uiOutlierClickUndecided` wait 90 s for `status.keep` to say "1 will keep"
and it says "0 will keep". Decisions 1060, 1176 and 1230 each guessed a cause; none fixed it.

## Evidence (asymmetry)
The removeAll path writes counts straight onto `frameViews[i].frameObserver`, the object the status
view reads. The click path (`OutlierGroupView.toggleRemoveReason` -> `frame.markAsChanged` ->
`updateCombineSubjects`) reaches it only through `FrameAirplaneRemover.observer`, a `weak` link set
from a detached task in `FrameViewModel.frame.didSet`. If that link is nil or stale, the decision
changes and the count does not.

## Change
- `FrameAirplaneRemover.decisionCounts()` (counting loop factored out; `updateCombineSubjects` uses it).
- `ImageSequenceViewModel.refreshDecisionCounts(frameIndex:)` writes the counts onto the view model's
  own observer and re-asserts the link; `toggleRemoveReason` calls it after `markAsChanged`, and logs
  real messages instead of silently dropping a missing group/frame.
- `GuiFeatureRunner.describePostClick` prints status.keep's raw label/value/title.

No localization, Kotlin or proto change: no new strings and no user-visible behaviour difference on
the desktop client (its counts come from daemon messages).

## If red again
Read the runner's "after click: status.keep raw ..." evidence and the `toggleRemoveReason` log lines.
