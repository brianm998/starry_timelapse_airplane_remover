# 1507 — the horizon painter blocks processing until it is saved or cancelled

Task #1513.

## Root cause

No start route in either client looked at the painter. The gui's `beginProcessing` only called
`StaticReferenceHorizon.repairFlag`, which sees disk, and an unsaved stroke or an unfinished startup
selection leaves nothing on disk. So the owner's 2026-11-30 run (frame 0 painted, nothing saved,
`hasStaticReferenceHorizon: false`) went straight through. Desktop `SequenceViewModel.startProcessingRun`
had no guard either (only `AppViewModel.resumeProcessing` did).

## Decision

The strokes live in the views' paint state, not in the view models, so a view model cannot save them.
Every start route therefore **refuses with a message** (finish with Continue/Save, or Cancel) instead of
saving behind the user's back, matching the guards that already existed.

- gui: `ImageSequenceViewModel.processingBlockedByHorizonPainter` (painter showing, and startup mode or
  strokes started on a static sequence), checked in `processAll`, `confirmStartProcessing`,
  `beginProcessing`, `finishProcessingOpenedSequence`, `restartProcessing`, `updateSettingsAndProcess`.
  The refusal goes through `report(error:)`.
- desktop: the same predicate (`horizonPainterBlocksProcessing`) in `SequenceViewModel`, checked in
  `startProcessingRun` and `findOutliersInline`, reported through `onError`.
- One new key, `ui.horizon_painter_unsaved_blocks_processing`, translated in all 22 catalogues.

Continue/Save already set `hasStaticReferenceHorizon`, so processing started afterwards has the flag
before the graph is built. Engine-side protection is a separate task.
