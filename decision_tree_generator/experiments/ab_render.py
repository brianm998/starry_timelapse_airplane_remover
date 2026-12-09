"""Contact sheets of the blobs a run removed, by what the labels say about them.

One row per removed blob: the frame before, the frame itself, the frame itself with the blob's pixels in red and
the labelled 0.7.0 blobs under it outlined (green keep, yellow remove), and the frame after.  Crops are the blob's
bounding box plus a margin, scaled to fit the panel.

    python3 ab_render.py <window-dir> <frames-dir> <star_temp-dir> <kind> <out-prefix> [max-rows]

<kind> is wrong (touches only labelled-keep blobs), unknown (touches no labelled blob) or right.
Needs numpy, tifffile and pillow.
"""
import json, os, sys
import numpy as np
import tifffile
from PIL import Image, ImageDraw
from ab_score import read_blobs, read_decisions

PANEL, MARGIN, PER_SHEET, BIG = 360, 40, 6, 500
window_dir, frames_dir, temp_dir, kind, prefix = sys.argv[1:6]
limit = int(sys.argv[6]) if len(sys.argv) > 6 else 60
meta = json.load(open(f"{window_dir}/window.json"))
first, count, edge = meta["first_copied"], meta["count_copied"], 5
files = sorted(f for f in os.listdir(frames_dir) if f.lower().endswith((".tif", ".tiff")))
cache = {}


def frame(rel):
    if rel not in cache:
        if len(cache) > 4:
            cache.pop(next(iter(cache)))
        img = tifffile.imread(f"{frames_dir}/{files[rel]}")
        cache[rel] = img if img.ndim == 2 else img[..., :3].mean(axis=2)
    return cache[rel]


def stretch(c):
    c = c.astype(np.float32)
    lo, hi = np.percentile(c, 1), np.percentile(c, 99.8)
    c = np.clip((c - lo) / max(hi - lo, 1), 0, 1) ** 0.6
    return (c * 255).astype(np.uint8)


def panel(gray, rgb=None):
    img = Image.fromarray(gray).convert("RGB") if rgb is None else Image.fromarray(rgb)
    img.thumbnail((PANEL, PANEL), Image.NEAREST if max(img.size) < PANEL else Image.BILINEAR)
    out = Image.new("RGB", (PANEL, PANEL), (20, 20, 20))
    out.paste(img, ((PANEL - img.width) // 2, (PANEL - img.height) // 2))
    return out


rows = []
for rel in range(edge, count - edge):
    ldir, rdir = f"{window_dir}/labels/{first + rel}", f"{temp_dir}/outliers/{rel}"
    lab, ldec = read_blobs(f"{ldir}/outliers.bin"), read_decisions(f"{ldir}/OutlierGroupPaintData.json")
    run, rdec = read_blobs(f"{rdir}/outliers.bin"), read_decisions(f"{rdir}/OutlierGroupPaintData.json")
    if not lab or not run:
        continue
    h, w = frame(rel).shape
    truth = np.zeros((h, w), dtype=np.uint8)
    for gid, (x, y) in lab.items():
        d = ldec.get(gid)
        if d is not None:
            truth[y, x] = np.maximum(truth[y, x], 2 if d[0] else 1)
    for gid, (x, y) in run.items():
        d = rdec.get(gid)
        if d is None or not d[0]:
            continue
        t = truth[y, x]
        k = "right" if (t == 2).any() else "wrong" if (t == 1).any() else "unknown"
        if k == kind:
            rows.append((rel, gid, x, y, d[1], truth))
    if len(rows) >= limit:
        break

listing = []
for sheet_start in range(0, len(rows), PER_SHEET):
    chunk = rows[sheet_start:sheet_start + PER_SHEET]
    sheet = Image.new("RGB", (PANEL * 4 + 15, (PANEL + 18) * len(chunk)), (0, 0, 0))
    draw = ImageDraw.Draw(sheet)
    for r, (rel, gid, x, y, sc, truth) in enumerate(chunk):
        h, w = frame(rel).shape
        total = len(x)
        x0, x1 = max(0, int(x.min()) - MARGIN), min(w, int(x.max()) + MARGIN + 1)
        y0, y1 = max(0, int(y.min()) - MARGIN), min(h, int(y.max()) + MARGIN + 1)
        box = f"{x1 - x0 - 2 * MARGIN}x{y1 - y0 - 2 * MARGIN}"
        if max(x1 - x0, y1 - y0) > BIG:
            # a sparse blob spanning much of the frame: show the BIG-pixel square holding most of its pixels
            hist, xe, ye = np.histogram2d(x, y, bins=[max(1, w // (BIG // 2)), max(1, h // (BIG // 2))], range=[[0, w], [0, h]])
            i, j = np.unravel_index(hist.argmax(), hist.shape)
            cx, cy = int((xe[i] + xe[i + 1]) / 2), int((ye[j] + ye[j + 1]) / 2)
            x0, y0 = max(0, min(w - BIG, cx - BIG // 2)), max(0, min(h - BIG, cy - BIG // 2))
            x1, y1 = x0 + BIG, y0 + BIG
            inside = (x >= x0) & (x < x1) & (y >= y0) & (y < y1)
            box += f" (showing {BIG}px square with {int(inside.sum())} of its px)"
            x, y = x[inside], y[inside]
        crops = [stretch(frame(i)[y0:y1, x0:x1]) if 0 <= i < len(files) else np.zeros((y1 - y0, x1 - x0), np.uint8) for i in (rel - 1, rel, rel + 1)]
        over = np.stack([crops[1]] * 3, axis=2)
        t = truth[y0:y1, x0:x1]
        over[t == 1] = (over[t == 1] * 0.5 + np.array([0, 110, 0])).astype(np.uint8)
        over[t == 2] = (over[t == 2] * 0.5 + np.array([120, 110, 0])).astype(np.uint8)
        over[y - y0, x - x0] = (255, 40, 40)
        top = r * (PANEL + 18)
        for c, p in enumerate((panel(crops[0]), panel(crops[1]), panel(None, over), panel(crops[2]))):
            sheet.paste(p, (c * (PANEL + 5), top + 18))
        text = f"#{sheet_start + r}  frame {first + rel}  blob {gid}  {total} px  box {box}  score {sc:.3f}   [before | frame | blob red, labels: green keep, yellow remove | after]"
        draw.text((4, top + 3), text, fill=(230, 230, 230))
        listing.append(dict(n=sheet_start + r, frame=first + rel, blob=gid, pixels=total, score=sc))
    name = f"{prefix}_{kind}_{sheet_start // PER_SHEET}.png"
    sheet.save(name)
    print("wrote", name)
json.dump(listing, open(f"{prefix}_{kind}.json", "w"), indent=1)
print(kind, len(rows))
