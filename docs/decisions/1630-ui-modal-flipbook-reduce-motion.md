# 1630: the processing modal's flipbook stops under Reduce Motion

Cause (inferred from the CI logs of run 47368469777, not reproduced): the `@ui` shards time out waiting for `processing.modal` although the
run finished. The AWT thread spends minutes in Skia `_nDrawPicture` (RENDER WEDGE dumps), so the test never gets a frame back. #1605 stilled
the gear and named the thumbnail flipbook as the next suspect; it redraws the modal and the scene under the scrim 12 times a second.

Change: `ProcessingFrameThumbnail` ignores the flipbook while `LocalReduceMotion` is true (only the test host sets it) and shows the newest
finished frame. Shipping behaviour is unchanged. The runner's `processing.modal` timeout now reports `showProcessingModal` and `isProcessing`.

Next CI run: the ui shards must pass `processing.modal is shown` in the seven features that wait for it. If RENDER WEDGE still appears on the
modal, suspect the DeviationChart canvases and the full-window scrim layer.
