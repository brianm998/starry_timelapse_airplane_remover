"""Turn out-of-fold probabilities (train_unet.py) and the shipped detector's masks into the
candidate mask directories corpus-eval --masks-dir scores.  DEV samples only.

    python predict_masks.py PROBS_DIR SHIPPED_DIR OUT_DIR [--tiles]

OUT/unet/            (a) U-Net alone, per-column single-step boundary
OUT/blend/           (b) U-Net probability averaged with the shipped mask (prior approximation)
OUT/tiles/           (c) TileClassifier on a 32px tile grid (needs coremltools; macOS only)
"""
import argparse
import os
import time

import cv2
import numpy as np

import common


def shipped_mask(path):
    m = cv2.imread(path, cv2.IMREAD_GRAYSCALE)
    m = cv2.resize(m, (common.W, common.H), interpolation=cv2.INTER_NEAREST)
    return (m > 127).astype(np.float32)


def tile_prob(model, frame_path):
    """Sky probability map from 32x32 tiles on a 768-wide copy, stride 32, nearest upsample."""
    img = cv2.imread(str(frame_path), cv2.IMREAD_UNCHANGED)
    h, w = img.shape[:2]
    img = img.astype(np.float32)
    img = img[..., :3] if img.ndim == 3 else np.stack([img] * 3, -1)
    img = img / (65535.0 if img.max() > 255 else 255.0)
    tw = 768; th = max(32, round(tw * h / w / 32) * 32)
    img = cv2.resize(img, (tw, th), interpolation=cv2.INTER_AREA)
    lo, hi = np.percentile(img.mean(-1), 1), np.percentile(img.mean(-1), 99.5)
    img = (np.clip((img - lo) / max(hi - lo, 1e-4), 0, 1) ** 0.5 * 255).astype(np.uint8)
    from PIL import Image
    grid = np.zeros((th // 32, tw // 32), np.float32)
    for r in range(grid.shape[0]):
        for c in range(grid.shape[1]):
            tile = Image.fromarray(img[r*32:(r+1)*32, c*32:(c+1)*32, ::-1].copy())
            probs = model.predict({"image": tile})["classLabel_probs"]
            grid[r, c] = 1 - probs["earth"]
    up = cv2.resize(grid, (common.W, common.H), interpolation=cv2.INTER_NEAREST)
    return up


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("probs"); ap.add_argument("shipped"); ap.add_argument("out")
    ap.add_argument("--tiles", action="store_true")
    a = ap.parse_args()
    model = None
    if a.tiles:
        import coremltools as ct
        model = ct.models.CompiledMLModel(str(common.REPO / "StarCore/Sources/StarCore/Resources/tile_classifier.mlmodelc"))
    tile_ms = []
    for s in common.dev_samples():
        for st, fp, _ in s["frames"]:
            size = tuple(cv2.imread(str(fp), cv2.IMREAD_UNCHANGED).shape[1::-1])
            p = np.load(os.path.join(a.probs, s["id"], st + ".npy")).astype(np.float32)
            cands = [("unet", p)]
            sp = os.path.join(a.shipped, s["id"], st + ".png")
            if os.path.exists(sp):  # blend needs the shipped masks (corpus-eval --dump-masks)
                cands.append(("blend", 0.5 * p + 0.5 * shipped_mask(sp)))
            for name, prob in cands:
                common.write_mask(common.column_split(prob), size,
                                  os.path.join(a.out, name, s["id"], st + ".png"))
            if model is not None:
                t = time.perf_counter()
                tp = tile_prob(model, fp)
                tile_ms.append((time.perf_counter() - t) * 1e3)
                common.write_mask(common.column_split(tp), size,
                                  os.path.join(a.out, "tiles", s["id"], st + ".png"))
    if tile_ms:
        print(f"tiles: median {sorted(tile_ms)[len(tile_ms)//2]:.0f} ms per frame (coremltools, includes decode)")


if __name__ == "__main__":
    main()
