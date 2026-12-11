# 2167: a keyboard hook paints the painter's test band

## Problem
`uiPainterOpens` fails at `When I paint a band across "painter.canvas"` on the macos-15 runner. The drag, the slow drag, the row of
clicks and the click on `painter.testpaint` all leave no stroke, and the app trace has no `painter drag start` or `painter test band
painted` note. No synthesized mouse event reaches the painter there. Menu commands and key presses do work.

## Decision
Under `-StarUITestProbes`, in band selection only, a hidden, text-less button with the shortcut ⌘⌥⌃B paints the same test band as the
hook button (`paintTestBand(via:)`). `paintBand` in `GuiFeatureRunner.swift` tries it as "the test hook key", before the click on the
hook button.

## Not done
The root cause of the dropped mouse events. If the key attempt fails too, the trace will lack `painter test band painted (key)`, which
would mean the key window gets no events and the next ticket should look at app activation.
