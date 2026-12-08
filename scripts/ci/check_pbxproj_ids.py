#!/usr/bin/env python3
"""Fail on duplicate or dangling object IDs in star's Xcode project files (task #2063).

An agent that hand-writes pbxproj entries with sequential IDs can reuse an ID that already belongs to another
file (#1744), which Xcode accepts silently and then looks in the wrong folder. Stdlib only.

Checks, per project file:
  * no 24-hex object ID is defined twice (`ID /* name */ = {` at object level);
  * every ID named by `fileRef`, `productRef`, or an entry of `children`, `files`, `buildPhases`, `targets`
    has a definition. Other 24-hex strings (cross-project remoteGlobalIDString, TargetAttributes) are not checked.
"""

import re
import sys
from pathlib import Path

PROJECTS = ["gui/star.xcodeproj/project.pbxproj", "cli/star.xcodeproj/project.pbxproj"]
HEX = r"[0-9A-Fa-f]{24}"
DEFINITION = re.compile(rf"^\t\t({HEX})(?: /\* (.*?) \*/)? = \{{")
SCALAR_REF = re.compile(rf"\b(?:fileRef|productRef) = ({HEX})")
LIST_START = re.compile(r"^\s*(children|files|buildPhases|targets) = \(\s*$")
LIST_ITEM = re.compile(rf"^\s*({HEX})\b")


def check_text(text: str, label: str = "project.pbxproj") -> list[str]:
    defined: dict[str, tuple[str, int]] = {}
    problems: list[str] = []
    refs: list[tuple[str, str, int]] = []
    in_list = None
    in_objects = False
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith("\tobjects = {"):
            in_objects = True
        elif line == "\t};" and in_objects:
            in_objects = False
        if not in_objects:
            continue
        m = DEFINITION.match(line)
        if m:
            oid, name = m.group(1), m.group(2) or "(unnamed)"
            if oid in defined:
                first_name, first_line = defined[oid]
                problems.append(
                    f"{label}: duplicate ID {oid}: '{first_name}' (line {first_line}) and '{name}' (line {n})"
                )
            else:
                defined[oid] = (name, n)
        if in_list:
            if line.strip() == ");":
                in_list = None
            else:
                item = LIST_ITEM.match(line)
                if item:
                    refs.append((item.group(1), in_list, n))
            continue
        ls = LIST_START.match(line)
        if ls:
            in_list = ls.group(1)
            continue
        for sm in SCALAR_REF.finditer(line):
            refs.append((sm.group(1), "reference", n))
    for oid, kind, n in refs:
        if oid not in defined:
            problems.append(f"{label}: line {n}: {kind} names ID {oid}, which has no definition")
    return problems


def main(argv: list[str]) -> int:
    root = Path(__file__).resolve().parents[2]
    paths = argv or PROJECTS
    problems: list[str] = []
    for p in paths:
        path = Path(p) if Path(p).is_absolute() else root / p
        problems += check_text(path.read_text(encoding="utf-8"), p)
    for p in problems:
        print(p)
    if problems:
        return 1
    print("T0-XCODEPROJ-OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
