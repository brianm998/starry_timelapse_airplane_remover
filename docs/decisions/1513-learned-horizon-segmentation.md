# 1513: learned horizon segmentation is a no-go for now; delete TileClassifier

Cause: task #1519 asked whether a learned sky/ground model (ONNX, cross-platform) should join star's horizon detection.

Choice: no-go. A from-scratch U-Net scored out-of-fold on the 8 dev scenes beat the shipped per-frame detector but not the
shipped temporal path for stationary cameras (2.06 vs 1.33 mean error), and its moving-frame gain (0.77 to 0.70) is within
noise. The CoreML TileClassifier is 15-25x worse as a coarse prior, has no call site and is macOS-only: delete it.
`corpus-eval --masks-dir` and `--dump-masks` stay, so any later model is scored the same way.

Rejected: shipping the U-Net as a stationary fallback (two scenes of evidence, worse on aurora); touching holdout (the
sample is one scene, and the choice does not need it).
