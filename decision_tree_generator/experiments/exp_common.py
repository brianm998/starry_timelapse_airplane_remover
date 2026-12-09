"""Shared feature names for the experiments.

sf.FEATURES is the order types.csv gives (sortOrder), which is how the shipped forests were trained.
F is what each data column really holds: the last ten names in types.csv are one column off, because
the rows are written in declaration order and linePixelScore is declared 26th (see exp4.py).
Results logged before 2026-12-07 used sf.FEATURES as F, so their isolated subsets and the names of the
last ten features are off by one column.
"""
import swift_forest as sf
_i = sf.FEATURES.index("lineIntensityScore") + 1
F = sf.FEATURES[:_i] + ["linePixelScore"] + sf.FEATURES[_i:-1]
ISOLATED_OFF = {"numberOfNearbyOutliersInSameFrame", "nearbyDirectOverlapScore", "boundingBoxOverlapScore", "borderBrightness",
                "neighborLineThetaScore", "neighborLineRhoScore", "neighborLineSizeScore", "neighborLineBrightnessScore", "neighborLineDistanceScore"}
ALL = list(range(35)); ISO = [i for i in ALL if F[i] not in ISOLATED_OFF]
