"""Score one end-to-end cli run against the hand labels of the same frames.

The labels are the star 0.7.0 blobs of a labelled sequence (outliers.bin + OutlierGroupPaintData.json per frame).
A run of today's cli finds its own blobs, so the two are matched by pixel overlap in frame coordinates:

  recall     of the labelled-remove blobs, how many are touched by a blob the run removes
             (also by pixels: how much of the labelled-remove area lies under removed blobs)
  precision  of the blobs the run removes, how many touch a labelled-remove blob; the rest either touch only
             labelled-keep blobs (wrong) or touch no labelled blob at all (unknown: 0.7.0 never showed it)

A missed labelled-remove blob is put in one of three bins: no blob of the run touches it, only trashed blobs
(the isolated pre-filter) touch it, or a blob the all-features classifier kept touches it.

    python3 ab_score.py <window-dir> <star_temp-dir> [--edge N] [--json out.json]

<window-dir> holds window.json and labels/<absolute frame>/…; <star_temp-dir> is the run's star_temp_<name>.
Frames within N (default 5) of either end of the copied range are not scored.
"""
import json, os, sys
import numpy as np


def read_blobs(path):
    """outliers.bin / dust.bin: u16 count, then per blob u16 id, u16 npixels, npixels x (x, y, intensity)."""
    if not os.path.exists(path):
        return {}
    words = np.fromfile(path, dtype="<u2")
    if len(words) == 0:
        return {}
    out, i = {}, 1
    for _ in range(int(words[0])):
        if i + 2 > len(words):
            break
        gid, n = int(words[i]), int(words[i + 1])
        body = words[i + 2:i + 2 + 3 * n].reshape(-1, 3)
        out[gid] = (body[:, 0].astype(np.int64), body[:, 1].astype(np.int64))
        i += 2 + 3 * n
    return out


def read_decisions(path):
    """id -> (remove?, score or None, source)."""
    if not os.path.exists(path):
        return {}
    flat = json.load(open(path))
    out = {}
    for gid, reason in zip(flat[0::2], flat[1::2]):
        if "userSelected" in reason:
            out[int(gid)] = (bool(reason["userSelected"]["_0"]), None, "user")
        else:
            score = reason["fromClassifier"]["_0"]
            score = float(score) if not isinstance(score, str) else float(score)
            out[int(gid)] = (score > 0, score, "classifier")
    return out


def score(window_dir, temp_dir, edge=5):
    meta = json.load(open(f"{window_dir}/window.json"))
    first, count = meta["first_copied"], meta["count_copied"]
    tot = dict(frames=0, label_remove=0, label_keep=0, label_remove_px=0,
               hit=0, hit_half=0, hit_px=0, miss_undetected=0, miss_trashed=0, miss_kept=0,
               run_blobs=0, run_trash=0, run_removed=0, run_removed_px=0,
               removed_right=0, removed_wrong=0, removed_unknown=0,
               removed_right_px=0, removed_wrong_px=0, removed_unknown_px=0,
               run_undecided=0)
    per_frame = []
    for rel in range(edge, count - edge):
        absolute = first + rel
        ldir, rdir = f"{window_dir}/labels/{absolute}", f"{temp_dir}/outliers/{rel}"
        lab_blobs = read_blobs(f"{ldir}/outliers.bin")
        lab_dec = read_decisions(f"{ldir}/OutlierGroupPaintData.json")
        run_blobs = read_blobs(f"{rdir}/outliers.bin")
        run_trash = read_blobs(f"{rdir}/dust.bin")
        run_dec = read_decisions(f"{rdir}/OutlierGroupPaintData.json")
        if not lab_blobs or not os.path.isdir(rdir):
            continue
        w = 1 + max([int(x.max()) for x, _ in list(lab_blobs.values()) + list(run_blobs.values()) + list(run_trash.values())])
        h = 1 + max([int(y.max()) for _, y in list(lab_blobs.values()) + list(run_blobs.values()) + list(run_trash.values())])
        # what the run did with each pixel: 0 nothing, 1 trashed, 2 kept, 3 removed
        state = np.zeros((h, w), dtype=np.uint8)
        for x, y in run_trash.values():
            state[y, x] = np.maximum(state[y, x], 1)
        removed_ids = []
        for gid, (x, y) in run_blobs.items():
            dec = run_dec.get(gid)
            if dec is None:
                tot["run_undecided"] += 1
            if dec is not None and dec[0]:
                removed_ids.append(gid)
                state[y, x] = 3
            else:
                state[y, x] = np.maximum(state[y, x], 2)
        # the labels: 0 nothing, 1 keep, 2 remove
        truth = np.zeros((h, w), dtype=np.uint8)
        f = dict(frame=absolute, label_remove=0, hit=0, removed=len(removed_ids), removed_right=0, removed_wrong=0)
        for gid, (x, y) in lab_blobs.items():
            dec = lab_dec.get(gid)
            if dec is None:
                continue
            if dec[0]:
                truth[y, x] = 2
            else:
                truth[y, x] = np.maximum(truth[y, x], 1)
        for gid, (x, y) in lab_blobs.items():
            dec = lab_dec.get(gid)
            if dec is None:
                continue
            if not dec[0]:
                tot["label_keep"] += 1
                continue
            s = state[y, x]
            under = int((s == 3).sum())
            tot["label_remove"] += 1
            tot["label_remove_px"] += len(x)
            tot["hit_px"] += under
            f["label_remove"] += 1
            if under > 0:
                tot["hit"] += 1
                f["hit"] += 1
                if under * 2 >= len(x):
                    tot["hit_half"] += 1
            elif (s == 2).any():
                tot["miss_kept"] += 1
            elif (s == 1).any():
                tot["miss_trashed"] += 1
            else:
                tot["miss_undetected"] += 1
        for gid in removed_ids:
            x, y = run_blobs[gid]
            t = truth[y, x]
            if (t == 2).any():
                kind = "right"
            elif (t == 1).any():
                kind = "wrong"
            else:
                kind = "unknown"
            tot[f"removed_{kind}"] += 1
            tot[f"removed_{kind}_px"] += len(x)
            if kind != "unknown":
                f[f"removed_{kind}"] += 1
            tot["run_removed_px"] += len(x)
        tot["frames"] += 1
        tot["run_blobs"] += len(run_blobs)
        tot["run_trash"] += len(run_trash)
        tot["run_removed"] += len(removed_ids)
        per_frame.append(f)
    return tot, per_frame


def summary(tot):
    r = tot["hit"] / max(1, tot["label_remove"])
    judged = tot["removed_right"] + tot["removed_wrong"]
    p = tot["removed_right"] / max(1, judged)
    lines = [
        f"frames scored            {tot['frames']}",
        f"labelled remove / keep   {tot['label_remove']} / {tot['label_keep']}",
        f"run blobs kept or removed {tot['run_blobs']}   trashed {tot['run_trash']}   removed {tot['run_removed']}   undecided {tot['run_undecided']}",
        f"recall (blobs)           {r:.3f}  ({tot['hit']} of {tot['label_remove']}; {tot['hit_half']} with half their pixels covered)",
        f"recall (pixels)          {tot['hit_px'] / max(1, tot['label_remove_px']):.3f}",
        f"missed: kept by the all classifier {tot['miss_kept']}, trashed by the pre-filter {tot['miss_trashed']}, no blob {tot['miss_undetected']}",
        f"removed: right {tot['removed_right']}, wrong {tot['removed_wrong']}, on nothing labelled {tot['removed_unknown']}",
        f"precision (labelled)     {p:.3f}",
        f"removed pixels: right {tot['removed_right_px']}, wrong {tot['removed_wrong_px']}, unlabelled {tot['removed_unknown_px']}",
    ]
    return "\n".join(lines)


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    edge = int(sys.argv[sys.argv.index("--edge") + 1]) if "--edge" in sys.argv else 5
    if "--edge" in sys.argv:
        args.remove(str(edge))
    out = sys.argv[sys.argv.index("--json") + 1] if "--json" in sys.argv else None
    if out:
        args.remove(out)
    tot, per_frame = score(args[0], args[1], edge)
    print(summary(tot))
    if out:
        json.dump(dict(total=tot, frames=per_frame), open(out, "w"), indent=1)
