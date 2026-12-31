"""Build a labelled table of star 1.0 blobs, labels carried over from the 0.7.0 hand labels by pixel overlap.

A run of today's cli finds its own blobs (a sparse trail can be one blob spanning the frame), so a 0.7.0 label
cannot be matched by blob id. Each 1.0 blob is labelled by the pixels it covers, the way experiments/ab_score.py
scores a run:

  remove  some pixel lies under a labelled-remove blob   (label 1, source overlap-remove)
  keep    pixels lie only under labelled-keep blobs      (label 0, source overlap-keep)
  none    no labelled pixel under it; 0.7.0 never showed it. Left out unless --include-unlabelled
          (label 0, source none).

A blob touching both a remove and a keep blob is remove. Labelled removals that no 1.0 blob touches cannot become
rows; they are counted and printed.

    python3 overlap_table.py --run SEQUENCE=STAR_TEMP_DIR ... [--labels BASE] [--out labelled.csv]
                             [--include-unlabelled] [--include-trashed] [--gaps SEQUENCE:FIRST-LAST ...]

STAR_TEMP_DIR is the run's star_temp_<name>; its outliers/<frame>/ holds outliers.bin and outlier_data.csv.
BASE (default /mnt/branch/star_validated) holds <SEQUENCE>-outliers/<frame>/ with the 0.7.0 labels.
Needs only numpy; the output is read by train.read_table.
"""
from __future__ import annotations

import argparse
import re
import sys
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "experiments"))
from ab_score import read_blobs, read_decisions  # noqa: E402

BASE = "/mnt/branch/star_validated"
# OutlierGroupFeature declaration order, the order the values are written in
FEATURES = ("size,width,height,centerX,centerY,minX,minY,maxX,maxY,hypotenuse,aspectRatio,fillAmount,surfaceAreaRatio,"
            "averagebrightness,medianBrightness,maxBrightness,numberOfNearbyOutliersInSameFrame,maxHoughTransformCount,"
            "pixelBorderAmount,averageLineVariance,medianLineVariance,lineLength,nearbyDirectOverlapScore,"
            "boundingBoxOverlapScore,lineIntensityScore,linePixelScore,borderBrightness,bunchCount,medianBunchSize,"
            "maxBunchSize,neighborLineThetaScore,neighborLineRhoScore,neighborLineSizeScore,neighborLineBrightnessScore,"
            "neighborLineDistanceScore,"
            "hypotenuseByDiagonal,lineLengthByDiagonal,averageLineVarianceByDiagonal,medianLineVarianceByDiagonal,"
            "lineIntensityScoreByDiagonal,linePixelScoreByDiagonal,bunchCountScaled,medianBunchSizeByArea,"
            "maxBunchSizeByArea,numberOfNearbyOutliersScaled,neighborLineThetaScoreScaled,neighborLineRhoScoreScaled,"
            "neighborLineSizeScoreScaled,neighborLineBrightnessScoreScaled,neighborLineDistanceScoreScaled,"
            "skyPersistence,skyPersistenceFraction").split(",")
OLD_WIDTH = 35  # values in a file written before the resolution independent features
SCALED_WIDTH = 50  # values in a file written before the sky persistence features
NUMBER = re.compile(r"^\d+$")
REMOVE, KEEP, NONE = "overlap-remove", "overlap-keep", "none"


def label_run_blobs(lab_blobs, lab_dec, run_blobs):
    """{run blob id: REMOVE | KEEP | NONE} and the count of labelled-remove blobs no run blob touches."""
    if not run_blobs:
        removes = sum(1 for g in lab_blobs if g in lab_dec and lab_dec[g][0])
        return {}, removes
    boxes = list(lab_blobs.values()) + list(run_blobs.values())
    w = 1 + max(int(x.max()) for x, _ in boxes if len(x))
    h = 1 + max(int(y.max()) for _, y in boxes if len(y))
    truth = np.zeros((h, w), dtype=np.uint8)  # 0 nothing, 1 keep, 2 remove
    for gid, (x, y) in lab_blobs.items():
        dec = lab_dec.get(gid)
        if dec is None:
            continue
        if dec[0]:
            truth[y, x] = 2
        else:
            truth[y, x] = np.maximum(truth[y, x], 1)
    out = {}
    covered = np.zeros((h, w), dtype=bool)
    for gid, (x, y) in run_blobs.items():
        t = truth[y, x]
        out[gid] = REMOVE if (t == 2).any() else KEEP if (t == 1).any() else NONE
        covered[y, x] = True
    unbacked = 0
    for gid, (x, y) in lab_blobs.items():
        dec = lab_dec.get(gid)
        if dec is not None and dec[0] and not covered[y, x].any():
            unbacked += 1
    return out, unbacked


def feature_rows(path):
    """id -> list of one value text per feature (OLD_WIDTH rows are filled with 0); rows of the wrong width or with an unusable id are dropped (as build_table.py)."""
    rows, dropped = {}, 0
    if not Path(path).exists():
        return rows, 0
    for row in Path(path).read_text().split("\n"):
        if not row.strip():
            continue
        cells = row.split(",")
        if len(cells) not in (OLD_WIDTH + 1, SCALED_WIDTH + 1, len(FEATURES) + 1):
            dropped += 1
            continue
        try:
            gid_value = float(cells[0])
        except ValueError:
            dropped += 1
            continue
        if not (0 <= gid_value <= 65535):
            dropped += 1
            continue
        values = [c.strip() for c in cells[1:]]
        # an older file: 0 in the resolution independent columns it lacks, -1 (not known) for sky persistence
        values += ["0"] * (SCALED_WIDTH - len(values))
        rows[int(gid_value)] = values + ["-1"] * (len(FEATURES) - len(values))
    return rows, dropped


def build(runs, labels_base, out_path, include_unlabelled=False, gaps=(), include_trashed=False):
    """runs: {sequence: star_temp dir}. Returns Counter keyed (sequence, what) with what in rows/label/source/missing."""
    counts = Counter()
    gap_set = set()
    for g in gaps:
        seq, span = g.split(":")
        a, b = span.split("-")
        gap_set.update((seq, f) for f in range(int(a), int(b) + 1))
    with open(out_path, "w") as out:
        out.write("sequence,frame,group,label,source," + ",".join(FEATURES) + "\n")
        for seq, temp in runs.items():
            odir = Path(temp) / "outliers"
            frames = sorted(int(e.name) for e in odir.iterdir() if NUMBER.match(e.name)) if odir.is_dir() else []
            for frame in frames:
                if (seq, frame) in gap_set:
                    counts[(seq, "gap frames")] += 1
                    continue
                ldir = Path(labels_base) / f"{seq}-outliers" / str(frame)
                lab_blobs = read_blobs(f"{ldir}/outliers.bin")
                lab_dec = read_decisions(f"{ldir}/OutlierGroupPaintData.json")
                if not lab_blobs:
                    counts[(seq, "frames without labels")] += 1
                    continue
                rdir = odir / str(frame)
                run_blobs = read_blobs(f"{rdir}/outliers.bin")
                if include_trashed:  # outlier_data.csv has rows for these too
                    run_blobs.update(read_blobs(f"{rdir}/dust.bin"))
                labels, unbacked = label_run_blobs(lab_blobs, lab_dec, run_blobs)
                counts[(seq, "labelled removals with no 1.0 blob")] += unbacked
                counts[(seq, "frames")] += 1
                rows, dropped = feature_rows(f"{rdir}/outlier_data.csv")
                counts[(seq, "rows dropped")] += dropped
                for gid in sorted(rows):
                    source = labels.get(gid)
                    if source is None:  # no pixels in outliers.bin (dust or a dropped blob)
                        counts[(seq, "rows without blob")] += 1
                        continue
                    if source == NONE and not include_unlabelled:
                        counts[(seq, "left out: none")] += 1
                        continue
                    label = 1 if source == REMOVE else 0
                    counts[(seq, f"label {label}")] += 1
                    counts[(seq, f"source {source}")] += 1
                    out.write(f"{seq},{frame},{gid},{label},{source}," + ",".join(rows[gid]) + "\n")
    return counts


def report(counts):
    lines = []
    for seq in sorted({s for s, _ in counts}):
        lines.append(seq)
        for (s, what), n in sorted(counts.items()):
            if s == seq:
                lines.append(f"  {what:40s} {n}")
    return "\n".join(lines)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run", action="append", required=True, metavar="SEQUENCE=STAR_TEMP")
    ap.add_argument("--labels", default=BASE)
    ap.add_argument("--out", default="labelled.csv")
    ap.add_argument("--include-unlabelled", action="store_true")
    ap.add_argument("--include-trashed", action="store_true",
                    help="also label the blobs in dust.bin (the pre-filter's trash)")
    ap.add_argument("--gaps", nargs="*", default=[], metavar="SEQUENCE:FIRST-LAST")
    a = ap.parse_args(argv)
    runs = dict(r.split("=", 1) for r in a.run)
    counts = build(runs, a.labels, a.out, a.include_unlabelled, a.gaps, a.include_trashed)
    print(report(counts))
    return 0


if __name__ == "__main__":
    sys.exit(main())
