import json
from pathlib import Path

import numpy as np

import overlap_table as ot
import train


def write_bin(path: Path, blobs):
    words = [len(blobs)]
    for gid, pixels in blobs.items():
        words += [gid, len(pixels)]
        for x, y in pixels:
            words += [x, y, 255]
    np.array(words, dtype="<u2").tofile(path)


def rect(x0, y0, w, h):
    return [(x, y) for y in range(y0, y0 + h) for x in range(x0, x0 + w)]


def make(tmp_path):
    labels = tmp_path / "labels" / "seq-outliers" / "7"
    labels.mkdir(parents=True)
    # 1 remove, 2 keep, 3 remove by classifier, 4 undecided far blob
    write_bin(labels / "outliers.bin", {1: rect(0, 0, 4, 4), 2: rect(20, 0, 4, 4), 3: rect(100, 100, 3, 3)})
    flat = [1, {"userSelected": {"_0": True}}, 2, {"userSelected": {"_0": False}},
            3, {"fromClassifier": {"_0": 0.5}}]
    (labels / "OutlierGroupPaintData.json").write_text(json.dumps(flat))
    temp = tmp_path / "star_temp" / "outliers" / "7"
    temp.mkdir(parents=True)
    write_bin(temp / "outliers.bin", {
        10: rect(2, 2, 4, 4),  # overlaps remove 1
        11: rect(21, 1, 2, 2),  # inside keep 2
        12: rect(50, 50, 5, 5),  # nothing
        13: rect(2, 0, 30, 1),  # sparse: touches remove 1 and keep 2
    })
    rows = []
    for gid in (10, 11, 12, 13):
        rows.append(",".join([str(gid)] + [str(gid + i) for i in range(35)]))
    rows.append("14,1,2")  # wrong width, dropped
    (temp / "outlier_data.csv").write_text("\n".join(rows) + "\n")
    return tmp_path / "labels", tmp_path / "star_temp"


def test_labels_for_each_overlap_case():
    lab = {1: (np.array([0, 1]), np.array([0, 0])), 2: (np.array([10]), np.array([0]))}
    dec = {1: (True, None, "user"), 2: (False, None, "user")}
    run = {5: (np.array([1]), np.array([0])), 6: (np.array([10]), np.array([0])),
           7: (np.array([30]), np.array([30])), 8: (np.array([1, 10]), np.array([0, 0]))}
    got, unbacked = ot.label_run_blobs(lab, dec, run)
    assert got == {5: ot.REMOVE, 6: ot.KEEP, 7: ot.NONE, 8: ot.REMOVE}
    assert unbacked == 0
    got, unbacked = ot.label_run_blobs(lab, dec, {7: run[7]})
    assert unbacked == 1


def test_build_counts_and_readable(tmp_path):
    labels, temp = make(tmp_path)
    out = tmp_path / "t.csv"
    counts = ot.build({"seq": temp}, labels, out)
    assert counts[("seq", "label 1")] == 2
    assert counts[("seq", "label 0")] == 1
    assert counts[("seq", "source overlap-remove")] == 2
    assert counts[("seq", "source overlap-keep")] == 1
    assert counts[("seq", "left out: none")] == 1
    assert counts[("seq", "rows dropped")] == 1
    assert counts[("seq", "labelled removals with no 1.0 blob")] == 1  # blob 3
    lines = out.read_text().strip().split("\n")
    assert lines[0].startswith("sequence,frame,group,label,source,size,")
    assert sorted(l.split(",")[2] for l in lines[1:]) == ["10", "11", "13"]
    table = train.read_table(out)
    assert list(table.label) == [1, 0, 1]
    assert table.x.shape == (3, len(train.FEATURES))

    ot.build({"seq": temp}, labels, out, include_unlabelled=True)
    rows = [l.split(",") for l in out.read_text().strip().split("\n")[1:]]
    assert [r[4] for r in rows] == ["overlap-remove", "overlap-keep", "none", "overlap-remove"]
    assert rows[2][3] == "0"


def test_old_and_new_width_rows_are_both_read(tmp_path):
    n = len(ot.FEATURES)
    path = tmp_path / "outlier_data.csv"
    widths = (ot.OLD_WIDTH, n, ot.SCALED_WIDTH)
    path.write_text("".join(",".join([str(i + 1)] * (w + 1)) + "\n" for i, w in enumerate(widths)))
    rows, dropped = ot.feature_rows(path)
    assert dropped == 0
    unknown = ["-1"] * (n - ot.SCALED_WIDTH)
    assert rows[1] == ["1"] * ot.OLD_WIDTH + ["0"] * (ot.SCALED_WIDTH - ot.OLD_WIDTH) + unknown
    assert rows[2] == ["2"] * n
    assert rows[3] == ["3"] * ot.SCALED_WIDTH + unknown


def test_gap_frames_are_skipped(tmp_path):
    labels, temp = make(tmp_path)
    counts = ot.build({"seq": temp}, labels, tmp_path / "t.csv", gaps=["seq:5-9"])
    assert counts[("seq", "gap frames")] == 1
    assert counts[("seq", "label 1")] == 0
