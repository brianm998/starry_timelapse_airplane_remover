# 4389: no single-key hotkey acts under a dialog

## Decision

- While any dialog of the main window is on screen, no single-key hotkey acts, in either client. The key is not consumed, so the
  dialog and its fields get it. Cmd/Ctrl shortcuts, the Window menu's shortcuts, and Return and Escape in dialogs are unchanged.
- The processing screen and the re-open progress panel count as dialogs.
- Banners, the upload indicator, the secondary windows and what they open are not dialogs. The horizon painter is not one either
  and keeps its own rule.
- A new dialog has to be counted (`isDialogUp` / `isAppDialogUp` in the gui, `dialogSources` in the desktop client). A test per
  client scans the sources and fails on one it does not know.

## Why

S during the startup questions switched to scrub mode and lost the questions.
