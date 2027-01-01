"""Turn out-of-fold probabilities (train_unet.py) and the shipped detector's masks into the
candidate mask directories corpus-eval --masks-dir scores.  DEV samples only.

    python predict_masks.py PROBS_DIR SHIPPED_DIR OUT_DIR

OUT/unet/            (a) U-Net alone, per-column single-step boundary
OUT/smooth/          (a) with common.smooth_split() in place of the per-column boundary
OUT/blend/           (b) U-Net probability averaged with the shipped mask (prior approximation)
"""
import argparse
import os

import cv2
import numpy as np

import common


def shipped_mask(path):
    m = cv2.imread(path, cv2.IMREAD_GRAYSCALE)
    m = cv2.resize(m, (common.W, common.H), interpolation=cv2.INTER_NEAREST)
    return (m > 127).astype(np.float32)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("probs"); ap.add_argument("shipped"); ap.add_argument("out")
    ap.add_argument("--size", default="1536x1024", help="the size train_unet.py ran at")
    a = ap.parse_args()
    common.set_size(*map(int, a.size.split("x")))
    for s in common.dev_samples():
        for st, fp, _ in s["frames"]:
            size = tuple(cv2.imread(str(fp), cv2.IMREAD_UNCHANGED).shape[1::-1])
            p = np.load(os.path.join(a.probs, s["id"], st + ".npy")).astype(np.float32)
            cands = [("unet", p)]
            sp = os.path.join(a.shipped, s["id"], st + ".png")
            if os.path.exists(sp):  # blend needs the shipped masks (corpus-eval --dump-masks)
                cands.append(("blend", 0.5 * p + 0.5 * shipped_mask(sp)))
            common.write_mask(common.smooth_split(p), size, os.path.join(a.out, "smooth", s["id"], st + ".png"))
            for name, prob in cands:
                common.write_mask(common.column_split(prob), size,
                                  os.path.join(a.out, name, s["id"], st + ".png"))


if __name__ == "__main__":
    main()
