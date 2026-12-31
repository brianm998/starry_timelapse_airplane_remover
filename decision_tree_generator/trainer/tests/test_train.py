import json
import re
from pathlib import Path

import numpy as np
import polars as pl
import pytest

import starmodel
import train
from starmodel import FEATURES

ROOT = Path(__file__).resolve().parents[1]
SWIFT = ROOT.parents[1] / "StarCore/Sources/StarCore/OutlierGroupFeature.swift"
SMALL = ["--trees", "8", "--leaves", "4", "--min-child-samples", "10"]


def small_table(tmp_path, rows=600):
    table = train.synthetic_table(rows_per_sequence=rows)
    path = tmp_path / "labelled.csv"
    train.write_table(table, path)
    return table, path


def test_report_holds_each_sequence_out(tmp_path):
    table, path = small_table(tmp_path)
    out = tmp_path / "out"
    assert train.main(["--table", str(path), "--out-dir", str(out), *SMALL]) == 0
    report = json.loads((out / "report.json").read_text())
    assert (out / "report.md").is_file()
    assert set(report["treeTypes"]) == {"all", "isolated"}
    for rep in report["treeTypes"].values():
        folds = rep["folds"]
        assert [f["sequence"] for f in folds] == ["seqA", "seqB", "seqC"]
        for f in folds:
            assert f["sequence"] not in f["trainSequences"]
            assert len(f["trainSequences"]) == 2
            assert f["rows"] == int(np.sum(table.sequence == f["sequence"]))
            assert f["removals"] == int(table.label[table.sequence == f["sequence"]].sum())
            assert f["trainRows"] == len(table.label) - f["rows"]
    for name in ("outlier_all", "outlier_isolated"):
        assert (out / f"{name}.json").is_file()
        assert (out / f"{name}_parity.json").is_file()


def test_one_sequence_is_refused(tmp_path, capsys):
    table, path = small_table(tmp_path, rows=200)
    table.sequence[:] = "only"
    train.write_table(table, path)
    code = train.main(["--table", str(path), "--out-dir", str(tmp_path / "o"), *SMALL])
    assert code != 0
    assert "at least two" in capsys.readouterr().err


def _booster(n=800):
    rng = np.random.default_rng(3)
    x = rng.normal(size=(n, len(FEATURES)))
    y = (x[:, 1] + 0.5 * x[:, 5] + rng.normal(size=n) * 0.3 > 0.8).astype(np.int8)
    params = train.Params(trees=15, leaves=6, min_child_samples=10)
    cols = train.columns_for("all")
    return x, train.fit(x, y, np.ones(n), cols, params), cols


def test_export_matches_lightgbm():
    x, booster, cols = _booster()
    model = starmodel.export(
        booster.dump_model(),
        name="t",
        tree_type="all",
        feature_names=FEATURES,
        decision_threshold=0.4,
        trash_threshold=0.02,
    )
    rows = x[:150].copy()
    rows[0, :] = np.nan
    rows[1, :] = np.inf
    rows[2, :] = -np.inf
    rows[3, :] = 1e31
    rows[4, :] = -1e35
    rows[5, ::2] = np.nan
    rows[6, 1::2] = np.inf
    got = starmodel.evaluate(model, rows)["raw"]
    want = booster.predict(starmodel.sanitise(rows)[:, cols], raw_score=True)
    assert np.max(np.abs(got - want)) < 1e-9


def test_score_mapping_anchors():
    t, d = 0.02, 0.41
    s = starmodel.score(np.array([0.0, t, d, 1.0]), t, d)
    assert s == pytest.approx([-1.0, -0.5, 0.0, 1.0], abs=1e-12)
    p = np.linspace(0, 1, 5001)
    assert np.all(np.diff(starmodel.score(p, t, d)) >= 0)


def test_thresholds_are_ordered(tmp_path):
    _, path = small_table(tmp_path)
    out = tmp_path / "out"
    assert train.main(["--table", str(path), "--out-dir", str(out), *SMALL]) == 0
    for name in ("outlier_all", "outlier_isolated"):
        m = json.loads((out / f"{name}.json").read_text())
        assert 0 < m["trashThreshold"] < m["decisionThreshold"] < 1
    m = json.loads((ROOT / "fixtures/synthetic_all.json").read_text())
    assert 0 < m["trashThreshold"] < m["decisionThreshold"] < 1


def test_feature_names_match_swift(tmp_path):
    text = SWIFT.read_text()
    body = text.split("public enum OutlierGroupFeature", 1)[1]
    cases = []
    for line in body.splitlines():
        m = re.match(r"^    case (\w+)\s*$", line)
        if m:
            cases.append(m.group(1))
        elif re.match(r"^    (public |static |private )?(func|var|init|let)\b", line):
            break
    assert FEATURES == cases
    excluded = []
    block = text.split("case .isolated:\n            switch self {", 1)[1].split("default:", 1)[0]
    for m in re.finditer(r"case \.(\w+):\s*\n\s*return false", block):
        excluded.append(m.group(1))
    assert excluded == starmodel.ISOLATED_EXCLUDED[: len(excluded)]
    assert len(starmodel.ISOLATED_EXCLUDED) == 15 and sorted(excluded) == sorted(starmodel.ISOLATED_EXCLUDED)
    _, path = small_table(tmp_path)
    out = tmp_path / "out"
    assert train.main(["--table", str(path), "--out-dir", str(out), *SMALL]) == 0
    m = json.loads((out / "outlier_isolated.json").read_text())
    assert not set(m["features"]) & set(starmodel.ISOLATED_EXCLUDED)
    assert m["treeType"] == "isolated"


def test_checked_in_fixture_is_consistent():
    model = json.loads((ROOT / "fixtures/synthetic_all.json").read_text())
    parity = json.loads((ROOT / "fixtures/synthetic_all_parity.json").read_text())
    assert len(parity["rows"]) == 60 and all(len(r) == 35 for r in parity["rows"])
    got = starmodel.evaluate(model, np.array(parity["rows"], dtype=float))
    for key in ("raw", "probability", "score"):
        assert np.max(np.abs(got[key] - np.array(parity[key]))) < 1e-9


def test_legacy_directory_reader(tmp_path):
    d = tmp_path / "legacy"
    d.mkdir()
    pos = [[10 * r + c for c in range(35)] for r in range(3)]
    neg = [[1000 + 10 * r + c for c in range(35)] for r in range(7)]
    neg[1][4] = "nan"
    neg[2][5] = "inf"
    (d / "positive_data.csv").write_text("".join(",".join(map(str, r)) + "\n" for r in pos))
    (d / "negative_data.csv").write_text("".join(",".join(map(str, r)) + "\n" for r in neg))
    (d / "types.csv").write_bytes(b"\xff\xfe not a names file, wrong columns\n")
    x, y, w = train.read_legacy(d, negative_every=1, batch_lines=2)
    assert x.shape == (10, len(FEATURES)) and y.tolist() == [1] * 3 + [0] * 7
    # column j is feature j in declaration order; the newer columns of an old file are 0, and -1
    # where sky persistence is not known
    newer = [0] * (starmodel.SCALED_WIDTH - 35) + [-1] * (len(FEATURES) - starmodel.SCALED_WIDTH)
    assert x[0].tolist() == list(range(35)) + newer
    assert np.isnan(x[4, 4]) and np.isinf(x[5, 5])
    x, y, w = train.read_legacy(d, negative_every=3, batch_lines=2)
    assert y.tolist() == [1] * 3 + [0] * 3  # keep rows 0, 3, 6
    assert x[3, 0] == 1000 and x[4, 0] == 1030 and x[5, 0] == 1060
    assert w.tolist() == [1.0] * 3 + [3.0] * 3


def test_full_width_legacy_and_table_columns(tmp_path):
    d = tmp_path / "legacy"
    d.mkdir()
    n = len(FEATURES)
    for name in ("positive_data.csv", "negative_data.csv"):
        (d / name).write_text(",".join(map(str, range(n))) + "\n")
    x, _, _ = train.read_legacy(d)
    assert x.shape == (2, n) and x[0].tolist() == list(range(n))
    _, path = small_table(tmp_path)
    old = tmp_path / "old.csv"
    pl.read_csv(path).drop(FEATURES[starmodel.OLD_WIDTH :]).write_csv(old)
    table = train.read_table(old)
    assert table.x.shape[1] == n
    assert not table.x[:, starmodel.OLD_WIDTH : starmodel.SCALED_WIDTH].any()
    assert (table.x[:, starmodel.SCALED_WIDTH :] == -1).all()
    scaled = tmp_path / "scaled.csv"
    pl.read_csv(path).drop(FEATURES[starmodel.SCALED_WIDTH :]).write_csv(scaled)
    table = train.read_table(scaled)
    assert table.x.shape[1] == n and (table.x[:, starmodel.SCALED_WIDTH :] == -1).all()


def test_trash_threshold_is_joint(tmp_path):
    rng = np.random.default_rng(5)
    n = 4000
    y = (rng.random(n) < 0.3).astype(np.int8)
    p_all = np.where(y == 1, rng.uniform(0.5, 1, n), rng.uniform(0, 0.6, n))
    p_iso = np.where(y == 1, rng.uniform(0.05, 1, n), rng.uniform(0, 0.5, n))
    loss = 0.01
    trash, stats = train.joint_trash_threshold(y, p_all, 0.5, p_iso, 0.5, loss)
    right = (y == 1) & (p_all > 0.5)
    count = int(right.sum())
    lost = int((p_iso[right] <= trash).sum())
    assert lost <= loss * count
    # largest such value: the next representable probability would lose too many
    assert int((p_iso[right] <= np.nextafter(trash, 1)).sum()) > loss * count
    assert stats["rightRemovalsLost"] == lost and stats["rightRemovals"] == count
    assert stats["keepRowsThrownAway"] == int(((p_iso <= trash) & (y == 0)).sum())

    _, path = small_table(tmp_path)
    out = tmp_path / "out"
    assert train.main(["--table", str(path), "--out-dir", str(out), "--trash-loss", "0.02", *SMALL]) == 0
    rep = json.loads((out / "report.json").read_text())["treeTypes"]["isolated"]
    j = rep["jointTrash"]
    assert j["lossAllowed"] == 0.02
    assert j["rightRemovalsLost"] <= 0.02 * j["rightRemovals"]
    assert j["keepRowsThrownAway"] > 0
    assert "keep rows thrown away" in (out / "report.md").read_text()
    assert "right removals lost" in (out / "report.md").read_text()
