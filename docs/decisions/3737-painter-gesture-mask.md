# 3737: the Mac gui painter ignored the mouse (`GestureMask.none`)

Supersedes the hooks of 1811 and 2167.

## Cause

A product bug. Commit `5b43c2e24` (2026-12-05) changed `FrameEditView.imageView` from
`.gesture(painterShowing ? nil : selectionDragGesture)` to
`.simultaneousGesture(selectionDragGesture, including: painterShowing ? .none : .all)`.

`GestureMask.none` disables every gesture in the view's subview hierarchy as well as the added one. `HorizonPainterView` is a
subview, so while the painter was up its own `DragGesture` was off: nobody could paint in the Mac gui. `.subviews` disables only the
added gesture, which is what the change meant. It is not XCUITest and not the hosted runner.

## Evidence

- Run 51800988997 (commit `07128213ba`), job 160186353828, `mac gui (macos-15) · ui`, `testUiPainterOpensFeature`: three drags at
  y=0.53, a slow drag at 0.4 and a row of 25 clicks at 0.4 on `painter.canvas` left no stroke. Only the keyboard hook ⌘⌥⌃B
  registered, both times the feature paints, so the feature "passed" without the mouse.
- In the same test, mouse clicks on `painter.ground`, `painter.reset` and `painter.start_over` worked. They are in the toolbar,
  outside `imageView`.
- The code diff above, and the quarantine dating from 2026-12-07, two days after it. The 11-30 failure in decision 1484
  (`painter.band` never shown) is older and was a different, earlier step.

## Decision

- `FrameEditView.selectionDragMask(painterShowing:)` returns `.subviews` or `.all`, pinned by `HorizonPaintStateTests`.
- The test-only ways of painting a band without the mouse (the `painter.testpaint` button and ⌘⌥⌃B) are removed. They hid a dead
  canvas from the only test that could see it. The runner's three real-mouse ways stay.
- `uiPainterOpens` leaves the quarantine.

## Not verified

- The fix has not yet run under XCUITest: UI tests run on GitHub only. Real drags on outliers, which also go through a SwiftUI
  `DragGesture`, already work there.
- #4012 (the painter's cursor ring does not follow the mouse) probably shares this cause: `onContinuousHover` reports nothing while
  a button is down, and the disabled drag's `onChanged` is what moved the ring then. Likely, not checked.
