"""Cross-frame linking of outlier groups from their pixels, in sky-fixed coordinates.

These sequences were processed without star alignment, so stars are outliers too and drift between frames.
Step 1 measures that drift per image cell (mode of nearest-neighbour displacements) and marks groups that have a
partner exactly one sky-drift away in the next/previous frame as "sky-static" (stars).
Step 2 links the remaining streak-like groups: both lie on each other's line, point the same way, and the second is
displaced along that line (relative to the sky) by about a streak length. Links are joined into tracks.
Row layout in: [frame, gid, label, user, hasfeat, cx, cy, theta, length, width, npix, vmean, vmax] + 35 features.
"""
import sys
import numpy as np
from scipy.spatial import cKDTree

FR, GID, LAB, USER, HASF, CX, CY, TH, LEN, WID, NPIX, VMEAN, VMAX = range(13)
NF0 = 13
GX, GY = 6, 4          # drift grid
TRACK_NAMES = ["isStreak", "skyStatic", "nPrev", "nNext", "qPrev", "qNext", "sidesLinked", "constVel",
               "trackGroups", "trackFrameSpan", "relSpeed", "relSpeedOverLen"]


def angdiff(a, b):
    d = np.abs(a - b) % np.pi
    return np.minimum(d, np.pi - d)


def sky_drift(rows, fr, frames, W, H, rng):
    """mode of (dx, dy) to neighbours in the next frame, per grid cell"""
    R = 40
    hist = np.zeros((GY, GX, 2 * R + 1, 2 * R + 1))
    pick = rng.choice(frames[:-1], min(250, len(frames) - 1), replace=False)
    fset = set(frames.tolist())
    for f in pick:
        if f + 1 not in fset:
            continue
        A, B = rows[fr == f], rows[fr == f + 1]
        if len(A) == 0 or len(B) == 0:
            continue
        tb = cKDTree(B[:, [CX, CY]])
        for i, nb in enumerate(tb.query_ball_point(A[:, [CX, CY]], R)):
            if not nb:
                continue
            gx = min(int(A[i, CX] / W * GX), GX - 1); gy = min(int(A[i, CY] / H * GY), GY - 1)
            dx = np.clip(np.round(B[nb, CX] - A[i, CX]).astype(int) + R, 0, 2 * R)
            dy = np.clip(np.round(B[nb, CY] - A[i, CY]).astype(int) + R, 0, 2 * R)
            np.add.at(hist[gy, gx], (dy, dx), 1)
    v = np.zeros((GY, GX, 2)); conf = np.zeros((GY, GX))
    for gy in range(GY):
        for gx in range(GX):
            h = hist[gy, gx]
            # smooth 3x3 then take the peak
            hs = sum(np.roll(np.roll(h, a, 0), b, 1) for a in (-1, 0, 1) for b in (-1, 0, 1))
            k = np.unravel_index(np.argmax(hs), hs.shape)
            v[gy, gx] = (k[1] - R, k[0] - R)
            conf[gy, gx] = hs[k] / max(h.sum(), 1)
    return v, conf


def run(rows, min_len=7.0, min_aspect=2.0, max_gap=2, verbose=True):
    n = len(rows)
    rows = rows[np.argsort(rows[:, FR], kind="stable")]
    fr = rows[:, FR].astype(int)
    frames = np.unique(fr)
    W, H = rows[:, CX].max() + 1, rows[:, CY].max() + 1
    rng = np.random.default_rng(0)
    v, conf = sky_drift(rows, fr, frames, W, H, rng)
    gxi = np.minimum((rows[:, CX] / W * GX).astype(int), GX - 1); gyi = np.minimum((rows[:, CY] / H * GY).astype(int), GY - 1)
    vsky = v[gyi, gxi]                                    # per group
    if verbose:
        print("   sky drift px/frame per cell (dx,dy):", [tuple(int(q) for q in v[gy, gx]) for gy in range(GY) for gx in (0, GX - 1)],
              "peak share %.2f" % conf.mean())
    start = {f: i for f, i in zip(frames, np.searchsorted(fr, frames))}
    end = {f: i for f, i in zip(frames, np.searchsorted(fr, frames, side="right"))}
    trees = {}

    def tree(f):
        if f not in trees:
            trees[f] = cKDTree(rows[start[f]:end[f], [CX, CY]])
        return trees[f]

    # step 1: sky-static partners
    sky = np.zeros(n)
    for f in frames:
        sl = slice(start[f], end[f])
        for sgn in (1, -1):
            g = f + sgn
            if g not in start:
                continue
            dist, _ = tree(g).query(rows[sl, [CX, CY]] + sgn * vsky[sl], k=1)
            sky[sl] += dist <= 3.0
        if len(trees) > 6:
            for k in [k for k in trees if k < f - 2]:
                del trees[k]
    trees.clear()

    # step 2: links between streak-like, non-sky-static groups
    streak = (rows[:, LEN] >= min_len) & (rows[:, LEN] / np.maximum(rows[:, WID], 1.0) >= min_aspect)
    cand = streak & (sky == 0)
    idx_by = {f: np.where(cand[start[f]:end[f]])[0] + start[f] for f in frames}
    LA, LB, LQ, LDX, LDY = [], [], [], [], []
    for f in frames:
        ia = idx_by[f]
        if len(ia) == 0:
            continue
        A = rows[ia]
        for gap in range(1, max_gap + 1):
            ib = idx_by.get(f + gap)
            if ib is None or len(ib) == 0:
                continue
            B = rows[ib]
            dx = B[None, :, CX] - A[:, None, CX] - gap * vsky[ia][:, None, 0]     # displacement relative to the sky
            dy = B[None, :, CY] - A[:, None, CY] - gap * vsky[ia][:, None, 1]
            dist = np.hypot(dx, dy)
            La, Lb = A[:, None, LEN], B[None, :, LEN]
            Lmax = np.maximum(La, Lb)
            ok = (dist >= np.maximum(8.0, 0.5 * Lmax)) & (dist <= gap * (4.0 * Lmax + 60.0))
            ok &= (np.minimum(La, Lb) / Lmax) >= 0.33
            ok &= angdiff(A[:, None, TH], B[None, :, TH]) <= np.radians(8)
            rdx = B[None, :, CX] - A[:, None, CX]; rdy = B[None, :, CY] - A[:, None, CY]   # raw, for collinearity
            ok &= angdiff(np.arctan2(rdy, rdx), A[:, None, TH]) <= np.radians(8)
            pa = np.abs(-rdx * np.sin(A[:, None, TH]) + rdy * np.cos(A[:, None, TH]))
            pb = np.abs(-rdx * np.sin(B[None, :, TH]) + rdy * np.cos(B[None, :, TH]))
            tol = 4.0 + 0.04 * np.hypot(rdx, rdy)
            ok &= (pa <= tol) & (pb <= tol)
            a, b = np.where(ok)
            LA.append(ia[a]); LB.append(ib[b]); LQ.append(1.0 / (1.0 + (pa[a, b] + pb[a, b]) / tol[a, b]))
            LDX.append(dx[a, b] / gap); LDY.append(dy[a, b] / gap)
    LA, LB = np.concatenate(LA), np.concatenate(LB)
    LQ, LDX, LDY = np.concatenate(LQ), np.concatenate(LDX), np.concatenate(LDY)

    nprev = np.zeros(n); nnext = np.zeros(n); qprev = np.zeros(n); qnext = np.zeros(n)
    vprev = np.full((n, 2), np.nan); vnext = np.full((n, 2), np.nan)
    relspeed = np.zeros(n)
    parent = np.arange(n)

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for a, b, qq, ddx, ddy in zip(LA, LB, LQ, LDX, LDY):
        nnext[a] += 1; nprev[b] += 1
        sp = float(np.hypot(ddx, ddy))
        if qq > qnext[a]:
            qnext[a] = qq; vnext[a] = (ddx, ddy)
        if qq > qprev[b]:
            qprev[b] = qq; vprev[b] = (ddx, ddy)
        relspeed[a] = max(relspeed[a], sp); relspeed[b] = max(relspeed[b], sp)
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[ra] = rb
    root = np.array([find(i) for i in range(n)])
    _, inv, counts = np.unique(root, return_inverse=True, return_counts=True)
    tracklen = counts[inv].astype(float)
    fmin = np.full(len(counts), 10 ** 9); fmax = np.full(len(counts), -1)
    np.minimum.at(fmin, inv, fr); np.maximum.at(fmax, inv, fr)
    span = (fmax - fmin + 1)[inv].astype(float)
    with np.errstate(invalid="ignore"):
        dv = np.hypot(vprev[:, 0] - vnext[:, 0], vprev[:, 1] - vnext[:, 1])
        sp = 0.5 * (np.hypot(vprev[:, 0], vprev[:, 1]) + np.hypot(vnext[:, 0], vnext[:, 1]))
        constvel = np.where(np.isfinite(dv), 1.0 - np.minimum(dv / np.maximum(sp, 1.0), 1.0), 0.0)
    feats = np.column_stack([streak.astype(float), sky, np.minimum(nprev, 3), np.minimum(nnext, 3), qprev, qnext,
                             (nprev > 0).astype(float) + (nnext > 0), constvel, np.minimum(tracklen, 50),
                             np.minimum(span, 50), np.minimum(relspeed, 2000), relspeed / np.maximum(rows[:, LEN], 1.0)])
    return rows, feats, inv


def report(path, rows, tf, tid):
    y = rows[:, LAB].astype(int)
    S = {n: i for i, n in enumerate(TRACK_NAMES)}
    linked, both = tf[:, S["sidesLinked"]] >= 1, tf[:, S["sidesLinked"]] >= 2
    px = rows[:, NPIX]
    print(f"== {path}: {len(rows)} groups, {y.sum()} labelled remove ({100*y.mean():.2f}%), frames {len(np.unique(rows[:, FR]))}")
    print(f"   streak-shaped: of removes {tf[y==1,0].mean():.3f}, of keeps {tf[y==0,0].mean():.4f}")
    print(f"   sky-static (a partner one sky-drift away): of removes {(tf[y==1,1]>0).mean():.3f}, of keeps {(tf[y==0,1]>0).mean():.3f}")
    for tag, m in (("linked to >=1 neighbour frame", linked), ("linked on both sides", both),
                   ("both sides + constant velocity", both & (tf[:, S["constVel"]] >= 0.7)),
                   ("track spans >=3 frames", tf[:, S["trackFrameSpan"]] >= 3)):
        tp, fp = int((m & (y == 1)).sum()), int((m & (y == 0)).sum())
        print(f"   {tag:32s}: {m.sum():7d} groups  precision {tp/max(tp+fp,1):.3f}  recall of removes {tp/max(y.sum(),1):.3f}"
              f"  pixel-weighted recall {px[m & (y==1)].sum()/max(px[y==1].sum(),1):.3f}")
    ntr = tid.max() + 1
    cnt = np.bincount(tid, minlength=ntr); pos = np.bincount(tid, weights=y, minlength=ntr)
    multi = cnt >= 2
    mixed = multi & (pos > 0) & (pos < cnt)
    print(f"   tracks (>=2 groups): {multi.sum()} covering {cnt[multi].sum()} groups; "
          f"all-remove {int((multi & (pos==cnt)).sum())} ({int(cnt[multi & (pos==cnt)].sum())} groups), "
          f"all-keep {int((multi & (pos==0)).sum())} ({int(cnt[multi & (pos==0)].sum())} groups), "
          f"mixed {int(mixed.sum())} ({int(pos[mixed].sum())} remove / {int((cnt-pos)[mixed].sum())} keep)")
    haspos = multi & (pos > 0)
    print(f"   removes inside tracks: {pos[multi].sum()/max(y.sum(),1):.3f} of all removes, in {int(haspos.sum())} tracks "
          f"=> {pos[haspos].sum()/max(haspos.sum(),1):.1f} labelled groups per track")
    iso = (y == 1) & ~linked
    print(f"   removes with no link: {iso.sum()} ({iso.sum()/max(y.sum(),1):.3f}); streak-shaped among them {int((iso & (tf[:,0]==1)).sum())}; "
          f"sky-static among them {int((iso & (tf[:,1]>0)).sum())}; median npix {np.median(px[iso]) if iso.any() else 0:.0f} "
          f"(linked removes median npix {np.median(px[(y==1) & linked]) if ((y==1)&linked).any() else 0:.0f})")


if __name__ == "__main__":
    for path in sys.argv[1:]:
        rows, tf, tid = run(np.load(path)["rows"])
        report(path, rows, tf, tid)
        np.savez_compressed(path.replace(".npz", "_trk.npz"), rows=rows, tf=tf, tid=tid)
