# 1449 — Horizon submission prompt

## When it is offered

- **Every explicit save is offered**, whether or not it differs from the automatic line (changed 2026-12-02): a
  painting that agrees with detection is a test case too, and offering only corrections would leave a corpus of
  failures that cannot catch a regression on what already works. Before that, a save was offered only when the mean
  over columns of |saved - automatic| divided by the height was strictly above 0.01.
- **"Differs"** keeps that 0.01 test (a column with no horizon counts as the height; "automatic" is the mask kept in
  `horizonAuto/` before the user's edit, else the painter's first fit this session). It picks which frame the dialog
  previews: the first that differs, else the first save.
- Only explicit saves are recorded. The offer is made on the startup flow's last *Continue* and on *Save reference
  horizon*; not on *Next*, *Cancel* or save-on-close. A stationary sequence counts its last save; a moving one any
  recorded frame, and the dialog previews the first one that differs from the automatic line.
- With no relay nothing is recorded, so neither the one-time question nor the dialog appears.

## What comes next waits underneath

Continue and Save do what they did before. While the question or the dialog is up, the removal prompt and the
"re-run the refinement?" question are not presented; the latter is also held while the painter is open.

## Dialog

- Precision has no default, and Send is disabled until it is chosen. Esc is *Not now*; Return never sends.
- The grant is sent in English (`may be used to test and improve star; not published`) whatever the UI language.
- *Back to painting* sends nothing and reopens the painter on the frame last saved (the startup flow at its last
  position). The saves behind the offer are kept, so a frame corrected earlier is still offered after the next
  Continue.
- The estimate is asked again when the extra count or full resolution changes; the other choices do not move it.
- One extra frame is the first unpainted one, as the packager samples.

## Uploads

They belong to the app, not the sequence. The gui packages and enqueues with StarCore; the desktop uses
`Horizon.StartSubmission` and follows `SubmissionProgress`. Unfinished uploads are resumed at gui launch and when the
desktop's engine connects; only those are shown, never finished ones from an earlier run. An upload nothing in this
run can move (cancelled, or the stream ended) leaves the indicator. The sandboxed gui keeps its folder access until
packaging has read the sequence's files.

A queued desktop packaging still needs the daemon: quitting during packaging loses it, and the uploader removes the
orphaned staging folder after a day.
