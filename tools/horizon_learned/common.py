"""Shared corpus access for the learned-horizon spike (docs/horizon-learned-segmentation.md).

HOLDOUT RULE: every script here uses `dev_samples()`, which returns split == "dev" samples only. `_samples("holdout")` was used
once, for the final check of 2026-12-31 (plans/NEURAL_NET_PROPOSAL.md). Do not use it to train, tune or choose.
"""
import json
import os
from pathlib import Path

import cv2
import numpy as np

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / "horizon_test_bench/corpus/manifest.json"
ROOT = Path(os.environ.get("STAR_HORIZON_CORPUS", "/mammoth/star_horizon_test_data"))
W, H = 384, 256  # network input size; set_size() changes it

# Shoots of one place, by corpus scene group. They are left out together, so no network is scored on a place it has
# seen. The lake and the shared upload were matched by skyline; two shoots of one night are joined to be safe.
PLACES = {
    "05_16_2026-a9-3": "lake", "06_27_2022-a7riii-1": "lake", "05_29_2022-a7sii-3": "lake",
    "09_16_2023-a7sii-1": "09_16_2023", "upload-052357c95241": "09_16_2023",
    "10_17_2026-a9-1": "10_17_2026", "10_17_2026-fx3-1": "10_17_2026",
    "11_30_2024-a9-1": "11_30_2024", "11_30_2024-fx3-1": "11_30_2024",
}


def set_size(w, h):
    global W, H
    W, H = w, h


def stem(name):
    return os.path.splitext(os.path.basename(name))[0]


def dev_samples():
    """[{id, kind, scene_group, place, precision, frames: [(stem, frame_path, mask_path)]}] for the dev split."""
    return _samples("dev")


def _samples(split):
    out = []
    for s in json.loads(MANIFEST.read_text())["samples"]:
        if s["split"] != split:
            continue
        base = ROOT / s["path"]
        reduced = {stem(r["file"]): base / r["file"] for r in s.get("reduced_frames") or []}
        masks = s["masks"]
        frames = []
        for f in sorted(s["frames"], key=lambda f: f["index"]):
            st = stem(f["file"])
            fp = reduced.get(st, base / f["file"])
            if s["kind"] == "stationary":
                mp = base / masks[0]["file"]
            else:
                ms = [m for m in masks if (m.get("applies_to") == os.path.basename(f["file"]))
                      or (m.get("applies_to") is None and stem(m["file"]) == st)]
                if not ms:
                    continue
                mp = base / ms[0]["file"]
            frames.append((st, fp, mp))
        out.append({"id": s["id"], "kind": s["kind"], "scene_group": s["scene_group"],
                    "place": PLACES.get(s["scene_group"], s["scene_group"]), "precision": s["precision"],
                    "frames": frames})
    return out


def load_frame(path):
    """Luminance at working size, percentile-stretched (night frames are dark), float32 0..1,
    plus the source (width, height)."""
    img = cv2.imread(str(path), cv2.IMREAD_UNCHANGED)
    if img is None:
        raise RuntimeError(f"cannot read {path}")
    h, w = img.shape[:2]
    img = img.astype(np.float32)
    if img.ndim == 3:
        img = img[..., :3]
    else:
        img = np.stack([img] * 3, -1)
    img /= 65535.0 if img.max() > 255 else 255.0
    img = cv2.resize(img, (W, H), interpolation=cv2.INTER_AREA)
    lum = img.mean(-1)
    lo, hi = np.percentile(lum, 1), np.percentile(lum, 99.5)
    img = np.clip((img - lo) / max(hi - lo, 1e-4), 0, 1) ** 0.5
    return img.transpose(2, 0, 1).astype(np.float32), (w, h)


def load_mask(path):
    """1 = sky (white) at working size."""
    m = cv2.imread(str(path), cv2.IMREAD_GRAYSCALE)
    m = cv2.resize(m, (W, H), interpolation=cv2.INTER_NEAREST)
    return (m > 127).astype(np.float32)


def column_split(prob):
    """prob: (H, W) sky probability.  Per column the single sky-above / ground-below boundary
    that best agrees with prob (a horizon is one step per column).  Returns a 0/1 mask."""
    sky_cum = np.cumsum(prob, 0)  # sky mass above row r (inclusive)
    ground_below = (1 - prob).sum(0, keepdims=True) - np.cumsum(1 - prob, 0)
    # boundary after row r (r = -1 means all ground): score = ground above? no: sky above + ground below
    score = np.vstack([ (1 - prob).sum(0, keepdims=True), sky_cum + ground_below])  # H+1 rows
    rows = score.argmax(0)  # number of sky rows
    mask = (np.arange(prob.shape[0])[:, None] < rows[None, :]).astype(np.uint8)
    return mask


def smooth_split(prob, free=4, cost=8.0):
    """column_split() with two priors, both fixed before any score was seen. Sky must reach the top of the frame and
    ground the bottom, so a rock called sky, or a cloud called ground, is refilled. The line may then move `free` rows per
    column at no charge, and each further row costs as much as `cost` wrong pixels."""
    sky = (prob > 0.5).astype(np.uint8)
    prob = prob.copy()
    for value, edge in ((1, 0), (0, -1)):
        _, labels = cv2.connectedComponents((sky == value).astype(np.uint8), connectivity=4)
        stray = (sky == value) & ~np.isin(labels, np.unique(labels[edge][sky[edge] == value]))
        prob[stray] = 1 - prob[stray]
    ground_above = np.vstack([np.zeros((1, prob.shape[1])), np.cumsum(1 - prob, 0)])
    sky_below = prob.sum(0, keepdims=True) - np.vstack([np.zeros((1, prob.shape[1])), np.cumsum(prob, 0)])
    loss = ground_above + sky_below  # H+1 rows: loss of having r sky rows
    n, r = loss.shape[0], np.arange(loss.shape[0])
    total = [loss[:, 0]]
    for x in range(1, loss.shape[1]):
        near = -cv2.dilate(-total[-1][:, None], np.ones((2 * free + 1, 1), np.uint8))[:, 0]
        down = np.minimum.accumulate(near - cost * r) + cost * r
        up = np.minimum.accumulate((near + cost * r)[::-1])[::-1] - cost * r
        total.append(loss[:, x] + np.minimum(down, up))
    rows = np.empty(loss.shape[1], int)
    rows[-1] = total[-1].argmin()
    for x in range(loss.shape[1] - 2, -1, -1):
        rows[x] = (total[x] + cost * np.maximum(0, np.abs(r - rows[x + 1]) - free)).argmin()
    return (np.arange(n - 1)[:, None] < rows[None, :]).astype(np.uint8)


def write_mask(mask, size, path):
    """Mask (H, W) 0/1 at working size, written at the frame's aspect (white = sky)."""
    w, h = size
    out_w = W
    out_h = max(1, round(W * h / w))
    m = cv2.resize(mask.astype(np.uint8) * 255, (out_w, out_h), interpolation=cv2.INTER_NEAREST)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    cv2.imwrite(str(path), m)
