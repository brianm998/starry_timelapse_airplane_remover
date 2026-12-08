"""scripts/ci/check_pbxproj_ids.py and its t0-xcodeproj suite (task #2063)."""

import importlib.util
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location("check_pbxproj_ids", ROOT / "scripts/ci/check_pbxproj_ids.py")
assert _spec and _spec.loader
checker = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checker)

A = "A7F1415A2B1C000100000001"
B = "A8F1415A2B1C000100000001"
G = "A9F1415A2B1C000100000001"

GOOD = f"""// !$*UTF8*$!
{{
\tobjects = {{
\t\t{A} /* One.swift */ = {{isa = PBXFileReference; path = One.swift; }};
\t\t{B} /* One.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {A} /* One.swift */; }};
\t\t{G} /* Group */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{A} /* One.swift */,
\t\t\t);
\t\t}};
\t}};
}}
"""


def test_clean_project_passes() -> None:
    assert checker.check_text(GOOD) == []


def test_duplicate_id_names_both_entries_and_lines() -> None:
    bad = GOOD.replace(f"\t\t{B} /* One.swift in Sources */", f"\t\t{A} /* Two.swift */")
    (msg,) = checker.check_text(bad)
    assert A in msg and "'One.swift' (line 4)" in msg and "'Two.swift' (line 5)" in msg


def test_dangling_file_ref_fails() -> None:
    bad = GOOD.replace(f"fileRef = {A}", "fileRef = AAAAAAAAAAAAAAAAAAAAAAAA")
    (msg,) = checker.check_text(bad)
    assert "AAAAAAAAAAAAAAAAAAAAAAAA" in msg and "no definition" in msg


def test_dangling_child_fails() -> None:
    bad = GOOD.replace(f"\t\t\t\t{A} /* One.swift */,", "\t\t\t\tBBBBBBBBBBBBBBBBBBBBBBBB /* x */,")
    (msg,) = checker.check_text(bad)
    assert "children" in msg


def test_other_ids_are_not_checked() -> None:
    other = GOOD.replace("isa = PBXGroup;", "isa = PBXGroup;\n\t\t\tremoteGlobalIDString = CCCCCCCCCCCCCCCCCCCCCCCC;")
    assert checker.check_text(other) == []


def test_develop_project_files_pass() -> None:
    assert checker.main([]) == 0


def test_xcodeproj_changes_select_the_suite() -> None:
    cfg = tomllib.loads((ROOT / ".mason/mason.toml").read_text())
    assert "t0-xcodeproj" in cfg["impact"]["gui/star.xcodeproj/**"]
    assert "t0-xcodeproj" in cfg["impact"]["cli/star.xcodeproj/**"]
    assert "t0-xcodeproj" in cfg["step"]["test"]["suites"]
    assert cfg["suite"]["t0-xcodeproj"].get("remote") is not False
    assert cfg["suite"]["t0-xcodeproj"]["level"] == "t0"
