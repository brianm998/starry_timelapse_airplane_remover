#!/usr/bin/env python3
"""Merge the unchanged-outside components of several star-removal-verify reports into one candidate list.

Each report comes from `star-removal-verify --unchanged-outside --collateral-crops-min-area N` on one classifier
configuration. Components of at least --min-area px are merged across reports when their boxes on the same frame
overlap (intersection over the smaller box > 0.3), so a trail left outside the labels by both classifiers is one
candidate. Writes candidates.json and candidates.md to --out; the crop of each candidate is
`<run>/crops/<frame>_changed<i>.png`. Run with `python3 -I`; stdlib only.

  unlabelled-components.py --out DIR legacy=legacy/report.json tables=tables/report.json
  unlabelled-components.py --selftest
"""
import argparse, json, os, sys

# The four components the ticket names (frame, box x0 y0 x1 y1): already known to be real trails.
KNOWN = [
    ("LRT_00080", (3587, 251, 3900, 513)),
    ("LRT_00080", (3265, 0, 3381, 229)),
    ("LRT_00096", (3123, 985, 3337, 1218)),
    ("LRT_00097", (3333, 768, 3500, 1027)),
]


def frame_key(name):
    return os.path.splitext(os.path.basename(name))[0]


def overlap(a, b):
    ix = min(a[2], b[2]) - max(a[0], b[0]) + 1
    iy = min(a[3], b[3]) - max(a[1], b[1]) + 1
    if ix <= 0 or iy <= 0:
        return 0.0
    area = lambda r: (r[2] - r[0] + 1) * (r[3] - r[1] + 1)
    return ix * iy / min(area(a), area(b))


def merge(reports, min_area, thr=0.3):
    """reports: {run: report dict}. Returns candidates sorted by largest area, descending."""
    cands = []
    for run, rep in reports.items():
        for frame, comps in rep.get("collateral", {}).items():
            fk = frame_key(frame)
            for i, c in enumerate(comps):
                if c["area"] < min_area:
                    continue
                box = (c["minX"], c["minY"], c["maxX"], c["maxY"])
                for cand in cands:
                    if cand["frame"] == fk and overlap(cand["box"], box) > thr and run not in cand["runs"]:
                        cand["box"] = (min(cand["box"][0], box[0]), min(cand["box"][1], box[1]),
                                       max(cand["box"][2], box[2]), max(cand["box"][3], box[3]))
                        break
                else:
                    cand = {"frame": fk, "box": box, "runs": {}}
                    cands.append(cand)
                cand["runs"][run] = {"area": c["area"], "peak": c.get("peakDifference"),
                                     "crop": f"{run}/crops/{fk}_changed{i}.png"}
    for cand in cands:
        cand["known"] = any(k[0] == cand["frame"] and overlap(k[1], cand["box"]) > thr for k in KNOWN)
    cands.sort(key=lambda c: (-max(r["area"] for r in c["runs"].values()), c["frame"]))
    return cands


def totals(cands, runs):
    out = {}
    for run in runs:
        areas = [(c["runs"][run]["area"], c["known"]) for c in cands if run in c["runs"]]
        out[run] = {"total": sum(a for a, _ in areas), "without_known": sum(a for a, k in areas if not k)}
    return out


def markdown(cands, runs, tot):
    lines = ["| frame | box (x0,y0-x1,y1) | " + " | ".join(f"{r} px" for r in runs) + " | known | crops |",
             "|---|---|" + "---|" * len(runs) + "---|---|"]
    for c in cands:
        b = c["box"]
        areas = [str(c["runs"][r]["area"]) if r in c["runs"] else "-" for r in runs]
        crops = ", ".join(c["runs"][r]["crop"] for r in runs if r in c["runs"])
        lines.append(f"| {c['frame']} | {b[0]},{b[1]}-{b[2]},{b[3]} | " + " | ".join(areas) +
                     f" | {'yes' if c['known'] else ''} | {crops} |")
    lines.append("")
    for r in runs:
        lines.append(f"- {r}: total {tot[r]['total']} px, without the known components {tot[r]['without_known']} px")
    return "\n".join(lines) + "\n"


def selftest():
    def rep(*items):
        return {"collateral": {"LRT_00080.tif": [dict(minX=a, minY=b, maxX=c, maxY=d, area=n, peakDifference=0.1)
                                                 for a, b, c, d, n in items]}}
    r = {"legacy": rep((3590, 255, 3895, 510, 7000), (10, 10, 20, 20, 50), (500, 500, 600, 600, 400)),
         "tables": rep((3587, 251, 3900, 513, 7647), (2000, 2000, 2100, 2100, 320))}
    c = merge(r, 300)
    assert len(c) == 3, c
    assert c[0]["known"] and set(c[0]["runs"]) == {"legacy", "tables"}
    assert c[0]["runs"]["tables"]["crop"] == "tables/crops/LRT_00080_changed0.png"
    assert [x["known"] for x in c] == [True, False, False]
    t = totals(c, ["legacy", "tables"])
    assert t["legacy"] == {"total": 7400, "without_known": 400}, t
    assert t["tables"]["without_known"] == 320
    assert overlap((0, 0, 9, 9), (20, 20, 30, 30)) == 0.0
    md = markdown(c, ["legacy", "tables"], t)
    assert "LRT_00080" in md and "yes" in md
    print("ok")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out")
    ap.add_argument("--min-area", type=int, default=300)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("reports", nargs="*", help="name=path/to/report.json")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.out or not a.reports:
        ap.error("--out and at least one name=report.json are required")
    reports = {}
    for spec in a.reports:
        name, _, path = spec.partition("=")
        with open(path) as f:
            reports[name] = json.load(f)
    runs = list(reports)
    cands = merge(reports, a.min_area)
    tot = totals(cands, runs)
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "candidates.json"), "w") as f:
        json.dump({"min_area": a.min_area, "totals": tot,
                   "candidates": [dict(c, box=list(c["box"])) for c in cands]}, f, indent=2)
    with open(os.path.join(a.out, "candidates.md"), "w") as f:
        f.write(markdown(cands, runs, tot))
    print(f"{len(cands)} candidates; see {a.out}/candidates.md")


if __name__ == "__main__":
    sys.exit(main())
