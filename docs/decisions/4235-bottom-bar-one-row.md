# 4235: the bottom bar is one row, shrinking before it scrolls

Rule: the bar under the frame is one row 40 points high at every window width, in both clients. It never stacks or wraps. Its items
get shorter level by level (`full`, `compact`, `noEnds`, `noSkips`, `menus`, the same in both clients), and what still does not fit
scrolls sideways.

The level depends on the interaction mode, the language, whether a run is going and which buttons are shown. It does not depend on the
current frame's counts, its state text or playback (those are measured at their worst case), or the bar would change level while
scrubbing or playing.

One view tree at every width: switching between layouts recreated the right side, which hosts the frame number's typing state (and, on
the gui, the sheets).

The gui's stacked counts are drawn at 8 points, and the desktop's at 8 sp, so that four lines fit the row.
