#!/usr/bin/env python3
"""Summarise io_profile.py results: decode attribution, critical-path shares, retention.

    python3 scripts/profile/io_analyze.py <results folder> [arm folder ...]

Prints markdown.  Times in the event log are steady-clock nanoseconds.
"""
import collections, csv, gzip, json, os, re, sys

LOG_LINE = re.compile(r"DecodedFrameStore: (\d+) loads, (\d+) served from pinned decodes, (\d+) decodes")


def union(intervals):
    out = []
    for a, b in sorted(intervals):
        if out and a <= out[-1][1]:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return out


def subtract(left, right):
    """left minus right; both already unions."""
    out, j = [], 0
    for a, b in left:
        while j < len(right) and right[j][1] <= a:
            j += 1
        k = j
        while k < len(right) and right[k][0] < b:
            if right[k][0] > a:
                out.append([a, right[k][0]])
            a = max(a, right[k][1])
            k += 1
        if a < b:
            out.append([a, b])
    return out


def seconds(intervals):
    return sum(b - a for a, b in intervals) / 1e9


def load(arm):
    with open(os.path.join(arm, "meta.json")) as f:
        meta = json.load(f)
    events = []
    with gzip.open(os.path.join(arm, "io.tsv.gz"), "rt", errors="replace") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 9:
                continue
            kind, detail, op, entry, thread, size, t0, t1, path = parts
            events.append((kind, detail, op, entry, thread, int(size), int(t0), int(t1), path))
    with open(os.path.join(arm, "star.log"), errors="replace") as f:
        match = LOG_LINE.search(f.read())
    return meta, events, match.groups() if match else None


def classify(path, meta):
    if path.startswith(meta["input_dir"]):
        return "original"
    parts = path.split("/")
    for name in ("mergedHorizon", "horizon", "aligned-reference", "auto-processed", "consensus"):
        if any(p == name or p.startswith(name) for p in parts[:-1]):
            return name
    return parts[-2] if len(parts) > 1 else "?"


def entry_name(entry):
    return entry.replace("cache:StarCore/", "ImageCache ").replace(".swift", "") or "other"


def reason(previous, entry):
    if previous is None:
        return "first decode"
    if entry == "store.unpinned":
        return "loaded again, never pinned"
    if entry == "store.pinned":
        return "pin released" if previous == "store.pinned" else "other loader had it, store did not"
    if previous.startswith("cache:"):
        return "weak cache entry freed"
    return "other loader had it, cache did not"


def percentile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))] if values else 0.0


def lru_misses(accesses, capacity):
    held, used, misses = collections.OrderedDict(), 0, 0
    for path, size in accesses:
        if path in held:
            held.move_to_end(path)
            continue
        misses += 1
        held[path] = size
        used += size
        while used > capacity and len(held) > 1:
            used -= held.popitem(last=False)[1]
    return misses


def report(arm):
    meta, events, log = load(arm)
    wall = meta["end"] - meta["start"]
    name = os.path.basename(arm)
    print("\n## %s\n" % name)
    print("wall %.0f s, exit %s, %d frames, input %.1f GB on %s (%s), memory limit %s MB, throttle %s MB/s, merge GPU env %s\n" % (
        wall, meta["exit"], meta["frames"], meta["input_bytes"] / 1e9,
        meta["input_volume"].get("mount"), meta["input_volume"].get("Protocol"),
        meta.get("STAR_MEMORY_LIMIT_MB"), meta.get("STAR_IO_THROTTLE_MBPS"),
        meta["STAR_USE_GPU_FOR_MERGE"]))
    compressor, load1 = [meta["compressor_before"]], []
    with open(os.path.join(arm, "monitor.csv")) as f:
        for row in csv.DictReader(f):
            compressor.append(int(row["compressor_bytes"]))
            load1.append(float(row["load1"]))
    cpu = ""
    with open(os.path.join(arm, "time.txt")) as f:
        m = re.search(r"([\d.]+) real +([\d.]+) user +([\d.]+) sys", f.read())
        if m:
            cpu = "user+sys %.0f s" % (float(m.group(2)) + float(m.group(3)))
    print("compressor max %.1f GB, load average %.0f to %.0f, %s\n" % (
        max(compressor) / 1e9, min(load1 or [0]), max(load1 or [0]), cpu))

    decodes = sorted((e for e in events if e[0] == "decode"), key=lambda e: e[6])
    hits = [e for e in events if e[0] == "hit"]
    groups = collections.defaultdict(lambda: [0, set(), 0.0, []])
    reasons, gaps, previous, last = collections.Counter(), collections.defaultdict(list), {}, {}
    for kind, detail, op, entry, thread, size, t0, t1, path in sorted(decodes + hits, key=lambda e: e[6]):
        if kind == "decode":
            cls = classify(path, meta)
            g = groups[(cls, entry_name(entry), op or "-", detail)]
            g[0] += 1
            g[1].add(path)
            g[2] += (t1 - t0) / 1e9
            g[3].append((t1 - t0) / 1e6)
            why = reason(previous.get(path), entry)
            reasons[(cls, why)] += 1
            if path in last:
                gaps[(cls, why)].append((t0 - last[path]) / 1e9)
            previous[path] = entry
        last[path] = t1
    print("| class | entry point | op | reader | decodes | distinct files | per file | summed s | median ms |")
    print("|---|---|---|---|---|---|---|---|---|")
    for (cls, entry, op, detail), (n, paths, total, ms) in sorted(groups.items(), key=lambda kv: -kv[1][0]):
        print("| %s | %s | %s | %s | %d | %d | %.2f | %.0f | %.0f |" % (
            cls, entry, op, detail, n, len(paths), n / len(paths), total, percentile(ms, 0.5)))
    per_class = collections.defaultdict(lambda: [0, set()])
    for e in decodes:
        c = per_class[classify(e[8], meta)]
        c[0] += 1
        c[1].add(e[8])
    print("\nBy class: " + ", ".join("%s %d decodes of %d files (%.2f)" % (
        k, n, len(p), n / len(p)) for k, (n, p) in sorted(per_class.items())))
    store_hits = sum(1 for e in hits if e[1] == "store")
    store_decodes = sum(1 for e in decodes if e[3].startswith("store."))
    print("\nReconciliation: events give %d store loads, %d pinned hits, %d store decodes; log line: %s. All full decodes: %d.\n" % (
        store_hits + store_decodes, store_hits, store_decodes,
        "%s loads, %s hits, %s decodes" % log if log else "none", len(decodes)))
    print("| class | why decoded | decodes | gap since last use, median s | p90 s |")
    print("|---|---|---|---|---|")
    for key, n in sorted(reasons.items()):
        g = gaps.get(key, [])
        print("| %s | %s | %d | %s | %s |" % (key[0], key[1], n,
              "%.1f" % percentile(g, 0.5) if g else "-", "%.1f" % percentile(g, 0.9) if g else "-"))

    print("\nRetention: full decodes if one LRU cache of decoded images of this size served every load "
          "(replacing the pins and weak cache), by replaying this run's accesses\n")
    accesses = collections.defaultdict(list)
    sizes = {e[8]: e[5] for e in decodes}
    for e in sorted(decodes + hits, key=lambda e: e[6]):
        accesses["all"].append((e[8], sizes.get(e[8], 0)))
        accesses[classify(e[8], meta)].append((e[8], sizes.get(e[8], 0)))
    caps = [1, 2, 4, 8, 16, 32]
    print("| class | decodes now | " + " | ".join("%d GB" % c for c in caps) + " | files |")
    print("|---|---|" + "---|" * (len(caps) + 1))
    for cls, stream in sorted(accesses.items()):
        now = len(decodes) if cls == "all" else per_class[cls][0]
        print("| %s | %d | %s | %d |" % (cls, now, " | ".join(
            str(lru_misses(stream, c * 1e9)) for c in caps), len({p for p, _ in stream})))

    io_kinds = ("decode", "write.encode", "write.flush", "throttle")
    io = [e for e in events if e[0] in io_kinds]
    dec = union([(e[6], e[7]) for e in events if e[0] == "decode"])
    wri = union([(e[6], e[7]) for e in events if e[0].startswith("write.")])
    all_io = union([(e[6], e[7]) for e in io])
    by_thread = collections.defaultdict(list)
    for e in io + [e for e in events if e[0] == "gate.wait"]:
        by_thread[e[4]].append((e[6], e[7]))
    by_thread = {t: union(v) for t, v in by_thread.items()}
    work = []
    for e in events:
        if e[0] == "cpu":
            work += subtract([[e[6], e[7]]], by_thread.get(e[4], []))
    work = union(work)
    alone = subtract(all_io, work)
    print("\nCritical path (share of wall %.0f s):\n" % wall)
    print("| measure | seconds | share |")
    print("|---|---|---|")
    for label, value in (("(a) a decode in flight", seconds(dec)), ("(a) a write in flight", seconds(wri)),
                         ("(a) decode or write in flight", seconds(all_io)),
                         ("(b) decode or write in flight and no other CPU work item", seconds(alone)),
                         ("any CPU work item not doing I/O", seconds(work))):
        print("| %s | %.0f | %.0f%% |" % (label, value, 100 * value / wall))
    ops = collections.defaultdict(lambda: [0, 0.0, []])
    for e in events:
        if e[0] == "op":
            o = ops[e[1]]
            o[0] += 1
            o[1] += (e[7] - e[6]) / 1e9
            o[2].append((e[6], e[7]))
    print("\n| op | count | op seconds | of which decode s | write s | I/O share of op time | span s |")
    print("|---|---|---|---|---|---|---|")
    for op, (n, total, spans) in sorted(ops.items()):
        d = sum((e[7] - e[6]) / 1e9 for e in io if e[2] == op and e[0] == "decode")
        w = sum((e[7] - e[6]) / 1e9 for e in io if e[2] == op and e[0].startswith("write."))
        span = (max(b for _, b in spans) - min(a for a, _ in spans)) / 1e9
        print("| %s | %d | %.0f | %.0f | %.0f | %.0f%% | %.0f |" % (
            op, n, total, d, w, 100 * (d + w) / total if total else 0, span))
    # (c): the stretch in which MergeOp is the only kind of op running
    merge = union(ops["MergeOp"][2]) if "MergeOp" in ops else []
    others = union([s for op, v in ops.items() if op != "MergeOp" for s in v[2]])
    only = subtract(merge, others)
    if only:
        inside = seconds(only) - seconds(subtract(only, all_io))
        lonely = seconds(only) - seconds(subtract(only, alone))
        print("\n(c) MergeOp-only stretch: %.0f s; I/O in flight %.0f s (%.0f%%), I/O and no other work %.0f s (%.0f%%)" % (
            seconds(only), inside, 100 * inside / seconds(only), lonely, 100 * lonely / seconds(only)))
    waits = collections.defaultdict(float)
    for e in events:
        if e[0] in ("gate.wait", "mem.wait"):
            waits[e[0]] += (e[7] - e[6]) / 1e9
    writes = collections.defaultdict(lambda: [0, 0.0, 0.0])
    for e in events:
        if e[0].startswith("write."):
            key = (classify(e[8], meta), e[1] if e[0] == "write.encode" else "flush " + e[1])
            w = writes[key]
            w[0] += 1
            w[1] += (e[7] - e[6]) / 1e9
            w[2] += e[5] / 1e9
    print("\n| written | how | count | summed s | GB |")
    print("|---|---|---|---|---|")
    for (cls, how), (n, total, gb) in sorted(writes.items()):
        print("| %s | %s | %d | %.0f | %.1f |" % (cls, how, n, total, gb))
    print("\nSummed waits (thread-seconds, not wall): " +
          ", ".join("%s %.0f" % kv for kv in sorted(waits.items())))


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    root = sys.argv[1]
    arms = sys.argv[2:] or sorted(d for d in os.listdir(root)
                                  if os.path.exists(os.path.join(root, d, "io.tsv.gz")))
    for arm in arms:
        report(os.path.join(root, arm))


if __name__ == "__main__":
    main()
