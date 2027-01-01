"""Held-out precision and recall of a refit against the forests that ran, on the same blobs.

    compare_forests.py prepare --run SEQ=DIR ... --size SEQ=WxH ... [--labels BASE] --out labelled.csv
    compare_forests.py compare --table labelled.csv --run SEQ=DIR ... --model-dir OUT --out compare.md
                               [--leave-one-out]

DIR holds outliers/<frame>/ (outliers.bin, dust.bin, outlier_data.csv, OutlierGroupPaintData.json) from a run made
with STAR_CLASSIFIER=legacy. `prepare` writes the labelled table (overlap_table.py, trashed blobs included) without
the blobs star discards by size before any classifier sees them. `compare` needs train.py's OUT (report.json,
oof.npz) from that table; it exits 1 unless the refit beats the forests on both precision and recall, pooled and
as the mean over sequences.

--leave-one-out changes only the refit's decision threshold (docs/decisions/4513-classifier-threshold.md): each
sequence is scored with the threshold train.choose_thresholds picks from the other sequences' saved scores.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import polars as pl

import overlap_table
from ab_score import read_decisions  # on the path through overlap_table

SMALL_TRASH_MAX = 30  # StarCore Constants.smallTrashMax
REFERENCE_LONG_SIDE = 6000.0  # StarCore FrameScale


def size_floor(center_y, width, height):
    """FrameOutlierProcessor.smallTrashFloor, all in pixels: blobs of at most this size are trash unclassified."""
    factor = max(width, height) / REFERENCE_LONG_SIDE
    return np.trunc(SMALL_TRASH_MAX * factor * factor * (1.0 - np.asarray(center_y, dtype=np.float64) / height))


def read(path):
    text = [c for c in ("sequence", "source")]
    schema = {c: pl.Float64 for c in overlap_table.FEATURES} | {c: pl.String for c in text}
    return pl.read_csv(path, schema_overrides=schema)


def prepare(runs, sizes, labels_base, out_path):
    counts = overlap_table.build(runs, labels_base, out_path, include_trashed=True)
    df = read(out_path)
    floor = np.zeros(len(df))
    pixels = np.zeros(len(df))
    seq = df["sequence"].to_numpy()
    # star writes size as a fraction of the frame's area and centerY as a fraction of its height
    size = df["size"].to_numpy()
    center_y = df["centerY"].to_numpy()
    for name, (w, h) in sizes.items():
        m = seq == name
        floor[m] = size_floor(center_y[m] * h, w, h)
        pixels[m] = np.rint(size[m] * w * h)
    missing = set(seq) - set(sizes)
    if missing:
        raise SystemExit(f"no --size for {', '.join(sorted(missing))}")
    kept = df.filter(pl.Series(pixels > floor))
    kept.write_csv(out_path)
    print(overlap_table.report(counts))
    print(f"rows {len(df)}, below the size floor and dropped {len(df) - len(kept)}, written {len(kept)}")
    return kept


def old_removals(df, runs):
    """What the run removed: the paint data's decision; a blob without one (trash) is not removed."""
    decisions = {}
    out = np.zeros(len(df), dtype=bool)
    undecided = 0
    for i, (seq, frame, group) in enumerate(df.select("sequence", "frame", "group").iter_rows()):
        key = (seq, frame)
        if key not in decisions:
            decisions[key] = read_decisions(f"{runs[seq]}/outliers/{frame}/OutlierGroupPaintData.json")
        d = decisions[key].get(group)
        if d is None:
            undecided += 1
        else:
            out[i] = d[0]
    return out, undecided


def precision_recall(label, removed):
    tp = int((removed & (label == 1)).sum())
    return (tp / int(removed.sum()) if removed.sum() else 0.0,
            tp / int((label == 1).sum()) if (label == 1).any() else 0.0)


def compare(df, old, new):
    """(markdown table, whether the refit beats the forests)."""
    label = df["label"].to_numpy()
    seq = df["sequence"].to_numpy()
    lines = ["| sequence | rows | removals | forests precision | forests recall | refit precision | refit recall |",
             "|---|---|---|---|---|---|---|"]
    folds = []
    for s in sorted(set(seq)):
        m = seq == s
        v = (*precision_recall(label[m], old[m]), *precision_recall(label[m], new[m]))
        folds.append(v)
        lines.append(f"| {s} | {m.sum()} | {int(label[m].sum())} | " + " | ".join(f"{x:.4f}" for x in v) + " |")
    mean = tuple(np.mean(folds, axis=0))
    pooled = (*precision_recall(label, old), *precision_recall(label, new))
    for name, v in (("mean", mean), ("pooled", pooled)):
        lines.append(f"| {name} | {len(df) if name == 'pooled' else ''} | "
                     f"{int(label.sum()) if name == 'pooled' else ''} | " + " | ".join(f"{x:.4f}" for x in v) + " |")
    beats = all(v[2] > v[0] and v[3] > v[1] for v in (mean, pooled))
    lines += ["", f"Refit beats the forests on precision and recall (mean and pooled): {'yes' if beats else 'NO'}"]
    return "\n".join(lines) + "\n", beats


def false_positives(df, old, new):
    """One line per sequence: how many kept blobs each arm removes."""
    keep = df["label"].to_numpy() == 0
    seq = df["sequence"].to_numpy()
    return "".join(f"False positives for {s}: forests {int((old & keep & (seq == s)).sum())}, "
                   f"refit {int((new & keep & (seq == s)).sum())}\n" for s in sorted(set(seq)))


def leave_one_out_thresholds(label, seq, prob):
    """{sequence: decision threshold chosen from every other sequence's rows}."""
    from train import choose_thresholds  # lightgbm, only needed here

    return {s: choose_thresholds(label[seq != s], prob[seq != s])[0] for s in sorted(set(seq))}


def refit_removals(model_dir, decision=None):
    """Which rows the refit removes; `decision` (per row) replaces the report's decision threshold."""
    report = json.loads((Path(model_dir) / "report.json").read_text())["treeTypes"]
    prob = np.load(Path(model_dir) / "oof.npz")
    if decision is None:
        decision = report["all"]["decisionThreshold"]
    return (prob["isolated"] > report["isolated"]["trashThreshold"]) & (prob["all"] > decision)


def pairs(items):
    return dict(x.split("=", 1) for x in items)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["prepare", "compare"])
    ap.add_argument("--run", action="append", required=True, metavar="SEQUENCE=DIR")
    ap.add_argument("--size", action="append", default=[], metavar="SEQUENCE=WxH")
    ap.add_argument("--labels", default=overlap_table.BASE)
    ap.add_argument("--table")
    ap.add_argument("--model-dir")
    ap.add_argument("--out", required=True)
    ap.add_argument("--leave-one-out", action="store_true")
    a = ap.parse_args(argv)
    runs = pairs(a.run)
    if a.command == "prepare":
        sizes = {s: tuple(map(float, v.split("x"))) for s, v in pairs(a.size).items()}
        prepare(runs, sizes, a.labels, a.out)
        return 0
    df = read(a.table)
    old, undecided = old_removals(df, runs)
    prob = np.load(Path(a.model_dir) / "oof.npz")["all"]
    if len(prob) != len(df):
        raise SystemExit(f"oof.npz has {len(prob)} rows, the table {len(df)}: train on this table first")
    decision, note = None, ""
    if a.leave_one_out:
        seq = df["sequence"].to_numpy()
        chosen = leave_one_out_thresholds(df["label"].to_numpy(), seq, prob)
        decision = np.array([chosen[s] for s in seq])
        note = "".join(f"Decision threshold for {s}, from the other sequences: {t:.6f}\n" for s, t in chosen.items())
    new = refit_removals(a.model_dir, decision)
    md, beats = compare(df, old, new)
    md += note + false_positives(df, old, new)
    md += f"Rows with no forest decision (the pre-filter's trash, counted as not removed): {undecided}\n"
    Path(a.out).write_text(md)
    print(md)
    return 0 if beats else 1


if __name__ == "__main__":
    sys.exit(main())
