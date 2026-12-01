# 1484: mac gui ui red: the click and painter evidence reaches the ticket

Status: diagnostics only. **No cause was established and nothing is fixed: the `ui` shard is expected to stay red.**

## Known

Run 46502193139 (`Gherkin/mac gui (macos-15) · ui`, commit e5fe1b7ce) has nine red features in two groups:

- Eight see no effect from a click or drag on `outlier.first`: the counts stay "0 will keep", no outlier window opens, and no multi-choice
  or multi-select sheet shows (`multichoice.summary` / `multiselect.summary` are not shown).
- `uiPainterOpens` never shows `painter.band`. `uiPainterWaitsForExtraction`, which checks the same label, passes.

## Not known

Whether the app receives the clicks and drags at all, what it does with them, and what state the painter and the sheets are in.
Reading the code settled neither group. Decisions 1060, 1176, 1230 and 1360 each shipped a guess for the click failures and the
shard stayed red.

The evidence 1360 asked to read never reached the ticket: the runner appends an `after click:` line, but
`gherkin/summarize-xctest-failures.sh` matched only `last click:`, `last cell click:`, `right-clicked` and `X: exists`, and kept two
lines. Sheet and painter failures carried no state at all.

## Code observations (none shown to be the cause)

- A click with the Remove, Keep or Multi tool reaches its effect through two `Task`s (`OutlierGroupView`'s tap gesture, then
  `toggleRemoveReason`), and `toggleRemoveReason` gives up when there is no current frame or the group is not in its outlier groups.
- The selection drag does nothing unless `currentFrameUsesOutliers`, and the multi-select sheet opens only for the Multi tool.
- Both multi sheets are attached to `BottomRightView`'s edit-mode branch, so nothing shows them while that branch is off screen.
- The painter's paint state is built by `FrameEditView`'s `onChange` or `onAppear`, and stays "computing" until
  `loadHorizonReferenceInto` sets a phase; a stale session sets none.

## Change

- The summary prints `after click:` and `ui state:` lines (600 characters, up to four evidence lines per failure).
- `UITestTrace` (under `-StarUITestProbes YES` only) appends what the app did to `star-ui-trace.log` beside the preferences (the runner's scratch `$HOME`): outlier and arrow taps and
  their outcome, the selection drag, both multi sheets appearing, the painter opening and its phases.
- The runner reports one `ui state:` line (trace first) on a failed `is not shown`, `says` or `window is open` step, records click
  evidence for a drag on `outlier.first`, and passes the probes when it opens a copied sequence too.

No product behaviour changes, no entry in `gherkin/ui/known-gaps.json`, no localization and no Kotlin change (a test-only seam of the
mac gui).

## Next step

Read the `after click:` and `ui state:` lines of the next red ticket and fix what they name. In the trace, newest first: no `tap` or
`drag end` entry means the app never received the input; a `tap` with no `toggled` or `toggle failed` says the decision was never
applied; a sheet or window that was asked for and never `appeared` is a presentation failure; the last `painter` entry says which
phase the painter reached. The trace keeps only the newest entries in 360 characters.
