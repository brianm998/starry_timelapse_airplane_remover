# 3509: Release refuses an unsaved edit, not every `.userModified` frame

Decision: `releaseOutlierGroups()` refuses on `hasUnsavedEdits()`: the frame is `.userModified` and
`markAsChanged()` has been called since it was last `.complete`. `init` and `resetStateFromDisk` also set
`.userModified` for a frame whose image is missing or older than its decisions. Refusing those meant that a
reopened, unrendered sequence never released anything.

The daemon and the mac gui share the window's radius through `OutlierMemoryWindow` in StarCore.

Not verified: memory per frame was not measured, and this was not reproduced in a running star.
