# 1510 — cleanup after a render, in the gui and the desktop client

## Problem
The cli deletes a finished run's intermediate data (`RunCleanup`), but a person using the gui or desktop client was never
offered it, and a sequence whose data had been deleted could not be reopened: both clients assume the frames and working
files are on disk (`FrameSourceFactory.open` throws on the missing folder in the gui's `openSequence` and the daemon's
`Session.openConfig`).

## Decision
1. **Ask after a render that wrote its video.** "Delete the intermediate files? Frees N GB", with Delete, Keep and
   "Don't ask me again". Return is Keep. The size is `RunCleanup.estimate(plan)`, the plan being the one `perform` runs.
   A preference (`skipCleanupPromptAfterRender`, in `~/.star.userprefs.json` for both clients, switch in Preferences)
   stops the question. Nothing is asked when there is nothing to free.
2. **Delete = `RunCleanup`.** Working files always; for a video source whose video was rendered, the output frames and the
   frames extracted from the video. config.json, the source video, the rendered video and an image sequence's images stay.
   The daemon's `Cleanup.Run` stops the extraction, closes the session (on Windows an open file cannot be deleted) and then
   deletes; the gui does the same on its own view model. The sequence is closed afterwards in both clients.
3. **Mark it in the config.** `Config.intermediateDataDeleted` (all seven places; not an `ArtifactInputs` input).
   `RunCleanup.markDeleted` rewrites config.json with the flag and keeps everything else. `RunCleanup.State.of(config)` is
   `intact`, `workingFilesDeleted` (an image sequence: its images are there) or `framesDeleted` (a video source whose
   extraction record, deleted last, is gone).
4. **Reopening.**
   - `framesDeleted`: the sequence is **not opened**. gui: `ViewModel.startup(withConfigFile:)` reads the config first;
     desktop: `AppViewModel.openConfig` asks `Session.InspectConfig` first. Both show the cleaned-up panel with Close,
     Reveal Video and Import Video Again (the last two only while the source video exists). The desktop's
     `ReopenVerdict.CLEANED` footer has no ACTION and no Settings.
   - `workingFilesDeleted`: opens normally; the reopen panel carries a banner (`ui.working_files_deleted_after_rendering`)
     and the features below are off. Processing the sequence makes the working files again, and the run clears the mark.

## Features that need the working files or frames, and what they do now
For `framesDeleted` there is no sequence view at all, so every frame feature (frame views, filmstrip, scrubbing, Process,
Render Video, settings) is unreachable: the panel offers none of them. For `workingFilesDeleted`, gated in both clients
(`WorkingFilesFeature`, the same six names, asserted off in `CleanupPromptTests` and `IntermediateCleanupTest`):
1. `outlierTools` — the outlier tools (a tool cannot be chosen; the gui forces `selectionMode = .none`).
2. `outlierWindow` — the Window menu's outlier information window.
3. `alignmentWindow` — the Window menu's alignment information window.
4. `frameReprocess` — re-process a frame / the selected frames / find outliers again.
5. `horizonRefinement` — re-running horizon refinement for updated references.
6. `decisionTree` — the decision tree on one frame or all frames.
Still available: Render Video (the output frames are an image sequence's own), Process (rebuilds everything), Close.

## Not done
- "Reveal Video" shows the video the frames came from, not the rendered one: the config does not record the rendered path.
- A render that failed or was cancelled asks nothing.
- The cli is unchanged (previous task).
