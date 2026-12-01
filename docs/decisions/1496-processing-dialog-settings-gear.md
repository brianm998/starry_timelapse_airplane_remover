# 1496 — settings over the processing dialog

Task #1504.

1. The settings go over the processing dialog, which stays up behind them. The gui's sheet is a window of its own, so it
   is above the dialog's overlay; the dialog is never hidden and re-shown.
2. The gui enters edit mode first, because the settings sheet is attached in edit mode only.
3. The desktop draws the processing screen before the other dialogs in `StarApp`, so the settings (and the custom limits,
   which its resource control opens) are above it.
4. On the desktop, Return does not mean Preview while the settings are up, and the keyboard comes back to the processing
   screen when they close.
