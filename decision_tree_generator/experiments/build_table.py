"""Write labelled.csv for the four identity sequences without compiling anything.

A read-only mirror of StarCore's LabelledOutlierTable.append (what `outlier_feature_data_classifier --output`
runs): same header, same rows, same label and source rules. It exists because that tool needs a StarCore
build and also rewrites the per-frame positive/negative files on the share; this reads only, on a few I/O
threads, so it is light on the machine that holds the data.

Differences from the Swift tool: feature values are copied as the text in the feature file, not reparsed and
reprinted (the same doubles), and nothing is written beside the frames.

    python3 build_table.py <output-dir>
"""
import json, os, re, sys, time
from concurrent.futures import ThreadPoolExecutor

BASE = "/mnt/branch/star_validated"
SEQUENCES = ["LRT_02_18_2023-a7sii-2-aurora-topaz-star-v-0_7_0-strong",
             "LRT_03_16_2024-fx3-2-aurora-topaz-star-v-0_7_0-strong",
             "LRT_07_15_2023-a7riiia-2-aurora-topaz-star-v-0_7_0-strong",
             "LRT_12_22_2022-a9-2-aurora-topaz-star-v-0_7_0-strong"]
# OutlierGroupFeature declaration order, which is the order the values are written in
FEATURES = ("size,width,height,centerX,centerY,minX,minY,maxX,maxY,hypotenuse,aspectRatio,fillAmount,surfaceAreaRatio,"
            "averagebrightness,medianBrightness,maxBrightness,numberOfNearbyOutliersInSameFrame,maxHoughTransformCount,"
            "pixelBorderAmount,averageLineVariance,medianLineVariance,lineLength,nearbyDirectOverlapScore,"
            "boundingBoxOverlapScore,lineIntensityScore,linePixelScore,borderBrightness,bunchCount,medianBunchSize,"
            "maxBunchSize,neighborLineThetaScore,neighborLineRhoScore,neighborLineSizeScore,neighborLineBrightnessScore,"
            "neighborLineDistanceScore").split(",")
WIDTH = len(FEATURES) + 1
NUMBER = re.compile(r"^\d+$")


def decisions(path):
    flat = json.load(open(path))
    out = {}
    for gid, reason in zip(flat[0::2], flat[1::2]):
        if "userSelected" in reason:
            out[int(gid)] = (1 if reason["userSelected"]["_0"] else 0, "user")
        else:
            out[int(gid)] = (1 if reason["fromClassifier"]["_0"] > 0 else 0, "classifier")
    return out


def frame_lines(sequence, frame):
    d = f"{BASE}/{sequence}-outliers/{frame}"
    feature_path, paint_path = f"{d}/outlier_data.csv", f"{d}/OutlierGroupPaintData.json"
    if not (os.path.exists(feature_path) and os.path.exists(paint_path)):
        return None, 0
    dec = decisions(paint_path)
    lines, dropped = [], 0
    for row in open(feature_path).read().split("\n"):
        cells = row.split(",")
        if len(cells) != WIDTH:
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
        gid = int(gid_value)
        label, source = dec.get(gid, (0, "none"))
        lines.append(f"{sequence},{frame},{gid},{label},{source}," + ",".join(c.strip() for c in cells[1:]))
    return lines, dropped


def main(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    t0 = time.time()
    with open(f"{out_dir}/labelled.csv", "w") as out, ThreadPoolExecutor(6) as pool:
        out.write("sequence,frame,group,label,source," + ",".join(FEATURES) + "\n")
        for sequence in sorted(SEQUENCES):
            frames = sorted(int(e) for e in os.listdir(f"{BASE}/{sequence}-outliers") if NUMBER.match(e))
            read = skipped = rows = dropped = removes = 0
            for lines, d in pool.map(lambda f: frame_lines(sequence, f), frames):
                if lines is None:
                    skipped += 1
                    continue
                read += 1
                rows += len(lines)
                dropped += d
                removes += sum(1 for line in lines if line.split(",", 4)[3] == "1")
                if lines:
                    out.write("\n".join(lines) + "\n")
            print(f"{sequence}: frames read {read}, skipped {skipped}, rows {rows}, removals {removes}, "
                  f"rows dropped {dropped}, {time.time()-t0:.0f}s", flush=True)
    print("TABLE-DONE", flush=True)


if __name__ == "__main__":
    main(sys.argv[1])
