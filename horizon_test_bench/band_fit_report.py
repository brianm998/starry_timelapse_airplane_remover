#!/usr/bin/env python3
"""Aggregate the CSV from `horizon_test_bench band-fit` into markdown tables and a verdict.

usage: band_fit_report.py band-fit.csv > report-body.md
"""
import csv
import sys
from collections import defaultdict


def main(path):
    rows = [r for r in csv.DictReader(open(path)) if r["method"]]
    bands = []
    for r in rows:
        if r["band"] not in bands:
            bands.append(r["band"])
    groups = []
    for r in rows:
        if r["group"] not in groups:
            groups.append(r["group"])

    def mean(xs):
        return sum(xs) / len(xs) if xs else float("nan")

    # per (group, band, method): frame means
    cell = defaultdict(list)
    for r in rows:
        cell[(r["group"], r["band"], r["method"])].append(r)

    def agg(rs, key):
        return mean([float(r[key]) for r in rs])

    out = []
    out.append("### Per sequence group: mean |error| px (mean over frames) — current / skytracking / ratio\n")
    out.append("| group | frames | " + " | ".join(bands) + " |")
    out.append("|---|---|" + "---|" * len(bands))
    ratios = {}
    for g in groups:
        nframes = len(cell[(g, bands[0], "current")])
        cs = []
        for b in bands:
            c = agg(cell[(g, b, "current")], "mean_px")
            s = agg(cell[(g, b, "skytracking")], "mean_px")
            ratios[(g, b)] = (c, s)
            cs.append("%.1f / %.1f / %.2f" % (c, s, s / c if c else float("nan")))
        out.append("| %s | %d | %s |" % (g, nframes, " | ".join(cs)))
    out.append("")
    out.append("### Overall (all frames pooled): current vs skytracking\n")
    out.append("| band | method | mean px | mean % height | p95 px | >10px % | >25px % | max px | s/frame |")
    out.append("|---|---|---|---|---|---|---|---|---|")
    for b in bands:
        for m in ("current", "skytracking"):
            rs = [r for r in rows if r["band"] == b and r["method"] == m]
            out.append("| %s | %s | %.2f | %.3f | %.1f | %.2f | %.2f | %.0f | %.2f |" % (
                b, m, agg(rs, "mean_px"), agg(rs, "mean_pct"), agg(rs, "p95_px"),
                agg(rs, "gt10_pct"), agg(rs, "gt25_pct"), max(float(r["max_px"]) for r in rs),
                agg(rs, "seconds")))
    out.append("")
    out.append("### Per group, per band, all metrics (means over frames)\n")
    out.append("| group | band | method | mean px | mean % | p95 | >10px % | >25px % | max | s |")
    out.append("|---|---|---|---|---|---|---|---|---|---|")
    for g in groups:
        for b in bands:
            for m in ("current", "skytracking"):
                rs = cell[(g, b, m)]
                out.append("| %s | %s | %s | %.2f | %.3f | %.1f | %.2f | %.2f | %.0f | %.2f |" % (
                    g, b, m, agg(rs, "mean_px"), agg(rs, "mean_pct"), agg(rs, "p95_px"),
                    agg(rs, "gt10_pct"), agg(rs, "gt25_pct"), max(float(r["max_px"]) for r in rs),
                    agg(rs, "seconds")))
    out.append("")
    out.append("### Every pair (mean |error| px: current / skytracking)\n")
    out.append("| group | frame | " + " | ".join(bands) + " |")
    out.append("|---|---|" + "---|" * len(bands))
    byframe = defaultdict(dict)
    order = []
    for r in rows:
        k = (r["group"], r["frame"])
        if k not in byframe:
            order.append(k)
        byframe[k][(r["band"], r["method"])] = float(r["mean_px"])
    for k in order:
        cells = ["%.1f / %.1f" % (byframe[k].get((b, "current"), float("nan")),
                                  byframe[k].get((b, "skytracking"), float("nan"))) for b in bands]
        out.append("| %s | %s | %s |" % (k[0], k[1], " | ".join(cells)))
    out.append("")

    # verdict
    losses = []
    for g in groups:
        c, s = ratios[(g, "follow±250")]
        if not s < c:
            losses.append("%s: follow±250 skytracking %.1f px vs current %.1f px" % (g, s, c))
        for b in bands:
            c, s = ratios[(g, b)]
            if s > 1.25 * c:
                losses.append("%s: %s skytracking %.1f px > 1.25 x current %.1f px" % (g, b, s, c))
    if losses:
        out.append("VERDICT: REJECT")
        out.append("")
        for l in losses:
            out.append("- " + l)
    else:
        out.append("VERDICT: ADOPT")
    print("\n".join(out))


main(sys.argv[1])
