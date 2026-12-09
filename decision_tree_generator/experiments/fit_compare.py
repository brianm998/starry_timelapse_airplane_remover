"""Which rows should the shipped model be fitted on: the labelled table, or the big legacy set?

The big set (positive_data.csv / negative_data.csv, no identity) holds the table's sequences plus others, so
a model fitted on it cannot be scored on the table as it stands. Here each table sequence X is held out of
BOTH training sets: its rows are found in the big set by their feature values and removed. Then

    table fold:  train on the other table sequences        -> predict X
    big fold:    train on the big set minus X's rows        -> predict X

and the two are compared per sequence. It also writes both candidate model sets in the trainer's format,
each with thresholds from its own out-of-fold predictions.

Run from decision_tree_generator/trainer (it imports train.py and starmodel.py from the current directory):

    uv run python ../experiments/fit_compare.py --table labelled.csv --legacy-dir big --negative-every 5 --out-dir out
"""
import argparse, json, sys, time
from pathlib import Path

import numpy as np
import lightgbm as lgb

sys.path.insert(0, ".")
import starmodel  # noqa: E402
import train  # noqa: E402
from starmodel import FEATURES  # noqa: E402


def row_hash(x: np.ndarray) -> np.ndarray:
    """One uint64 per row from its 35 values (sanitised, -0.0 folded into 0.0)."""
    k = np.random.default_rng(20261208).integers(1, 2**63, size=x.shape[1], dtype=np.uint64) * np.uint64(2) + np.uint64(1)
    out = np.zeros(len(x), np.uint64)
    for a in range(0, len(x), 1_000_000):
        u = (starmodel.sanitise(x[a:a + 1_000_000]) + 0.0).view(np.uint64)
        with np.errstate(over="ignore"):
            out[a:a + 1_000_000] = (u * k[None, :]).sum(axis=1, dtype=np.uint64)
    return out


def fit(x, y, w, columns, params, threads):
    data = lgb.Dataset(starmodel.sanitise(x)[:, columns], label=y, weight=w,
                       feature_name=[FEATURES[c] for c in columns],
                       params={"use_missing": params.use_missing, "verbose": -1})
    return lgb.train({**params.lightgbm(), "num_threads": threads}, data, num_boost_round=params.trees)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--table", type=Path, required=True)
    ap.add_argument("--legacy-dir", type=Path, required=True)
    ap.add_argument("--negative-every", type=int, default=5)
    ap.add_argument("--out-dir", type=Path, default=Path("out"))
    ap.add_argument("--threads", type=int, default=10)
    args = ap.parse_args()
    params = train.Params()
    t0 = time.time()

    def say(msg):
        print(f"[{time.time()-t0:6.0f}s] {msg}", flush=True)

    table = train.read_table(args.table)
    sequences = sorted(set(table.sequence.tolist()))
    y = table.label
    say(f"table: {len(y)} rows, {int(y.sum())} removals, {len(sequences)} sequences")
    bx, by, bw = train.read_legacy(args.legacy_dir, args.negative_every)
    say(f"big set: {len(by)} rows kept ({int(by.sum())} removals, keeps every {args.negative_every}th)")
    th, bh = row_hash(table.x), row_hash(bx)

    lines = ["# Fit on the table or on the big set: each table sequence held out of both", "",
             f"Big set: {args.legacy_dir.name}, keep rows every {args.negative_every}th with that weight. "
             f"Learner: {params.trees} trees, {params.leaves} leaves.", "",
             "## Finding the table's rows in the big set", "",
             "| sequence | removals in table | found among big removals | big rows removed for the fold |", "|---|---|---|---|"]
    exclude = {}
    for s in sequences:
        m = table.sequence == s
        found = np.isin(th[m & (y == 1)], bh[by == 1]).mean()
        exclude[s] = np.isin(bh, th[m])
        lines.append(f"| {s} | {int((m & (y == 1)).sum())} | {100*found:.2f}% | {int(exclude[s].sum())} |")
        say(lines[-1])
    in_table = np.isin(bh, th)
    lines += ["", f"Big rows (after subsampling) that are not any table row: {int((~in_table).sum())} of {len(bh)}, "
              f"{int((~in_table & (by == 1)).sum())} of them removals."]

    args.out_dir.mkdir(parents=True, exist_ok=True)
    oof = {}
    summary = {}
    for tree_type in starmodel.TREE_TYPES:
        cols = train.columns_for(tree_type)
        p_table, p_big = np.zeros(len(y)), np.zeros(len(y))
        for s in sequences:
            test = table.sequence == s
            tr = np.flatnonzero(~test)
            p_table[test] = train.predict_prob(fit(table.x[tr], y[tr], np.ones(len(tr)), cols, params, args.threads),
                                               table.x[test], cols)
            keep = ~exclude[s]
            p_big[test] = train.predict_prob(fit(bx[keep], by[keep], bw[keep], cols, params, args.threads),
                                             table.x[test], cols)
            say(f"[{tree_type}] fold {s} done")
        oof[tree_type] = (p_table, p_big)
        lines += ["", f"## {tree_type}", "",
                  "| sequence | removals | AP table | AP big | P / R / F1 table | P / R / F1 big |", "|---|---|---|---|---|---|"]
        thr = {"table": train.choose_thresholds(y, p_table), "big": train.choose_thresholds(y, p_big)}
        means = {"table": [], "big": []}
        for s in sequences:
            m = table.sequence == s
            mt, mb = train.metrics(y[m], p_table[m], thr["table"][0]), train.metrics(y[m], p_big[m], thr["big"][0])
            means["table"].append(mt)
            means["big"].append(mb)
            lines.append(f"| {s} | {mt['removals']} | {mt['averagePrecision']:.3f} | {mb['averagePrecision']:.3f} | "
                         f"{mt['precision']:.3f} / {mt['recall']:.3f} / {mt['f1']:.3f} | "
                         f"{mb['precision']:.3f} / {mb['recall']:.3f} / {mb['f1']:.3f} |")

        def mean(which, key):
            return float(np.mean([v[key] for v in means[which]]))
        lines.append(f"| mean | | {mean('table', 'averagePrecision'):.3f} | {mean('big', 'averagePrecision'):.3f} | "
                     f"{mean('table', 'precision'):.3f} / {mean('table', 'recall'):.3f} / {mean('table', 'f1'):.3f} | "
                     f"{mean('big', 'precision'):.3f} / {mean('big', 'recall'):.3f} / {mean('big', 'f1'):.3f} |")
        lines += ["", f"Thresholds (decision, trash): table {thr['table'][0]:.6f}, {thr['table'][1]:.6f}; "
                  f"big {thr['big'][0]:.6f}, {thr['big'][1]:.6f}"]
        summary[tree_type] = {w: {"decisionThreshold": thr[w][0], "trashThreshold": thr[w][1],
                                  "meanAveragePrecision": mean(w, "averagePrecision"), "meanF1": mean(w, "f1"),
                                  "folds": [dict(v, sequence=s) for s, v in zip(sequences, means[w])]} for w in ("table", "big")}
        for which, (fx, fy, fw) in (("table", (table.x, y, np.ones(len(y)))), ("big", (bx, by, bw))):
            booster = fit(fx, fy, fw, cols, params, args.threads)
            model = train.build_model(booster, tree_type, cols, thr[which], f"star outlier {tree_type}")
            d = args.out_dir / which
            d.mkdir(exist_ok=True)
            (d / f"outlier_{tree_type}.json").write_text(json.dumps(model) + "\n")
            train.write_parity(d / f"outlier_{tree_type}_parity.json", model, booster, cols,
                               train.parity_rows(fx, 200, seed=params.seed, non_finite=True))
            say(f"[{tree_type}] final {which} model written ({len(model['trees'])} trees, {len(model['features'])} features)")
        (args.out_dir / "compare.md").write_text("\n".join(lines) + "\n")

    (args.out_dir / "compare.json").write_text(json.dumps(summary, indent=2) + "\n")
    np.savez_compressed(args.out_dir / "oof.npz", label=y, sequence=np.array([sequences.index(s) for s in table.sequence]),
                        names=np.array(sequences), **{f"{t}_{w}": oof[t][i] for t in oof for i, w in enumerate(("table", "big"))})
    print("\n".join(lines))
    say("COMPARE-DONE")


if __name__ == "__main__":
    main()
