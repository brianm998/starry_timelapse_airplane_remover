"""Score model files on a 1.0 labelled table (from overlap_table.py), per sequence, and the 12-22 px blobs.

    python3 score_models.py --table labelled.csv --model all=first_all.json --model refit=out/outlier_all.json
        [--report out/report.json]

First models: `git show e9a89b2bb:decision_tree_generator/trainer/models/outlier_all.json > first_all.json`.
Prints average precision per sequence for each model (a model fitted on the same sequences is not held out; the
refit's held-out figure is the one in report.json) and, for rows of size 12 to 22 that overlap nothing or only
keeps (--include-unlabelled table), how many each model would remove.
"""
from __future__ import annotations

import argparse
import json
import sys

import numpy as np
import polars as pl
from sklearn.metrics import average_precision_score

import starmodel
from starmodel import FEATURES


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--table", required=True)
    ap.add_argument("--model", action="append", required=True, metavar="NAME=FILE")
    ap.add_argument("--report")
    a = ap.parse_args(argv)
    schema = {c: pl.Float64 for c in FEATURES}
    schema["label"] = pl.Int64
    df = pl.read_csv(a.table, schema_overrides=schema)
    x = df.select(FEATURES).to_numpy()
    label, seq, source = df["label"].to_numpy(), df["sequence"].to_numpy(), df["source"].to_numpy()
    size = df["size"].to_numpy()
    models = {n: json.load(open(f)) for n, f in (m.split("=", 1) for m in a.model)}
    scores = {n: starmodel.evaluate(m, x)["score"] for n, m in models.items()}
    labelled = source != "none"
    for name, sc in scores.items():
        print(f"{name}: average precision per sequence (labelled rows)")
        for s in sorted(set(seq)):
            m = (seq == s) & labelled
            if label[m].sum() == 0:
                print(f"  {s}: no removals")
                continue
            print(f"  {s}: {average_precision_score(label[m], sc[m]):.4f}  rows {m.sum()} removals {label[m].sum()}")
    if a.report:
        rep = json.load(open(a.report))
        for t, r in rep.get("treeTypes", {}).items():
            for f in r.get("folds", []):
                print(f"refit {t} held-out {f['sequence']}: {json.dumps({k: v for k, v in f.items() if 'recision' in k})}")
    small = (size >= 12) & (size <= 22) & (label == 0)
    print("size 12-22 blobs touching nothing or only keeps (removed = score > 0)")
    for s in sorted(set(seq)):
        m = small & (seq == s)
        for name, sc in scores.items():
            print(f"  {s} {name}: {m.sum()} blobs, removed {(sc[m] > 0).sum()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
