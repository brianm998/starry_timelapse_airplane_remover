"""Shared corpus access for the learned-horizon spike (docs/horizon-learned-segmentation.md).

HOLDOUT RULE: `dev_samples()` is the only way in, and it returns split == "dev" samples only.
Nothing here reads a holdout frame or mask.
"""
import json
import os
from pathlib import Path

import cv2
import numpy as np

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / "horizon_test_bench/corpus/manifest.json"
ROOT = Path(os.environ.get("STAR_HORIZON_CORPUS", "/mammoth/star_horizon_test_data"))
W, H = 384, 256  # network input size


def stem(name):
    return os.path.splitext(os.path.basename(name))[0]


def dev_samples():
    """[{id, kind, scene_group, frames: [(stem, frame_path, mask_path)]}] for the dev split."""
    out = []
    for s in json.loads(MANIFEST.read_text())["samples"]:
        if s["split"] != "dev":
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


def write_mask(mask, size, path):
    """Mask (H, W) 0/1 at working size, written at the frame's aspect (white = sky)."""
    w, h = size
    out_w = W
    out_h = max(1, round(W * h / w))
    m = cv2.resize(mask.astype(np.uint8) * 255, (out_w, out_h), interpolation=cv2.INTER_NEAREST)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    cv2.imwrite(str(path), m)
