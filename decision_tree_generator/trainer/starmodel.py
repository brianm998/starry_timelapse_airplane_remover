"""Model format version 1 for star's outlier classifier: names, export, evaluation, scoring.

No LightGBM import here: this is the part the Swift evaluator mirrors.
"""

from __future__ import annotations

import math
from typing import Any

import numpy as np

# OutlierGroupFeature case order in StarCore/Sources/StarCore/OutlierGroupFeature.swift.
# The raw value of each case is its name. Do not reorder: the legacy files rely on it.
FEATURES: list[str] = [
    "size",
    "width",
    "height",
    "centerX",
    "centerY",
    "minX",
    "minY",
    "maxX",
    "maxY",
    "hypotenuse",
    "aspectRatio",
    "fillAmount",
    "surfaceAreaRatio",
    "averagebrightness",
    "medianBrightness",
    "maxBrightness",
    "numberOfNearbyOutliersInSameFrame",
    "maxHoughTransformCount",
    "pixelBorderAmount",
    "averageLineVariance",
    "medianLineVariance",
    "lineLength",
    "nearbyDirectOverlapScore",
    "boundingBoxOverlapScore",
    "lineIntensityScore",
    "linePixelScore",
    "borderBrightness",
    "bunchCount",
    "medianBunchSize",
    "maxBunchSize",
    "neighborLineThetaScore",
    "neighborLineRhoScore",
    "neighborLineSizeScore",
    "neighborLineBrightnessScore",
    "neighborLineDistanceScore",
    "hypotenuseByDiagonal",
    "lineLengthByDiagonal",
    "averageLineVarianceByDiagonal",
    "medianLineVarianceByDiagonal",
    "lineIntensityScoreByDiagonal",
    "linePixelScoreByDiagonal",
    "bunchCountScaled",
    "medianBunchSizeByArea",
    "maxBunchSizeByArea",
    "numberOfNearbyOutliersScaled",
    "neighborLineThetaScoreScaled",
    "neighborLineRhoScoreScaled",
    "neighborLineSizeScoreScaled",
    "neighborLineBrightnessScoreScaled",
    "neighborLineDistanceScoreScaled",
    "skyPersistence",
    "skyPersistenceFraction",
]

# The columns of files and tables written before the resolution independent features.
OLD_WIDTH = 35

# The columns of files and tables written before the sky persistence features, which read -1
# there: their value for "not known", as StarCore writes it.
SCALED_WIDTH = 50

# Features for which isUsed(for: .isolated) is false.
ISOLATED_EXCLUDED: list[str] = [
    "numberOfNearbyOutliersInSameFrame",
    "nearbyDirectOverlapScore",
    "boundingBoxOverlapScore",
    "borderBrightness",
    "neighborLineThetaScore",
    "neighborLineRhoScore",
    "neighborLineSizeScore",
    "neighborLineBrightnessScore",
    "neighborLineDistanceScore",
    "numberOfNearbyOutliersScaled",
    "neighborLineThetaScoreScaled",
    "neighborLineRhoScoreScaled",
    "neighborLineSizeScoreScaled",
    "neighborLineBrightnessScoreScaled",
    "neighborLineDistanceScoreScaled",
]

TREE_TYPES = ("all", "isolated")
CLAMP = 1e30


def features_for(tree_type: str) -> list[str]:
    """Feature names a tree type trains on, in declaration order."""
    if tree_type == "all":
        return list(FEATURES)
    if tree_type == "isolated":
        return [f for f in FEATURES if f not in ISOLATED_EXCLUDED]
    raise ValueError(f"unknown tree type {tree_type!r}")


def widen(x: np.ndarray) -> np.ndarray:
    """Rows of an older width get the newer columns: 0 up to SCALED_WIDTH, -1 (not known) past it.

    A constant column is never split on.
    """
    if x.shape[1] not in (OLD_WIDTH, SCALED_WIDTH):
        return x
    out = np.hstack([x, np.zeros((x.shape[0], len(FEATURES) - x.shape[1]))])
    out[:, SCALED_WIDTH:] = -1.0
    return out


def sanitise(x: np.ndarray) -> np.ndarray:
    """NaN becomes 0, then clamp to +-1e30 (infinities clamp too)."""
    x = np.asarray(x, dtype=np.float64)
    x = np.where(np.isnan(x), 0.0, x)
    return np.clip(x, -CLAMP, CLAMP)


def score(p: Any, t: float, d: float) -> np.ndarray:
    """Map probability to a score in -1...+1: t -> -0.5, d -> 0, 1 -> +1."""
    if not 0 < t < d < 1:
        raise ValueError(f"need 0 < trash < decision < 1, got {t}, {d}")
    p = np.asarray(p, dtype=np.float64)
    low = -1 + 0.5 * p / t
    mid = -0.5 + 0.5 * (p - t) / (d - t)
    high = (p - d) / (1 - d)
    return np.where(p <= t, low, np.where(p <= d, mid, high))


def _flatten(node: dict, out: dict[str, list]) -> int:
    """Append a LightGBM dump node to the tree arrays; return its child reference."""
    if "leaf_value" in node and "split_feature" not in node:
        out["value"].append(float(node["leaf_value"]))
        return ~(len(out["value"]) - 1)
    if node.get("decision_type", "<=") != "<=":
        raise ValueError(f"unsupported decision type {node.get('decision_type')!r}")
    n = len(out["feature"])
    out["feature"].append(int(node["split_feature"]))
    out["threshold"].append(float(node["threshold"]))
    out["left"].append(0)
    out["right"].append(0)
    out["left"][n] = _flatten(node["left_child"], out)
    out["right"][n] = _flatten(node["right_child"], out)
    return n


def export(
    booster_dump: dict,
    *,
    name: str,
    tree_type: str,
    feature_names: list[str],
    decision_threshold: float,
    trash_threshold: float,
) -> dict:
    """Convert LightGBM's dump_model() output into the version 1 model dictionary.

    feature_names are the columns the booster was trained on, in order. The result lists only
    features some split uses, and the trees index into that list.
    """
    if not 0 < trash_threshold < decision_threshold < 1:
        raise ValueError("need 0 < trashThreshold < decisionThreshold < 1")
    trees = []
    for info in booster_dump["tree_info"]:
        arrays: dict[str, list] = {"feature": [], "threshold": [], "left": [], "right": [], "value": []}
        _flatten(info["tree_structure"], arrays)
        trees.append(arrays)
    used = sorted({f for t in trees for f in t["feature"]})
    remap = {old: new for new, old in enumerate(used)}
    for t in trees:
        t["feature"] = [remap[f] for f in t["feature"]]
    return {
        "version": 1,
        "name": name,
        "treeType": tree_type,
        "features": [feature_names[i] for i in used],
        "decisionThreshold": float(decision_threshold),
        "trashThreshold": float(trash_threshold),
        "trees": trees,
    }


def evaluate(model: dict, rows: Any) -> dict[str, np.ndarray]:
    """Evaluate a version 1 model on rows of values in declaration order: all features, or an older width (`widen`).

    Returns raw, probability and score arrays.
    """
    x = widen(sanitise(np.atleast_2d(rows)))
    if x.shape[1] != len(FEATURES):
        raise ValueError(f"rows need {len(FEATURES)} columns, got {x.shape[1]}")
    cols = [FEATURES.index(f) for f in model["features"]]
    x = x[:, cols]
    n = x.shape[0]
    raw = np.zeros(n)
    idx = np.arange(n)
    for tree in model["trees"]:
        values = np.asarray(tree["value"], dtype=np.float64)
        if not tree["feature"]:
            raw += values[0]
            continue
        feat = np.asarray(tree["feature"])
        thr = np.asarray(tree["threshold"], dtype=np.float64)
        left = np.asarray(tree["left"])
        right = np.asarray(tree["right"])
        node = np.zeros(n, dtype=np.int64)
        active = np.ones(n, dtype=bool)
        while active.any():
            cur = node[active]
            go_left = x[idx[active], feat[cur]] <= thr[cur]
            nxt = np.where(go_left, left[cur], right[cur])
            node[active] = nxt
            leaf = node < 0
            if leaf.any():
                done = active & leaf
                raw[done] += values[~node[done]]
                active &= ~leaf
    # numerically safe logistic
    prob = np.where(raw >= 0, 1 / (1 + np.exp(-np.abs(raw))), np.exp(-np.abs(raw)) / (1 + np.exp(-np.abs(raw))))
    sc = score(prob, model["trashThreshold"], model["decisionThreshold"])
    return {"raw": raw, "probability": prob, "score": sc}


def probability(raw: float) -> float:
    return 1 / (1 + math.exp(-raw))
