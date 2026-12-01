#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Summarise line coverage for star's five targets (scripts/ci/coverage.sh; docs/test-coverage.md).

It only reads reports; it runs no build and no test.

    coverage_report.py convert --target NAME --root REPO --out DIR (--lcov FILE | --jacoco FILE) [--commit C]
    coverage_report.py summary --root REPO --out DIR

`convert` keeps the target's own sources and writes DIR/NAME.lcov and DIR/NAME.json. `summary` writes
DIR/summary.md from whichever NAME.json files are in DIR. Python 3.9, standard library only.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

# target -> (source directory, extension, suffix of generated files to leave out)
TARGETS = {
    "starcore": ("StarCore/Sources/", ".swift", None),
    "cli": ("cli/Sources/", ".swift", None),
    "daemon": ("daemon/Sources/", ".swift", ".pb.swift"),
    "gui": ("gui/star/", ".swift", None),
    "desktop": ("star-desktop/src/main/kotlin/", ".kt", None),
}
WORST = 25


class CoverageError(Exception):
    pass


def is_own(target, rel):
    prefix, extension, generated = TARGETS[target]
    return rel.startswith(prefix) and rel.endswith(extension) and not (generated and rel.endswith(generated))


def own_sources(target, root):
    """Every source file of the target in the checkout, repo-relative."""
    found = []
    for directory, _, names in os.walk(os.path.join(root, TARGETS[target][0])):
        for name in names:
            rel = os.path.relpath(os.path.join(directory, name), root).replace(os.sep, "/")
            if is_own(target, rel):
                found.append(rel)
    return sorted(found)


def add_line(files, rel, line, covered):
    lines = files.setdefault(rel, {})
    lines[line] = lines.get(line, False) or covered


def read_lcov(target, root, path):
    """{repo-relative file: {line: covered}} for the target's own files. Repeated records are merged."""
    real_root = os.path.realpath(root)
    files = {}
    current = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            text = raw.strip()
            if text.startswith("SF:"):
                source = os.path.realpath(os.path.join(real_root, text[3:]))
                rel = os.path.relpath(source, real_root).replace(os.sep, "/")
                current = rel if is_own(target, rel) else None
            elif text == "end_of_record":
                current = None
            elif current and text.startswith("DA:"):
                fields = text[3:].split(",")
                add_line(files, current, int(fields[0]), int(fields[1]) > 0)
    return files


def kotlin_sources_by_package(target, root):
    """{(package path, file name): repo-relative file}. A Kotlin file's directory need not match its package."""
    found = {}
    for rel in own_sources(target, root):
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as f:
            match = re.search(r"^\s*package\s+([\w.`]+)", f.read(), re.MULTILINE)
        package = match.group(1).replace("`", "").replace(".", "/") if match else ""
        found[(package, os.path.basename(rel))] = rel
    return found


def read_jacoco(target, root, path):
    sources = kotlin_sources_by_package(target, root)
    files = {}
    for package in ET.parse(path).getroot().iter("package"):
        for source in package.findall("sourcefile"):
            rel = sources.get((package.get("name", ""), source.get("name", "")))
            if rel is None:
                continue
            for line in source.findall("line"):
                add_line(files, rel, int(line.get("nr", "0")), int(line.get("ci", "0")) > 0)
    return files


def percent(covered, lines):
    return round(100.0 * covered / lines, 1) if lines else 0.0


def report(target, root, files, commit):
    rows = []
    for rel in sorted(files):
        lines = len(files[rel])
        covered = sum(files[rel].values())
        if lines:
            rows.append({"path": rel, "lines": lines, "covered": covered, "percent": percent(covered, lines)})
    lines = sum(r["lines"] for r in rows)
    covered = sum(r["covered"] for r in rows)
    if not rows:
        raise CoverageError(f"{target}: no source file under {TARGETS[target][0]} is in the report")
    if not covered:
        raise CoverageError(f"{target}: {lines} lines in the report and none covered; the profile did not load")
    measured = {r["path"] for r in rows}
    return {
        "target": target,
        "commit": commit,
        "totals": {"files": len(rows), "lines": lines, "covered": covered, "percent": percent(covered, lines)},
        "files": rows,
        "unmeasured": [s for s in own_sources(target, root) if s not in measured],
    }


def convert(args):
    json_path = os.path.join(args.out, f"{args.target}.json")
    lcov_path = os.path.join(args.out, f"{args.target}.lcov")
    # Old numbers go first, so a failure leaves none behind. The input may not be either output.
    for stale in (json_path, lcov_path):
        if os.path.exists(stale):
            os.remove(stale)
    if args.lcov:
        files = read_lcov(args.target, args.root, args.lcov)
    else:
        files = read_jacoco(args.target, args.root, args.jacoco)
    result = report(args.target, args.root, files, args.commit)
    os.makedirs(args.out, exist_ok=True)
    with open(lcov_path, "w", encoding="utf-8") as f:
        for row in result["files"]:
            f.write(f"SF:{row['path']}\n")
            for line, covered in sorted(files[row["path"]].items()):
                f.write(f"DA:{line},{int(covered)}\n")
            f.write(f"LF:{row['lines']}\nLH:{row['covered']}\nend_of_record\n")
    with open(json_path, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=2)
        f.write("\n")
    totals = result["totals"]
    print(f"coverage: {args.target}: {totals['covered']}/{totals['lines']} lines ({totals['percent']}%)")


def summary(args):
    results = {}
    for target in TARGETS:
        path = os.path.join(args.out, f"{target}.json")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                results[target] = json.load(f)
    out = ["# Coverage summary", "", "Line coverage of each target's own sources.", ""]
    out += ["| Target | Commit | Files | Lines | Covered | Percent |", "|---|---|---:|---:|---:|---:|"]
    for target in TARGETS:
        if target not in results:
            out.append(f"| {target} | no result | | | | |")
            continue
        t = results[target]["totals"]
        out.append(
            f"| {target} | {results[target]['commit']} | {t['files']} | {t['lines']} | {t['covered']} "
            f"| {t['percent']}% |"
        )
    for target, result in results.items():
        out += ["", f"## {target}: most uncovered lines", ""]
        out += ["| File | Uncovered | Lines | Percent |", "|---|---:|---:|---:|"]
        worst = sorted(result["files"], key=lambda r: (r["covered"] - r["lines"], r["path"]))
        for row in worst[:WORST]:
            if row["lines"] > row["covered"]:
                out.append(
                    f"| {row['path']} | {row['lines'] - row['covered']} | {row['lines']} | {row['percent']}% |"
                )
        if result["unmeasured"]:
            out += ["", f"### {target}: source files with no coverage entry", ""]
            out += ["No executable lines, or not compiled into this platform's test binary.", ""]
            out += [f"- {path}" for path in result["unmeasured"]]
    os.makedirs(args.out, exist_ok=True)
    with open(os.path.join(args.out, "summary.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("convert", "summary"):
        sub = commands.add_parser(name)
        sub.add_argument("--root", required=True)
        sub.add_argument("--out", required=True)
        if name == "convert":
            sub.add_argument("--target", required=True, choices=sorted(TARGETS))
            sub.add_argument("--commit", default="unknown")
            source = sub.add_mutually_exclusive_group(required=True)
            source.add_argument("--lcov")
            source.add_argument("--jacoco")
    args = parser.parse_args(argv)
    try:
        (convert if args.command == "convert" else summary)(args)
    except (CoverageError, OSError, ET.ParseError, ValueError) as error:
        print(f"coverage: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
