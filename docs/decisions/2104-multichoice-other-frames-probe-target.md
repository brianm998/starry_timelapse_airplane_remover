# 2104: pick a probe group that can be clicked

Context: `uiMultiChoiceOtherFrames` failed deterministically; the click on `outlier.first` landed on a pixel with no group, because the probe sat on the smallest box, which can be a few canvas pixels wide.

Decision: `OutlierHit.probeTarget` takes the smallest box that is at least 12 canvas px on both sides (fallback: the largest box), and the node covers that box. Groups of 40 pixels or fewer are never chosen. Probe-only code, so no localization or Swift change.
