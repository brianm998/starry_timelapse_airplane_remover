#!/usr/bin/env python3
"""Fail when a build log holds a compiler warning in star's own code that is not allow-listed.

    check_warnings.py [--repo-root DIR] [--allow FILE] [--must-compile X]... LOG...

Reads the logs of builds CI already runs (SwiftPM, xcodebuild, MSVC, Gradle/Kotlin, javac). Only a
warning that names a file and a line inside the repository counts; dependencies, build folders and
vendored code are left out. Exit 1 lists each distinct warning.

A build that compiled nothing prints no warnings, so --must-compile requires a log to show that X
was compiled: a SwiftPM or Xcode target name, or a Gradle task (written `:compileKotlin`) that ran
rather than being UP-TO-DATE or FROM-CACHE. swiftbuild (the `swift build` default from Swift 6.4) names
what it compiles only under --verbose: as `Emitting module for X`, or in a release (whole-module) build as
`Compile X (arch)`. See docs/decisions/3533-ci-warning-gate.md.

The allow list has one entry per line, `path | message substring | reason`; `#` starts a comment line.
A path ending in `/` covers every file below that directory.
"""
import argparse
import os
import re
import sys
from urllib.parse import unquote

# Path components of build output and fetched dependencies.
SKIPPED_PARTS = {".build", "build", "DerivedData", "checkouts", ".gradle", ".swiftpm"}
# Vendored or fetched source trees, relative to the repository root.
VENDORED = (
    "opencv/",
    "wgpu/",
    "external_binaries/",
    "StarCpp/Sources/kht/",
    "StarCore/Sources/StarCoreSQLite/",
)
DEFAULT_ALLOW = os.path.join(os.path.dirname(os.path.abspath(__file__)), "warnings-allow.txt")

TIMESTAMP = re.compile(r"^\ufeff?(?:\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z )?")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
# swiftc, clang, gcc, javac: path:line[:column]: warning: message
COLON = re.compile(r"^(?P<path>(?:[A-Za-z]:)?[^:]+):(?P<line>\d+)(?::\d+)?:\s+warning:\s+(?P<msg>.*)$")
# MSVC and clang-cl: path(line[,column]): warning C1234: message
PARENS = re.compile(r"^(?:\d+>)?\s*(?P<path>[^()]*(?:\([^()\d][^()]*\)[^()]*)*)\((?P<line>\d+)(?:,\d+)?\)\s*:\s*warning\b:?\s*(?P<msg>.*)$")
# Kotlin, in Gradle output: w: file:///path:line:column message
KOTLIN = re.compile(r"^w: (?P<path>(?:file:/+)?(?:[A-Za-z]:)?[^:]+):(?P<line>\d+):\d+:?\s+(?P<msg>.*)$")


def normalize(path):
    """A log's path as a plain forward-slash path."""
    path = path.strip().strip('"')
    if path.startswith("file:"):
        path = "/" + unquote(path[len("file:"):]).lstrip("/")
    path = path.replace("\\", "/")
    # /D:/a/... (a file URI) is D:/a/...
    if re.match(r"^/[A-Za-z]:/", path):
        path = path[1:]
    return path


def repo_relative(path, root):
    """`path` relative to `root`, or None when it is not one of star's own files."""
    path = normalize(path)
    root = normalize(root).rstrip("/")
    windows = bool(re.match(r"^[A-Za-z]:", root))
    absolute = path.startswith("/") or bool(re.match(r"^[A-Za-z]:", path))
    if absolute:
        head, tail = path[: len(root) + 1], path[len(root) + 1:]
        same = head.lower() == (root + "/").lower() if windows else head == root + "/"
        if not same:
            return None
        path = tail
    elif not os.path.isfile(os.path.join(root, path)):
        return None
    parts = []
    for part in path.split("/"):
        if part == "..":
            if not parts:
                return None
            parts.pop()
        elif part not in ("", "."):
            parts.append(part)
    if SKIPPED_PARTS.intersection(parts[:-1]):
        return None
    relative = "/".join(parts)
    if relative.startswith(VENDORED):
        return None
    return relative


def read_log(path):
    with open(path, "rb") as f:
        data = f.read()
    # Windows PowerShell writes UTF-16 with a byte order mark.
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return data.decode("utf-16", errors="replace")
    return data.decode("utf-8-sig", errors="replace")


def clean_lines(text):
    for line in text.splitlines():
        yield ANSI.sub("", TIMESTAMP.sub("", line, count=1)).rstrip()


def warnings_in(lines, root):
    """(relative path, line number, message) of each warning in star's own files."""
    for line in lines:
        match = KOTLIN.match(line) or COLON.match(line) or PARENS.match(line)
        if not match:
            continue
        relative = repo_relative(match.group("path"), root)
        if relative:
            yield relative, int(match.group("line")), match.group("msg").strip()


def compiled(name, lines):
    """Whether the log shows that `name` (a target, or a Gradle `:task`) was compiled."""
    if name.startswith(":"):
        task = re.compile(r"^> Task " + re.escape(name) + r"(?P<state>(?: [A-Z-]+)*)$")
        return any((m := task.match(line)) and not m.group("state") for line in lines)
    quoted = re.escape(name)
    swiftpm = re.compile(r"(?:^|\] )(?:Compiling|Emitting module(?: for)?) " + quoted + r"(?: |$)")
    whole_module = re.compile(r"^Compile " + quoted + r" \(\w+\)$")
    xcode = re.compile(r"^(?:SwiftCompile|CompileSwift|SwiftDriver|CompileC)\b.*\(in target '"
                       + quoted + r"' from project")
    return any(swiftpm.search(line) or whole_module.match(line) or xcode.match(line) for line in lines)


def read_allow(path):
    entries = []
    with open(path, encoding="utf-8") as f:
        for number, line in enumerate(f, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            fields = [field.strip() for field in line.split("|", 2)]
            if len(fields) != 3 or not all(fields):
                sys.exit(f"{path}:{number}: expected `path | message substring | reason`")
            entries.append((fields[0], fields[1]))
    return entries


def allowed(warning, entries):
    path, _, message = warning
    return any((path.startswith(entry_path) if entry_path.endswith("/") else path == entry_path) and part in message
               for entry_path, part in entries)


def escape(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--repo-root", default=os.environ.get("GITHUB_WORKSPACE") or os.getcwd())
    parser.add_argument("--allow", default=DEFAULT_ALLOW)
    parser.add_argument("--must-compile", action="append", default=[], metavar="TARGET")
    parser.add_argument("logs", nargs="+")
    args = parser.parse_args(argv)

    entries = read_allow(args.allow)
    problems = []
    lines = []
    for log in args.logs:
        try:
            text = read_log(log)
        except OSError as error:
            problems.append(f"cannot read {log}: {error.strerror}")
            continue
        if not text.strip():
            problems.append(f"{log} is empty")
        lines.extend(clean_lines(text))

    for name in args.must_compile:
        if not compiled(name, lines):
            problems.append(f"no log shows that {name} was compiled, so its warnings are unknown")

    # Swift repeats a warning for each batch that sees the file.
    found = sorted(set(warnings_in(lines, args.repo_root)))
    new = [warning for warning in found if not allowed(warning, entries)]

    for path, number, message in new:
        print(f"::error file={path},line={number}::{escape(message)}")
    for problem in problems:
        print(f"::error::{escape(problem)}")
    if new:
        print(f"\n{len(new)} new compiler warning(s) in star's code. Fix them:")
        for path, number, message in new:
            print(f"  {path}:{number}: {message}")
    print(f"check_warnings: {len(new)} new, {len(found) - len(new)} allow-listed, in {len(args.logs)} log(s)")
    return 1 if new or problems else 0


if __name__ == "__main__":
    sys.exit(main())
