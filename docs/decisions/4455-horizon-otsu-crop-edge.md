# 4455: an Otsu column on its crop's first row is no answer

Context: `runOtsu` thresholds only the part of the frame below each crop row, and picks the crop whose
line is most covered and nearest mid-frame. A crop whose part is dark from its first row returns the
crop row itself: at 50% that is a perfectly flat mid-frame line, with full coverage, the best centre
score and a combine confidence of 1.0. It put the a7riii aurora and a7sii per-frame seeds at half height.

Decision: columns of the winning crop's line within 1 working row of the crop row are left unanswered
(`withoutCropEdge`), for the other base methods to fill. The crop is still *chosen* on the unfiltered
line.

Rejected: dropping those columns before scoring the crops. It gives a9-3 a different crop (mean_error_pct
1.165 -> 1.203) with nothing gained on the other samples.
