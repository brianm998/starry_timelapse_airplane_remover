# 4403 — Alignment tolerances that measure motion scale with frame size

Decision: limits tuned in pixels on 6000x4000 frames that measure sky motion, or disagreement between two fits of it,
are multiplied by `s = max(1, diagonal / hypot(6000, 4000))`. The same angle on the sky is then judged the same way on
a 61 MP frame (s = 1.58) as on a 24 MP one. Frames of 24 MP and smaller, and frames of unknown size, have s = 1.

| limit | at 24 MP | scales | why |
|---|---|---|---|
| `ReciprocityLimits.frameRejection` | 1.5 px | yes | disagreement between two fits of one motion, in frame pixels |
| `ReciprocityLimits.warpCorroboration` | 1.0 px | yes | the same, per warp |
| `maxTranslationResidual` (`partitionWarps`) | 3.0 px | yes | residual of translation against frame distance: motion |
| `kStarVoteRadius` | 25 px | yes | how wrong a seed may be: motion |
| `kStarSeedSearchRadius` | 100 px | yes | how far the sky may have moved: motion |
| `kSkyKeypointCutMargin` | 40 px | no | tied to the footprint of SIFT's descriptor in detection pixels, not to the angle; changing it also discards every cached keypoint file |

Also unchanged: `kStarMatchRadius` (1.5 px) and `kStarMaxRmsPx` (1.0 px). Star image size and centroid noise do not grow
the way motion does, and there is no measurement saying they should.

Why a floor of 1: nothing has been measured that says a smaller frame needs tighter limits.

Trade-off: a sequence above 24 MP records `frameScaledAlignmentVersion` in its alignment inputs, so a resume re-aligns it
once and rebuilds what follows. Nothing else records the key.

The effect at other resolutions is inferred from synthetic tests, not measured on rejection rates of real 61 MP runs.
A lens distortion term is not decided here; it is to be taken from the star fit table (docs/stages/s4650.md).
