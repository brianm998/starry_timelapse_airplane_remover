# 2481: the outlier probe is an uncovered group of at least 12 pt

## Cause as established
In CI run 49174566796 the probe group was 22.3 x 6.3 pt, inside a stack of overlapping group images. XCUITest reports it as
existing but never hittable. The 6 pt rule let it through, and the cover test only looked at later-drawn boxes.

## Not confirmed
Why the centre still counted as covered: the log shows later-drawn boxes containing the click point, but not which
element takes the hit. `whyNotClickable` now prints the elements at the target's centre so a repeat names it.

## Rule
12 pt minimum both ways; no other group (over 40 pixels), earlier or later, covers the centre; largest clearance wins.
Old rule and smallest-group choice stay as fallbacks.
