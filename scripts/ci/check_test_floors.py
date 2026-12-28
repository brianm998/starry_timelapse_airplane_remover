#!/usr/bin/env python3
"""Prints each minimum test count beside what really ran, and marks a stale floor.

    scripts/ci/check_test_floors.py [--mason-db PATH] [--log FILE]... [--count NAME=N]...

Floors: every `min_tests` in .mason/mason.toml (named by its suite) and the floors of
.github/workflows/pr-gate.yml (named `pr-gate:<label>`). A floor is STALE when it is above the count,
or more than 5% under it. Counts, each overriding the one before:

  --mason-db  MASON's store.db, read only: the median executed count of a suite's last 10 green
              runs. They include task branches, which may add tests, and runs narrowed to some
              classes, which record fewer; the median passes over both.
  --log       a pr-gate job log: its `<label>: N tests executed` and `desktop: N tests` lines, which
              are the numbers its floors are compared with. Both desktop jobs: the smaller wins.
  --count     one count by hand, e.g. --count test-cli=104

Count what ran, never a static count of test functions (#1171). Exits 1 when a floor is stale.
"""
import argparse
import os
import re
import sqlite3
import statistics
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOLERANCE = 0.05


def mason_floors(text):
    floors, suite = {}, None
    for line in text.splitlines():
        table = re.match(r"\[(.*)\]\s*$", line)
        if table:
            suite = table[1][len("suite."):] if table[1].startswith("suite.") else None
        found = re.match(r"min_tests\s*=\s*(\d+)", line)
        if suite and found:
            floors[suite] = int(found[1])
    return floors


def pr_gate_floors(text):
    floors = {f"pr-gate:{label}": int(n) for n, label in
              re.findall(r'prove-tests-ran\.sh \S+ (\d+) \d+ "([^"]+)"', text)}
    desktop = re.search(r'\[ "\$n" -ge (\d+) \]', text)
    if desktop:
        floors["pr-gate:desktop"] = int(desktop[1])
    return floors


def log_counts(text):
    counts = {}
    for label, n in re.findall(r"((?:Linux|macOS) [\w-]+): (\d+) tests executed", text):
        counts[f"pr-gate:{label}"] = int(n)
    for n in re.findall(r"\bdesktop: (\d+) tests", text):
        counts["pr-gate:desktop"] = int(n)
    return counts


def db_counts(path, project="star"):
    db = sqlite3.connect(f"file:{os.path.abspath(path)}?mode=ro", uri=True)
    try:
        rows = db.execute(
            "select suite, executed from suite_green where project = ? order by at_ms desc", (project,))
        recent = {}
        for suite, executed in rows:
            recent.setdefault(suite, []).append(executed)
    finally:
        db.close()
    return {suite: statistics.median_low(n[:10]) for suite, n in recent.items()}


def is_stale(floor, count):
    return floor > count or count - floor > count * TOLERANCE


def report(floors, counts):
    """The table's lines, and the names of the stale floors."""
    width = max(map(len, floors), default=0)
    lines, stale = [f"{'suite':<{width}}  floor  count"], []
    for name, floor in floors.items():
        count = counts.get(name)
        if count is None:
            lines.append(f"{name:<{width}}  {floor:>5}      -  no count")
            continue
        mark = ""
        if is_stale(floor, count):
            stale.append(name)
            mark = "  STALE"
        lines.append(f"{name:<{width}}  {floor:>5}  {count:>5}{mark}")
    return lines, stale


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--mason-db")
    parser.add_argument("--log", action="append", default=[])
    parser.add_argument("--count", action="append", default=[])
    args = parser.parse_args(argv)

    floors = mason_floors((args.root / ".mason/mason.toml").read_text())
    floors.update(pr_gate_floors((args.root / ".github/workflows/pr-gate.yml").read_text()))

    counts = db_counts(args.mason_db) if args.mason_db else {}
    logged = {}
    for log in args.log:
        for name, n in log_counts(Path(log).read_text(errors="replace")).items():
            logged[name] = min(n, logged.get(name, n))
    counts.update(logged)
    for given in args.count:
        name, _, n = given.rpartition("=")
        if name not in floors or not n.isdigit():
            parser.error(f"--count {given}: want NAME=N, with NAME one of: {', '.join(floors)}")
        counts[name] = int(n)

    lines, stale = report(floors, counts)
    print("\n".join(lines))
    if stale:
        print(f"{len(stale)} stale floor(s): {', '.join(stale)}")
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main())
