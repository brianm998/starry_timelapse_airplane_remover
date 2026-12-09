"""Render blind contact sheets: one row per outlier group, panels = frame t-1, t, t+1 crops and the group mask.
Labels go to a separate json that is not drawn on the sheet.
usage: render.py <seq_trk.npz> <sequence-substring> <out-prefix> <n_pos> <n_neg> [seed] [min_npix]
"""
import os, sys, json, glob
import numpy as np
import tifffile
from PIL import Image, ImageDraw

ROOT = "/mnt/branch/star_validated"
FR, GID, LAB, USER, HASF, CX, CY, TH, LEN, WID, NPIX = range(11)
PANEL = 200


def read_bin(path):
    a = np.fromfile(path, dtype="<u2")
    out, i = {}, 1
    for _ in range(int(a[0]) if len(a) else 0):
        gid, cnt = int(a[i]), int(a[i + 1])
        out[gid] = a[i + 2:i + 2 + cnt * 3].reshape(-1, 3)
        i += 2 + cnt * 3
    return out


def stretch(c):
    c = c.astype(np.float32)
    lo, hi = np.percentile(c, 1), np.percentile(c, 99.8)
    c = np.clip((c - lo) / max(hi - lo, 1), 0, 1) ** 0.6
    return (c * 255).astype(np.uint8)


def main():
    trk, sub, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
    explicit = sys.argv[4].endswith(".npy")
    npos, nneg = (0, 0) if explicit else (int(sys.argv[4]), int(sys.argv[5]))
    seed = int(sys.argv[6]) if len(sys.argv) > 6 else 1
    min_npix = int(sys.argv[7]) if len(sys.argv) > 7 else 0
    d = np.load(trk)
    rows = d["rows"]
    seqdir = [s for s in sorted(glob.glob(f"{ROOT}/LRT_*-outliers")) if sub in s][0]
    imgdir = seqdir.split("-star-v-")[0]
    files = sorted(f for f in os.listdir(imgdir) if f.endswith(".tiff") or f.endswith(".tif"))
    rng = np.random.default_rng(seed)
    y = rows[:, LAB].astype(int)
    ok = (rows[:, FR] >= 1) & (rows[:, FR] < len(files) - 1) & (rows[:, NPIX] >= min_npix)
    if explicit:
        pick = np.load(sys.argv[4])
        pick = pick[ok[pick]]
    else:
        pi = rng.choice(np.where(ok & (y == 1))[0], npos, replace=False)
        ni = rng.choice(np.where(ok & (y == 0))[0], nneg, replace=False)
        pick = rng.permutation(np.concatenate([pi, ni]))
    mm = {}

    def frame(i):
        if i not in mm:
            try:
                mm[i] = tifffile.memmap(f"{imgdir}/{files[i]}")
            except ValueError:
                mm[i] = tifffile.imread(f"{imgdir}/{files[i]}")
        return mm[i]

    key, per_sheet = [], 10
    for s in range(0, len(pick), per_sheet):
        chunk = pick[s:s + per_sheet]
        sheet = Image.new("RGB", (4 * PANEL + 40, len(chunk) * (PANEL + 4)), (20, 20, 20))
        dr = ImageDraw.Draw(sheet)
        for r, ri in enumerate(chunk):
            row = rows[ri]
            f, gid = int(row[FR]), int(row[GID])
            px = read_bin(f"{seqdir}/{f}/outliers.bin")[gid]
            x0, x1, y0, y1 = px[:, 0].min(), px[:, 0].max(), px[:, 1].min(), px[:, 1].max()
            half = int(max(48, 1.6 * max(x1 - x0, y1 - y0) / 2 + 24))
            cx, cy = int((x0 + x1) // 2), int((y0 + y1) // 2)
            H, W = frame(f).shape[:2]
            a, b = max(0, cy - half), min(H, cy + half)
            c, e = max(0, cx - half), min(W, cx + half)
            for p, ff in enumerate((f - 1, f, f + 1)):
                crop = stretch(np.array(frame(ff)[a:b, c:e]))
                im = Image.fromarray(crop).resize((PANEL, PANEL), Image.LANCZOS)
                sheet.paste(im, (40 + p * PANEL, r * (PANEL + 4)))
            mask = np.zeros((b - a, e - c), dtype=np.uint8)
            inb = (px[:, 1] >= a) & (px[:, 1] < b) & (px[:, 0] >= c) & (px[:, 0] < e)
            mask[px[inb, 1] - a, px[inb, 0] - c] = 255
            sheet.paste(Image.fromarray(mask).resize((PANEL, PANEL), Image.NEAREST).convert("RGB"), (40 + 3 * PANEL, r * (PANEL + 4)))
            n = s + r
            dr.text((4, r * (PANEL + 4) + 4), f"{n}", fill=(255, 255, 0))
            dr.text((4, r * (PANEL + 4) + 20), f"{2*half}px", fill=(160, 160, 160))
            key.append({"n": n, "frame": f, "gid": gid, "label": int(row[LAB]), "user": int(row[USER]), "npix": int(row[NPIX]),
                        "y_frac": float(cy / H), "x_frac": float(cx / W)})
        sheet.save(f"{prefix}_{s // per_sheet}.png")
    json.dump(key, open(f"{prefix}_key.json", "w"))
    print("wrote", len(pick), "tiles")


main()
