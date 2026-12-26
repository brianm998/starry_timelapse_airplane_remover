# 3439: report failed outlier edits, do not undo them

An outlier edit that cannot be written is logged and reported in the mac gui, and answered with an error by the daemon, which
the desktop client already shows. The change stays on screen: undoing it was out of the task's scope.

"Set all" saves the decisions itself (`saveOutliersRemoveReasons`), because the frame's own save only warns when it fails.
