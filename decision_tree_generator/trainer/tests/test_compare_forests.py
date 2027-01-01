"""compare_forests.py on a tiny made-up run: trashed rows, the size floor, both arms' scores."""
import json
import struct

import numpy as np

import compare_forests
import overlap_table


def blobs(path, entries):
    words = [len(entries)]
    for gid, pixels in entries:
        words += [gid, len(pixels)]
        for x, y in pixels:
            words += [x, y, 1]
    path.write_bytes(struct.pack(f"<{len(words)}H", *words))


def row(gid, size, center_y):
    """size and center_y in pixels of a 6000x4000 frame; star writes both as fractions of it."""
    size, center_y = size / (6000 * 4000), center_y / 4000
    values = dict.fromkeys(overlap_table.FEATURES, "0.0")
    values.update(size=str(size), centerY=str(center_y), aspectRatio="nan", lineLength="inf")
    return ",".join([str(float(gid))] + list(values.values()))


def make_run(tmp_path):
    lab = tmp_path / "labels" / "s-outliers" / "0"
    run = tmp_path / "s" / "outliers" / "0"
    lab.mkdir(parents=True)
    run.mkdir(parents=True)
    blobs(lab / "outliers.bin", [(1, [(1, 1)]), (2, [(5, 5)]), (3, [(9, 9)])])
    (lab / "OutlierGroupPaintData.json").write_text(json.dumps(
        ["1", {"userSelected": {"_0": True}}, "2", {"userSelected": {"_0": False}}, "3", {"userSelected": {"_0": True}}]))
    blobs(run / "outliers.bin", [(1, [(1, 1)]), (2, [(5, 5)])])
    blobs(run / "dust.bin", [(3, [(9, 9)]), (4, [(9, 9)])])
    # forests: keep the trail, remove the other
    (run / "OutlierGroupPaintData.json").write_text(json.dumps(
        ["1", {"fromClassifier": {"_0": -0.2}}, "2", {"fromClassifier": {"_0": 0.4}}]))
    # blob 4 is at the floor (30 * (1 - 0) at 6000 wide), blob 3 one pixel above it
    (run / "outlier_data.csv").write_text("\n".join([row(1, 100, 10), row(2, 100, 10), row(3, 31, 0), row(4, 30, 0)]))
    return {"s": str(tmp_path / "s")}


def test_prepare_and_compare(tmp_path):
    runs = make_run(tmp_path)
    table = tmp_path / "labelled.csv"
    compare_forests.prepare(runs, {"s": (6000.0, 4000.0)}, str(tmp_path / "labels"), str(table))
    df = compare_forests.read(table)
    assert df["group"].to_list() == [1, 2, 3]
    assert df["label"].to_list() == [1, 0, 1]
    old, undecided = compare_forests.old_removals(df, runs)
    assert old.tolist() == [False, True, False] and undecided == 1

    out = tmp_path / "model"
    out.mkdir()
    (out / "report.json").write_text(json.dumps(
        {"treeTypes": {"all": {"decisionThreshold": 0.5}, "isolated": {"trashThreshold": 0.1}}}))
    np.savez(out / "oof.npz", all=np.array([0.9, 0.2, 0.9]), isolated=np.array([0.9, 0.9, 0.05]))
    new = compare_forests.refit_removals(out)
    assert new.tolist() == [True, False, False]
    md, beats = compare_forests.compare(df, old, new)
    assert beats and "| pooled | 3 | 2 | 0.0000 | 0.0000 | 1.0000 | 0.5000 |" in md
    assert not compare_forests.compare(df, new, new)[1]
    seq = df["sequence"].to_list()[0]
    assert f"False positives for {seq}: forests 1, refit 0\n" in compare_forests.false_positives(df, old, new)


def test_floor_scales_with_the_frame():
    assert compare_forests.size_floor(0, 6000, 4000) == 30
    assert compare_forests.size_floor(2000, 6000, 4000) == 15
    assert compare_forests.size_floor(0, 3000, 2000) == 7


def test_leave_one_out_threshold_ignores_the_scored_sequence():
    seq = np.array(["a"] * 4 + ["b"] * 4, dtype=object)
    label = np.array([1, 1, 0, 0] * 2)
    prob = np.array([0.9, 0.8, 0.2, 0.1, 0.6, 0.5, 0.4, 0.3])
    chosen = compare_forests.leave_one_out_thresholds(label, seq, prob)
    assert chosen == {"a": 0.5, "b": 0.8}
