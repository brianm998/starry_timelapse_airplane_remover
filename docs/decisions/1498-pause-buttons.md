# 1498 — Pause buttons and paused estimates

Task #1508.

## Decision

1. In the dialog's footer Pause Processing sits under Stop Processing, not beside it: side by side, two long translated
   labels leave the Preview side no room at the dialog's narrowest.
2. The gui's `isPaused` is the record of intent, and it puts it on the shared builder itself (`applyPauseToBuilder`),
   passing `resumingPause: false` to the builds. It holds off while an earlier run's cancel is being waited out, since a
   suspended queue never lets go of cancelled operations. A pause asked for while a run is being prepared holds.
3. `StepRateTracker.setPaused` freezes the estimates, and on resume takes the paused time, and the operations that
   finished during it, out of each step's rate.
4. The lower-right spinner and operation count are unchanged while paused; only the button changes.
5. `ui.resume` had no user and ended in an ellipsis; it is now the button's "Resume".

## Consequences

A gui run stopped while it was still being prepared now builds nothing (it built anyway, unseen, before).
