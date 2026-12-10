# 1998: The desktop Gherkin host takes focus back before a key press

Task #2184. Follows decision 1923 (#2121/#2124), which did not hold.

## Context

Two desktop Gherkin ui features stayed red on ubuntu-24.04 at d8e8b95a (run 48418034478):

- `uiMultiChoiceOtherFrames`: after a multichoice apply the two "right" presses were dropped (the frame stayed at
  frame 2). Decision 1923 waited for the sheet to close, which it already had. The cause is focus. The real app hears
  keys through `Window(onKeyEvent)` (Main.kt), which gets them whatever is focused, or nothing. The test host's
  `KeyHost` is a focusable Box, which hears them only while focus is inside it. The sheet's scrim takes focus through
  `Modifier.defaultAction`; when the sheet closes, that node goes away, nothing is focused, and `performKeyInput` on the
  root reaches no handler.
- `uiOutlierWindowRows`: "holds the number 18" failed because the Linux cli fixture gives 19 groups in frame 0.
  1923 stopped pinning frame 1's count but kept frame 0's, which is just as platform-dependent.

## Decision

- `pressKey` in DesktopFeatureRunner.kt requests the host's focus (`hostFocus`, hoisted out of `KeyHost`) when no node
  is focused, then waits for idle, before sending the key. A focused text field or an open dialog's scrim keeps the
  keyboard, so Return, Escape and typing go where they did.
- A new step `"<id>" stops saying what I noted` (both runners). uiOutlierWindowRows waits for frame 0's count to load
  (stops saying 0), notes it, and requires frame 1's to differ from it. No count is pinned.

## Consequences

Test-only: no product code, catalogue or user-visible change. The host now matches the real window for any later
feature that presses a key after a focused node disappears.
