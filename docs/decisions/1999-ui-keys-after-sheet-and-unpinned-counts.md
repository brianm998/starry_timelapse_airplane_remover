# 1999 — The desktop test host refocuses KeyHost when nothing is focused; UI features pin no fixture count

Follows 1923; the same fix landed first as 1998 (#2184), whose code is the one kept. The desktop ui shard stayed red on both ubuntu-24.04 and windows-2022 (run 48418034478) after #1607, #1741 and #2124, on
the same two features, so neither red was Windows-only and neither fix reached its cause.

**uiMultiChoiceOtherFrames: keys after a sheet closes.** #2124's wait for `"multichoice.apply" is not shown` passes, yet the two
"right" presses after it leave the frame on 2 for 90 s. In the Gherkin host, keys reach `handleGlobalKey` only through KeyHost's
`onKeyEvent`, which fires only while focus is inside KeyHost. The sheet's `defaultAction` button takes focus; when the sheet is disposed
the focused node goes with it and Compose clears focus (the failure dump shows KeyHost's node `Focused = 'false'`), so `performKeyInput`
had nowhere to deliver the key. The real app is not affected: `Main.kt` wires `handleGlobalKey` as `Window(onKeyEvent = …)`, and a window
gets every key nothing focused consumed, even with nothing focused. The host lacked that fallback. `DesktopFeatureRunner.pressKey` now
requests KeyHost's focus when no node in the tree is focused; a focused field keeps its keys.

**uiOutlierWindowRows: frame 0's count drifted.** 1923 un-pinned frame 1's count but left frame 0's at 18. Each shard makes its own
fixture with its own cli run, and frame 0 now has 19 groups on Linux and Windows (18 when #2124 landed). The feature now waits for the
count to stop reading 0 (rows not yet loaded), notes it, and after the frame changes requires the new count to differ from the noted one
with the new step `"<id>" stops saying what I noted`.

Rule: a UI feature pins no count that comes from a platform's own fixture, frame 0 included; it notes and compares instead.

Rejected:
- Another per-platform number: the fixture moves with the cli and the pin breaks again.
- An app-side refocus after a sheet closes: the real window already gets those keys; only the test host lacked the fallback.
