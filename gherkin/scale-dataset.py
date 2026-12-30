#!/usr/bin/env python3
"""A labelled dataset at another size, and what star finds in it compared with the original.

  scale-dataset.py scale <dataset dir> <out dir> [--factor 2] [--ffmpeg ffmpeg]
  scale-dataset.py compare <report of the original> <report of the scaled copy>

`scale` resizes every TIFF of a dataset (frames and labels.json, as test_data/ keeps them) and
multiplies the labels' points and widths by the same factor; ids and file names stay.

`compare` reads two `star-removal-verify --temp --report` files and compares them three ways, over
the objects the verifier could measure in both:

  removed   it passed
  found     it passed, or failed for a reason other than never being detected or only as dust
  detected  it passed, or any group touched it, dust too
"""
import argparse
import glob
import json
import os
import subprocess


def scale(args):
    os.makedirs(args.out)
    for frame in sorted(glob.glob(os.path.join(args.dataset, "*.tif"))):
        subprocess.run(
            [args.ffmpeg, "-v", "error", "-i", frame,
             "-vf", f"scale=iw*{args.factor}:ih*{args.factor}:flags=bicubic",
             "-pix_fmt", "rgb48le", "-compression_algo", "lzw",
             os.path.join(args.out, os.path.basename(frame))],
            check=True)
    with open(os.path.join(args.dataset, "labels.json")) as f:
        labels = json.load(f)
    for objects in labels["frames"].values():
        for item in objects:
            item["points"] = [[x * args.factor, y * args.factor] for x, y in item["points"]]
            item["width"] = item["width"] * args.factor
    with open(os.path.join(args.out, "labels.json"), "w") as f:
        json.dump(labels, f, indent=1)


# a failure's diagnosis starting with one of these means the object does not count
MEASURES = {
    "removed": ("",),
    "found": ("not detected", "detected but discarded as dust"),
    "detected": ("not detected",),
}


def seen(path, misses):
    """id -> whether the object counts, for every object the report measured."""
    with open(path) as f:
        report = json.load(f)
    ret = {}
    for item in report["objects"]:
        status = item["status"]
        why = item.get("diagnosis") or ""
        if status == "pass":
            ret[item["id"]] = True
        elif status == "fail":
            if why.startswith("no outlier data"):
                raise SystemExit(f"{path}: {item['id']}: {why}")
            ret[item["id"]] = not why.startswith(misses)
    return ret


def compare(args):
    for name, misses in MEASURES.items():
        one, two = seen(args.original, misses), seen(args.scaled, misses)
        # an object the verifier could measure in one copy only (too faint, say) says nothing
        at_one = [i for i, f in one.items() if f and i in two]
        kept = [i for i in at_one if two[i]]
        lost = [i for i in at_one if not two[i]]
        print(f"{name}: {sum(one.values())} of {len(one)} original, "
              f"{sum(two.values())} of {len(two)} scaled; at both {len(kept)} of {len(at_one)} "
              f"({100 * len(kept) / max(1, len(at_one)):.1f}%)")
        print(f"  lost: {' '.join(sorted(lost)) or 'none'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    s = commands.add_parser("scale")
    s.add_argument("dataset")
    s.add_argument("out")
    s.add_argument("--factor", type=int, default=2)
    s.add_argument("--ffmpeg", default="ffmpeg")
    s.set_defaults(run=scale)
    c = commands.add_parser("compare")
    c.add_argument("original")
    c.add_argument("scaled")
    c.set_defaults(run=compare)
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
