#!/usr/bin/env python3
"""Turn profile_run.py's results into the tables of plans/APPLE_SILICON_PROFILE.md.

Usage: analyze.py RESULTS_DIR   (writes RESULTS_DIR/summary.md and prints it)
"""
import collections, datetime, glob, json, os, re, sys

# Frames that are blocked, not burning CPU.
IDLE = re.compile(r"psynch|mach_msg|workq_kernreturn|ulock_wait|semaphore_(timed)?wait|semwait|"
                  r"kevent|__select|__wait4|sigsuspend|__read_nocancel|__workq|swtch_pri|"
                  r"cthread_yield|__accept|__recvfrom|start_wqthread")
# The file calls, matched against the symbol alone. A sample counts a thread blocked in one as busy.
FILE_IO = re.compile(r"(__)?(pread|pwrite|read|write|open|close|fsync|lseek|rename|getattrlist)(_nocancel)?$")
ALLOC = re.compile(r"malloc|_free|^free|calloc|memalign|fastMalloc|fastFree|madvise|_xzm|szone|"
                   r"nanov2|mmap|munmap|bzero|vm_allocate|vm_deallocate")
# Matched against the whole line of a frame (symbol and source file): a bare "akaze" would also
# match the `useGPUForAKAZE:` label in Swift signatures.
SUBTREES = [(label, re.compile(pattern)) for label, pattern in (
    ("searchTile", r"searchTile"),
    ("AKAZE", r"akazeDetectAndCompute|AKAZEDetector\.cpp"),
    ("SIFT", r"siftDetectAndCompute|SIFTDetector\.cpp"),
    ("exactwarp::warp", r"exactwarp::warp(?!Coverage)"),
    ("exactwarp::coverage", r"exactwarp::coverage"),
    ("warpCoverage", r"warpCoverage"),
    ("medianImageFromMats", r"medianImageFromMats|medianMergeTyped"),
    ("alignAndMergeBand", r"alignAndMergeBand"),
    ("cloudAwareRefine", r"cloudAwareRefine|cloudaware::"),
    ("tryGPUAlignedMerge", r"tryGPUAlignedMerge"),
    ("mat_wrapper_load", r"mat_wrapper_load"))]
OPS = ["HorizonDetectionOp", "HorizonConsensusOp", "HorizonMergeOp", "HorizonRefinementOp",
       "KeypointOp", "HomographyOp", "AlignmentValidationOp", "MergeOp", "OutlierOp"]
# `HorizonMergeOp` must not count as `MergeOp`.
OP_PATTERNS = [(op, re.compile(r"(?<![A-Za-z])" + op + r"(?![A-Za-z])")) for op in OPS]


def read(path):
    with open(path, errors="replace") as f:
        return f.read()


def stamped(lines, start):
    """(seconds since the epoch, line), from the time star put in each line: the pipe it writes to
    is buffered, so when a line arrived says nothing."""
    midnight = datetime.datetime.fromtimestamp(start).replace(hour=0, minute=0, second=0, microsecond=0)
    out = []
    for line in lines:
        match = re.match(r"(?:\d+\.\d+ )?(\d\d):(\d\d):(\d\d\.\d+) \|", line)
        if match:
            h, m, s = match.groups()
            t = midnight.timestamp() + int(h) * 3600 + int(m) * 60 + float(s)
            if t < start - 3600:  # the run crossed midnight
                t += 86400
            while out and t < out[-1][0] - 3600:
                t += 86400
            out.append((t, line))
    return out


def phases(log, start):
    """First and last log line of each op type, seconds after the start of the arm."""
    spans = {}
    for stamp, line in log:
        for op, pattern in OP_PATTERNS:
            if pattern.search(line):
                t = stamp - start
                first, last = spans.get(op, (t, t))
                spans[op] = (min(first, t), max(last, t))
    return spans


def waits(log):
    granted = [float(m) for _, line in log for m in re.findall(r"reservation granted after ([\d.]+)s", line)]
    off, since, started = 0.0, None, 0
    for stamp, line in log:
        if "GPU resource pools off" in line and since is None:
            since, started = stamp, started + 1
        elif "GPU resource pools back on" in line and since is not None:
            off, since = off + stamp - since, None
    return len(granted), sum(granted), off, started


def peak_footprint(text):
    match = re.search(r"(\d+)\s+peak memory footprint", text)
    cpu = re.search(r"([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys", text)
    return (int(match.group(1)) if match else 0,
            [float(x) for x in cpu.groups()] if cpu else [0, 0, 0])


def tree(path):
    """The call graph of one `sample` file as (depth, count, symbol, whole line)."""
    nodes, inside = [], False
    for line in read(path).splitlines():
        if line.startswith("Call graph:"):
            inside = True
            continue
        if inside:
            if not line.strip() or line.lstrip().startswith("Total number"):
                break
            match = re.match(r"^([ +!:|]*?)(\d+) (.*?)(  \(in |$)", line)
            if match:
                nodes.append((len(match.group(1)), int(match.group(2)), match.group(3), line))
    return nodes


def attribute(nodes, self_by_symbol, inside, alloc_inside):
    """Self samples are a node's count minus its children's."""
    stack = []  # [depth, count, symbol, children, line]

    def close(node):
        depth, count, symbol, children, line = node
        own = count - children
        if own > 0 and not IDLE.search(symbol):
            self_by_symbol[symbol] += own
            names = [n[2] for n in stack] + [symbol]
            lines = [n[4] for n in stack] + [line]
            for target, pattern in SUBTREES:
                if any(pattern.search(n) for n in lines):
                    inside[target] += own
                    if any(ALLOC.search(n) for n in names):
                        alloc_inside[target] += own

    for depth, count, symbol, line in nodes:
        while stack and stack[-1][0] >= depth:
            close(stack.pop())
        if stack:
            stack[-1][3] += count
        stack.append([depth, count, symbol, 0, line])
    while stack:
        close(stack.pop())


def table(header, rows):
    lines = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    lines += ["| " + " | ".join(str(c).replace("|", "\\|") for c in row) + " |" for row in rows]
    return "\n".join(lines) + "\n"


def mean(values):
    return sum(values) / len(values) if values else 0


def report(arm_dir):
    meta = json.loads(read(os.path.join(arm_dir, "meta.json")))
    log = read(os.path.join(arm_dir, "star.log")).splitlines()
    log = stamped(log, meta["start"])
    wall = meta["end"] - meta["start"]
    peak, (real, user, system) = peak_footprint(read(os.path.join(arm_dir, "time.txt")))
    cpu, gpu, compressor = [], [], [meta["compressor_before"]]
    for row in read(os.path.join(arm_dir, "monitor.csv")).splitlines()[1:]:
        f = row.split(",")
        cpu.append(float(f[1] or 0))
        compressor.append(int(f[3]))
        gpu.append(int(f[4]))
    count, seconds, pools_off, times_off = waits(log)
    pool = [line.split("PROF texture pool: ")[1] for _, line in log if "PROF texture pool: " in line]

    out = "## %s / %s\n\n" % (meta["sequence"], meta["arm"])
    out += "Command: `%s` (STAR_USE_GPU_FOR_MERGE %s), %d frames, exit %s.\n\n" % (
        " ".join(meta["command"]), meta["STAR_USE_GPU_FOR_MERGE"], meta["frames"], meta["exit"])
    out += table(["wall s", "user+sys CPU s", "mean %cpu", "mean GPU %", "peak footprint GB",
                  "compressor GB (before / max)", "memory waits", "waited s (summed)",
                  "GPU pools off s (times)", "texture pool"],
                 [["%.0f" % wall, "%.0f" % (user + system), "%.0f" % mean(cpu), "%.0f" % mean(gpu),
                   "%.1f" % (peak / 1e9),
                   "%.1f / %.1f" % (compressor[0] / 1e9, max(compressor) / 1e9),
                   count, "%.0f" % seconds, "%.0f (%d)" % (pools_off, times_off),
                   pool[-1] if pool else "none logged"]])
    spans = phases(log, meta["start"])
    out += "\nPhases (first to last log line of each op type, seconds into the run; they overlap):\n\n"
    out += table(["op", "from", "to", "span"],
                 [[op, "%.0f" % a, "%.0f" % b, "%.0f" % (b - a)]
                  for op, (a, b) in sorted(spans.items(), key=lambda e: e[1])])

    prof = os.path.join(arm_dir, "prof.tsv")
    if os.path.exists(prof):
        rows = []
        for line in read(prof).splitlines()[1:]:
            name, calls, total, low, high = line.split("\t")
            calls, total, low, high = int(calls), int(total), int(low), int(high)
            if name.endswith(".distinct"):
                rows.append([name, calls, "", "", "", ""])
            elif name.endswith((".n", ".bytes")):
                rows.append([name, calls, total, low, "%.1f" % (total / calls), high])
            else:
                rows.append([name, calls, "%.2f" % (total / 1e9), "%.3f" % (low / 1e6),
                             "%.3f" % (total / calls / 1e6), "%.3f" % (high / 1e6)])
        out += ("\nTimers (seconds summed over all threads, ms per call; `.bytes`/`.n` rows are raw "
                "counts):\n\n")
        out += table(["timer", "calls", "total", "min", "mean", "max"], rows)

    # Samples, grouped by the op types running when each was taken.
    self_all, inside, alloc = collections.Counter(), collections.Counter(), collections.Counter()
    by_phase = collections.defaultdict(collections.Counter)
    files = sorted(glob.glob(os.path.join(arm_dir, "samples", "*.txt")))
    for path in files:
        at = float(os.path.basename(path)[:-4]) - meta["start"]
        running = [op for op, (a, b) in spans.items() if a <= at <= b]
        phase = "merge" if "MergeOp" in running else "before merge" if running else "other"
        one = collections.Counter()
        attribute(tree(path), one, inside, alloc)
        self_all.update(one)
        by_phase[phase].update(one)
    total = sum(self_all.values()) or 1
    out += "\nCPU samples (%d files; idle waits excluded), top 30 by self time:\n\n" % len(files)
    out += table(["%", "samples", "symbol"],
                 [["%.1f" % (100.0 * n / total), n, s[:110]] for s, n in self_all.most_common(30)])
    files_total = sum(n for s, n in self_all.items() if FILE_IO.match(s))
    rest = collections.Counter({s: n for s, n in self_all.items() if not FILE_IO.match(s)})
    out += ("\nFile I/O calls are %.0f%% of the samples above. Top 30 of the rest, as shares of the rest:\n\n"
            % (100.0 * files_total / total))
    out += table(["%", "symbol"], [["%.1f" % (100.0 * n / max(1, total - files_total)), s[:110]]
                                   for s, n in rest.most_common(30)])
    for phase, counter in sorted(by_phase.items()):
        subtotal = sum(counter.values()) or 1
        out += "\nTop 12, %s:\n\n" % phase
        out += table(["%", "symbol"], [["%.1f" % (100.0 * n / subtotal), s[:110]]
                                       for s, n in counter.most_common(12)])
    out += "\nSamples inside each function's subtree (share of all CPU samples; of which allocation):\n\n"
    out += table(["function", "%", "allocation % of it"],
                 [[t, "%.1f" % (100.0 * inside[t] / total),
                   "%.1f" % (100.0 * alloc[t] / inside[t])] for t, _ in SUBTREES if inside[t]])
    return out


def main():
    results = sys.argv[1]
    machine = json.loads(read(os.path.join(results, "machine.json")))
    out = "# Raw profile results\n\n```json\n%s\n```\n\n%s\n" % (
        json.dumps(machine, indent=2), read(os.path.join(results, "blit_bench.txt")))
    for arm_dir in sorted(glob.glob(os.path.join(results, "*", ""))):
        if os.path.exists(os.path.join(arm_dir, "meta.json")):
            out += report(arm_dir) + "\n"
    with open(os.path.join(results, "summary.md"), "w") as f:
        f.write(out)
    print(out)


if __name__ == "__main__":
    main()
