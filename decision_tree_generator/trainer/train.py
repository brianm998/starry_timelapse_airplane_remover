"""Train star's outlier classifier: held-out-sequence report, thresholds, model files.

Usage: uv run python train.py --table labelled.csv --out-dir out
       uv run python train.py --synthetic-fixture fixtures
See README.md.
"""

from __future__ import annotations

import argparse
import io
import itertools
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import lightgbm as lgb
import numpy as np
import polars as pl
from sklearn.metrics import average_precision_score, precision_recall_curve

import starmodel
from starmodel import FEATURES

META_COLUMNS = ["sequence", "frame", "group", "label", "source"]
TRASH_LOSS = 0.005


@dataclass(frozen=True)
class Params:
    trees: int = 400
    leaves: int = 63
    learning_rate: float = 0.05
    min_child_samples: int = 40
    row_subsample: float = 0.8
    column_subsample: float = 0.8
    seed: int = 1996
    use_missing: bool = False
    negative_every: int = 1

    def lightgbm(self) -> dict[str, Any]:
        return {
            "objective": "binary",
            "num_leaves": self.leaves,
            "learning_rate": self.learning_rate,
            "min_child_samples": self.min_child_samples,
            "bagging_fraction": self.row_subsample,
            "bagging_freq": 1,
            "feature_fraction": self.column_subsample,
            "seed": self.seed,
            "use_missing": self.use_missing,
            "deterministic": True,
            "force_row_wise": True,
            "verbose": -1,
        }


class TrainError(Exception):
    """A problem the user should be told about; the command exits non-zero."""


# ---------------------------------------------------------------- reading


@dataclass
class Table:
    sequence: np.ndarray  # object array of str
    label: np.ndarray  # int8, 1 = remove
    x: np.ndarray  # n x len(FEATURES) float64, declaration order


def read_table(path: Path) -> Table:
    schema = {c: pl.Float64 for c in FEATURES}
    schema["sequence"] = pl.String
    schema["label"] = pl.Int64
    try:
        df = pl.read_csv(path, schema_overrides=schema)
    except Exception as e:  # polars raises several types
        raise TrainError(f"cannot read {path}: {e}") from e
    # a table written before a group of newer features lacks all of its columns
    for group, value in (
        (FEATURES[starmodel.OLD_WIDTH : starmodel.SCALED_WIDTH], 0.0),
        (FEATURES[starmodel.SCALED_WIDTH :], -1.0),  # sky persistence not known
    ):
        if not any(c in df.columns for c in group):
            df = df.with_columns(pl.lit(value).alias(c) for c in group)
    missing = [c for c in ["sequence", "label", *FEATURES] if c not in df.columns]
    if missing:
        raise TrainError(f"{path} lacks columns: {', '.join(missing)}")
    return Table(
        sequence=df["sequence"].to_numpy(),
        label=df["label"].to_numpy().astype(np.int8),
        x=df.select(FEATURES).to_numpy().astype(np.float64),
    )


def _parse_rows(lines: list[bytes]) -> np.ndarray:
    if not lines:
        return np.empty((0, len(FEATURES)))
    width = lines[0].count(b",") + 1
    names = FEATURES[:width] if width in (starmodel.OLD_WIDTH, starmodel.SCALED_WIDTH) else FEATURES
    df = pl.read_csv(
        io.BytesIO(b"".join(lines)),
        has_header=False,
        new_columns=names,
        schema=dict.fromkeys(names, pl.Float64),
    )
    return starmodel.widen(df.to_numpy().astype(np.float64))


def _read_legacy_file(path: Path, every: int, batch_lines: int) -> np.ndarray:
    """Read one headerless file in batches, keeping every `every`th line (0, N, 2N, ...)."""
    parts = []
    index = 0
    with open(path, "rb") as f:
        while True:
            chunk = list(itertools.islice(f, batch_lines))
            if not chunk:
                break
            kept = [ln for i, ln in enumerate(chunk, start=index) if i % every == 0 and ln.strip()]
            index += len(chunk)
            parts.append(_parse_rows(kept))
    return np.vstack(parts) if parts else np.empty((0, len(FEATURES)))


def read_legacy(
    directory: Path, negative_every: int = 1, batch_lines: int = 500_000
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Read positive_data.csv and negative_data.csv: no header, one value per feature in declaration order
    (or starmodel.OLD_WIDTH or starmodel.SCALED_WIDTH of them).

    Whatever names file sits beside them is never read. Returns x, label, weight; every Nth keep
    row is kept with weight N.
    """
    pos_path, neg_path = directory / "positive_data.csv", directory / "negative_data.csv"
    for p in (pos_path, neg_path):
        if not p.is_file():
            raise TrainError(f"{p} not found")
    n = max(1, negative_every)
    pos = _read_legacy_file(pos_path, 1, batch_lines)
    neg = _read_legacy_file(neg_path, n, batch_lines)
    x = np.vstack([pos, neg])
    y = np.concatenate([np.ones(len(pos), np.int8), np.zeros(len(neg), np.int8)])
    w = np.concatenate([np.ones(len(pos)), np.full(len(neg), float(n))])
    return x, y, w


# ---------------------------------------------------------------- learning


def subsample_keeps(y: np.ndarray, every: int) -> tuple[np.ndarray, np.ndarray]:
    """Row indices to train on, and their weights: every Nth keep row has weight N."""
    if every <= 1:
        return np.arange(len(y)), np.ones(len(y))
    keep_pos = np.flatnonzero(y == 0)[::every]
    idx = np.sort(np.concatenate([np.flatnonzero(y == 1), keep_pos]))
    w = np.where(y[idx] == 1, 1.0, float(every))
    return idx, w


def fit(x: np.ndarray, y: np.ndarray, w: np.ndarray, columns: list[int], params: Params) -> lgb.Booster:
    data = lgb.Dataset(
        starmodel.sanitise(x)[:, columns],
        label=y,
        weight=w,
        feature_name=[FEATURES[c] for c in columns],
        params={"use_missing": params.use_missing, "verbose": -1},
    )
    return lgb.train(params.lightgbm(), data, num_boost_round=params.trees)


def columns_for(tree_type: str) -> list[int]:
    names = starmodel.features_for(tree_type)
    return [FEATURES.index(n) for n in names]


def predict_prob(booster: lgb.Booster, x: np.ndarray, columns: list[int]) -> np.ndarray:
    return booster.predict(starmodel.sanitise(x)[:, columns])


def out_of_fold(table: Table, tree_type: str, params: Params) -> tuple[np.ndarray, list[dict]]:
    """Per-row probability, each from a model that never saw that row's sequence."""
    cols = columns_for(tree_type)
    prob = np.zeros(len(table.label))
    folds = []
    sequences = sorted(set(table.sequence.tolist()))
    for seq in sequences:
        test = table.sequence == seq
        train_idx = np.flatnonzero(~test)
        sub, w = subsample_keeps(table.label[train_idx], params.negative_every)
        train_rows = train_idx[sub]
        booster = fit(table.x[train_rows], table.label[train_rows], w, cols, params)
        prob[test] = predict_prob(booster, table.x[test], cols)
        folds.append(
            {
                "sequence": seq,
                "trainSequences": [s for s in sequences if s != seq],
                "trainRows": len(train_rows),
            }
        )
    return prob, folds


# ---------------------------------------------------------------- thresholds and metrics


def choose_thresholds(y: np.ndarray, p: np.ndarray) -> tuple[float, float]:
    """decisionThreshold maximises F1; trashThreshold is half of it (ordered below it).

    Only the isolated model's trash threshold is used at run time, and that one is chosen jointly
    with the all model by `joint_trash_threshold`.
    """
    if not (y == 1).any():
        raise TrainError("the table has no removals (label 1), so thresholds cannot be chosen")
    if not (y == 0).any():
        raise TrainError("the table has no keep rows (label 0), so thresholds cannot be chosen")
    prec, rec, thr = precision_recall_curve(y, p)
    f1 = 2 * prec[:-1] * rec[:-1] / np.maximum(prec[:-1] + rec[:-1], 1e-300)
    decision = float(thr[int(np.argmax(f1))])
    decision = min(max(decision, 1e-6), 1 - 1e-6)
    return decision, max(decision / 2, 1e-9)


def joint_trash_threshold(
    y: np.ndarray,
    p_all: np.ndarray,
    all_decision: float,
    p_iso: np.ndarray,
    iso_decision: float,
    loss: float,
) -> tuple[float, dict[str, Any]]:
    """The largest isolated probability that loses at most `loss` of the all model's right removals.

    A blob scoring at or below the threshold never reaches the all model. Right removals are rows
    labelled 1 that the all model removes (probability above its decision threshold), held out.
    Returns the threshold and what it throws away.
    """
    if not 0 <= loss < 1:
        raise TrainError("--trash-loss must be at least 0 and below 1")
    right = (y == 1) & (p_all > all_decision)
    count = int(right.sum())
    note = None
    if count == 0:
        trash = iso_decision / 2
        note = "the all model removes no labelled removal correctly; trash threshold is half the decision threshold"
        print(f"warning: {note}", file=sys.stderr)
    else:
        ordered = np.sort(p_iso[right])
        k = int(np.floor(loss * count))
        # Below ordered[k], so at most k right removals score at or below it.
        trash = float(np.nextafter(ordered[k], -np.inf))
        if trash >= iso_decision:
            trash = iso_decision / 2
            note = "trash threshold was not below the decision threshold; using half the decision threshold"
    trash = max(trash, 1e-9)
    if not 0 < trash < iso_decision:
        trash = iso_decision / 2
    gone = p_iso <= trash
    keep = y == 0
    wrong = keep & (p_all > all_decision)
    stats = {
        "lossAllowed": loss,
        "keepRows": int(keep.sum()),
        "keepRowsThrownAway": int((gone & keep).sum()),
        "rightRemovals": count,
        "rightRemovalsLost": int((gone & right).sum()),
        "wrongRemovals": int(wrong.sum()),
        "wrongRemovalsDropped": int((gone & wrong).sum()),
        "note": note,
    }
    return trash, stats


def metrics(y: np.ndarray, p: np.ndarray, threshold: float) -> dict[str, Any]:
    pred = p > threshold
    tp = int(np.sum(pred & (y == 1)))
    fp = int(np.sum(pred & (y == 0)))
    fn = int(np.sum(~pred & (y == 1)))
    precision = tp / (tp + fp) if tp + fp else 0.0
    recall = tp / (tp + fn) if tp + fn else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    ap = float(average_precision_score(y, p)) if (y == 1).any() else None
    return {
        "rows": len(y),
        "removals": int(np.sum(y == 1)),
        "precision": precision,
        "recall": recall,
        "f1": f1,
        "averagePrecision": ap,
    }


def report_for(table: Table, tree_type: str, params: Params) -> tuple[dict, np.ndarray]:
    prob, folds = out_of_fold(table, tree_type, params)
    decision, trash = choose_thresholds(table.label, prob)
    for fold in folds:
        m = table.sequence == fold["sequence"]
        fold.update(metrics(table.label[m], prob[m], decision))
    keys = ["precision", "recall", "f1", "averagePrecision"]
    mean = {}
    for k in keys:
        vals = [f[k] for f in folds if f[k] is not None]
        mean[k] = float(np.mean(vals)) if vals else None
    return {
        "decisionThreshold": decision,
        "trashThreshold": trash,
        "folds": folds,
        "mean": mean,
    }, prob


def _fmt(v: float | None) -> str:
    return "n/a" if v is None else f"{v:.4f}"


def report_markdown(report: dict) -> str:
    out = ["# Held-out-sequence report", ""]
    out.append("Each row is a sequence scored by a model trained on all the other sequences.")
    for tree_type, rep in report["treeTypes"].items():
        out += ["", f"## {tree_type}", ""]
        out.append(f"decisionThreshold {rep['decisionThreshold']:.6f}, trashThreshold {rep['trashThreshold']:.6f}")
        j = rep.get("jointTrash")
        if j:
            out += [
                "",
                f"Trash threshold chosen jointly with the all model (loss allowed {j['lossAllowed']:.4f}):",
                f"- keep rows thrown away: {j['keepRowsThrownAway']} of {j['keepRows']}",
                f"- right removals lost: {j['rightRemovalsLost']} of {j['rightRemovals']}",
                f"- wrong removals dropped: {j['wrongRemovalsDropped']} of {j['wrongRemovals']}",
            ]
            if j["note"]:
                out.append(f"- note: {j['note']}")
        out += ["", "| sequence | rows | removals | precision | recall | F1 | average precision |"]
        out.append("|---|---|---|---|---|---|---|")
        for f in rep["folds"]:
            out.append(
                f"| {f['sequence']} | {f['rows']} | {f['removals']} | {_fmt(f['precision'])} | "
                f"{_fmt(f['recall'])} | {_fmt(f['f1'])} | {_fmt(f['averagePrecision'])} |"
            )
        m = rep["mean"]
        out.append(
            f"| mean | | | {_fmt(m['precision'])} | {_fmt(m['recall'])} | {_fmt(m['f1'])} | "
            f"{_fmt(m['averagePrecision'])} |"
        )
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- parity and export


def parity_rows(x: np.ndarray, n: int, seed: int, non_finite: bool) -> np.ndarray:
    """n rows sampled from x; the first few get huge values (and NaN, infinities if asked)."""
    rng = np.random.default_rng(seed)
    rows = x[rng.choice(len(x), size=n, replace=len(x) < n)].copy()
    rows = np.where(np.isfinite(rows), rows, 0.0)
    specials = [1e31, -1e31, 1e300, -1e35, 1e30, -1e30]
    if non_finite:
        specials += [np.nan, np.inf, -np.inf, np.nan, np.inf, -np.inf]
    for i, v in enumerate(specials):
        if i < n:
            for c in range(i % 3, len(FEATURES), 3):
                rows[i, c] = v
    return rows


def _json_number(v: float) -> Any:
    if np.isnan(v):
        return "nan"
    if np.isinf(v):
        return "inf" if v > 0 else "-inf"
    return float(v)


def write_parity(path: Path, model: dict, booster: lgb.Booster, columns: list[int], rows: np.ndarray) -> None:
    raw = booster.predict(starmodel.sanitise(rows)[:, columns], raw_score=True)
    prob = 1 / (1 + np.exp(-raw))
    sc = starmodel.score(prob, model["trashThreshold"], model["decisionThreshold"])
    doc = {
        "rows": [[_json_number(v) for v in r] for r in rows],
        "raw": [float(v) for v in raw],
        "probability": [float(v) for v in prob],
        "score": [float(v) for v in sc],
    }
    path.write_text(json.dumps(doc) + "\n")


def build_model(
    booster: lgb.Booster, tree_type: str, columns: list[int], thresholds: tuple[float, float], name: str
) -> dict:
    return starmodel.export(
        booster.dump_model(),
        name=name,
        tree_type=tree_type,
        feature_names=[FEATURES[c] for c in columns],
        decision_threshold=thresholds[0],
        trash_threshold=thresholds[1],
    )


# ---------------------------------------------------------------- synthetic data


def synthetic_table(seed: int = 7, rows_per_sequence: int = 1500) -> Table:
    """Three sequences, every feature, removals signalled by a few of them."""
    rng = np.random.default_rng(seed)
    seqs, labels, xs = [], [], []
    for s, name in enumerate(["seqA", "seqB", "seqC"]):
        n = rows_per_sequence
        x = rng.normal(size=(n, len(FEATURES))) * (1 + s * 0.1) + s * 0.05
        x[:, 0] = np.abs(x[:, 0]) * 100
        z = 1.5 * x[:, 1] + 1.2 * x[:, 5] - 1.0 * x[:, 13] + 0.8 * x[:, 20] + rng.normal(size=n) * 0.7
        y = (z > 2.2).astype(np.int8)
        seqs.append(np.full(n, name, dtype=object))
        labels.append(y)
        xs.append(x)
    return Table(np.concatenate(seqs), np.concatenate(labels), np.vstack(xs))


def write_table(table: Table, path: Path) -> None:
    """Write a table in labelled.csv layout (frame, group and source are filler)."""
    cols: dict[str, Any] = {
        "sequence": table.sequence.tolist(),
        "frame": list(range(len(table.label))),
        "group": [0] * len(table.label),
        "label": table.label.tolist(),
        "source": ["synthetic"] * len(table.label),
    }
    for i, name in enumerate(FEATURES):
        cols[name] = table.x[:, i].tolist()
    pl.DataFrame(cols).write_csv(path)


def make_fixture(out_dir: Path) -> None:
    params = Params(trees=20, leaves=8, min_child_samples=20)
    table = synthetic_table()
    cols = columns_for("all")
    prob, _ = out_of_fold(table, "all", params)
    thresholds = choose_thresholds(table.label, prob)
    booster = fit(table.x, table.label, np.ones(len(table.label)), cols, params)
    model = build_model(booster, "all", cols, thresholds, "synthetic all")
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "synthetic_all.json").write_text(json.dumps(model) + "\n")
    rows = parity_rows(table.x, 60, seed=11, non_finite=False)
    write_parity(out_dir / "synthetic_all_parity.json", model, booster, cols, rows)


# ---------------------------------------------------------------- command


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    d = Params()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--table", type=Path, help="labelled.csv: report and thresholds come from here")
    ap.add_argument("--out-dir", type=Path, default=Path("out"), help="where models and report go")
    ap.add_argument("--legacy-dir", type=Path, help="fit the final models on this directory's rows instead")
    ap.add_argument("--negative-every", type=int, default=1, help="keep every Nth keep row, with weight N")
    ap.add_argument("--synthetic-fixture", type=Path, metavar="DIR", help="write the checked-in test fixture")
    ap.add_argument(
        "--trash-loss",
        type=float,
        default=TRASH_LOSS,
        help="share of the all model's right removals the isolated trash threshold may lose",
    )
    ap.add_argument("--trees", type=int, default=d.trees)
    ap.add_argument("--leaves", type=int, default=d.leaves)
    ap.add_argument("--learning-rate", type=float, default=d.learning_rate)
    ap.add_argument("--min-child-samples", type=int, default=d.min_child_samples)
    ap.add_argument("--row-subsample", type=float, default=d.row_subsample)
    ap.add_argument("--column-subsample", type=float, default=d.column_subsample)
    ap.add_argument("--seed", type=int, default=d.seed)
    ap.add_argument("--use-missing", action="store_true", help="LightGBM use_missing (default off)")
    return ap.parse_args(argv)


def run(args: argparse.Namespace) -> None:
    if args.synthetic_fixture:
        make_fixture(args.synthetic_fixture)
        print(f"wrote fixture to {args.synthetic_fixture}")
        return
    if not args.table:
        raise TrainError("--table is required (or --synthetic-fixture)")
    if args.negative_every < 1:
        raise TrainError("--negative-every must be at least 1")
    params = Params(
        trees=args.trees,
        leaves=args.leaves,
        learning_rate=args.learning_rate,
        min_child_samples=args.min_child_samples,
        row_subsample=args.row_subsample,
        column_subsample=args.column_subsample,
        seed=args.seed,
        use_missing=args.use_missing,
        negative_every=args.negative_every,
    )
    table = read_table(args.table)
    n_seq = len(set(table.sequence.tolist()))
    if n_seq < 2:
        raise TrainError(
            f"the table has {n_seq} sequence(s); a held-out-sequence report needs at least two"
        )
    args.out_dir.mkdir(parents=True, exist_ok=True)

    if not 0 <= args.trash_loss < 1:
        raise TrainError("--trash-loss must be at least 0 and below 1")
    report: dict[str, Any] = {"treeTypes": {}}
    probs: dict[str, np.ndarray] = {}
    for tree_type in starmodel.TREE_TYPES:
        print(f"[{tree_type}] held-out folds over {n_seq} sequences", flush=True)
        rep, probs[tree_type] = report_for(table, tree_type, params)
        report["treeTypes"][tree_type] = rep
    iso = report["treeTypes"]["isolated"]
    iso["trashThreshold"], iso["jointTrash"] = joint_trash_threshold(
        table.label,
        probs["all"],
        report["treeTypes"]["all"]["decisionThreshold"],
        probs["isolated"],
        iso["decisionThreshold"],
        args.trash_loss,
    )
    md = report_markdown(report)
    print(md)
    # held-out probability per table row, in table order (compare_forests.py reads it)
    np.savez(args.out_dir / "oof.npz", **probs)
    (args.out_dir / "report.md").write_text(md)
    (args.out_dir / "report.json").write_text(json.dumps(report, indent=2) + "\n")

    if args.legacy_dir:
        x, y, w = read_legacy(args.legacy_dir, args.negative_every)
        source = f"legacy {args.legacy_dir.name}"
    else:
        idx, w = subsample_keeps(table.label, params.negative_every)
        x, y = table.x[idx], table.label[idx]
        source = "table"
    for tree_type in starmodel.TREE_TYPES:
        rep = report["treeTypes"][tree_type]
        cols = columns_for(tree_type)
        print(f"[{tree_type}] final fit on {len(y)} rows ({source})", flush=True)
        booster = fit(x, y, w, cols, params)
        thresholds = (rep["decisionThreshold"], rep["trashThreshold"])
        model = build_model(booster, tree_type, cols, thresholds, f"star outlier {tree_type}")
        stem = f"outlier_{tree_type}"
        (args.out_dir / f"{stem}.json").write_text(json.dumps(model) + "\n")
        rows = parity_rows(x, 200, seed=params.seed, non_finite=True)
        write_parity(args.out_dir / f"{stem}_parity.json", model, booster, cols, rows)
    print(f"wrote models, parity files and report to {args.out_dir}")


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        run(args)
    except TrainError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
