"""Swift suites needing the gitignored artifacts link them themselves (task #1544, decision 1534)."""

import re
import tomllib
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
ARTIFACT_PACKAGES = {"StarCpp", "StarDecisionTrees"}
LOCAL_DEP = re.compile(r'\.package\(\s*(?:name:\s*"[^"]+",\s*)?path:\s*"([^"]+)"')
LINK = "bash .mason/scripts/link-artifacts.sh; "


def _suites() -> dict[str, dict[str, Any]]:
    return tomllib.loads((ROOT / ".mason/mason.toml").read_text())["suite"]


def _needs_artifacts(package: Path) -> bool:
    if package.name in ARTIFACT_PACKAGES:
        return True
    manifest = package / "Package.swift"
    code = "\n".join(line for line in manifest.read_text().splitlines() if not line.lstrip().startswith("//"))
    return any(_needs_artifacts((package / dep).resolve()) for dep in LOCAL_DEP.findall(code))


def _needy() -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    for name, s in _suites().items():
        cmd = s["command"]
        if "xcodebuild" in cmd or "gui-tests.sh" in cmd:
            continue
        if any(_needs_artifacts(ROOT / p) for p in re.findall(r"--package-path (\S+)", cmd)):
            out[name] = s
    return out


def test_artifact_suites_are_found() -> None:
    assert len(_needy()) >= 16


def test_every_artifact_suite_links_first() -> None:
    bad = [n for n, s in _needy().items() if not s["command"].startswith(LINK)]
    assert bad == []


def test_narrow_commands_link_first() -> None:
    bad = [n for n, s in _needy().items() if "narrow_command" in s and not s["narrow_command"].startswith(LINK)]
    assert bad == []
    for n in ("test-StarCpp", "test-StarCore", "test-daemon", "test-cli"):
        assert n in _needy() and "narrow_command" in _needy()[n]
