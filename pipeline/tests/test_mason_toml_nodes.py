"""Suites that need artifacts or tools only this Mac has stay off MASON nodes (task #1175)."""

import re
import tomllib
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
# Gitignored artifacts link-artifacts.sh takes from the main checkout: a package needs them if it is,
# or depends on, one of these.
ARTIFACT_PACKAGES = {"StarCpp", "StarDecisionTrees"}
# Run on a GitHub macOS runner, which builds or restores those artifacts itself.
ON_GITHUB = {"build-StarCore", "test-StarCore"}
# Run on a MASON node that has /Volumes/rp/git/star-artifacts (an arm64 OpenCV, StarDecisionTrees and
# ffmpeg built there; docs/decisions/1129, "Suites on a node"), or on GitHub. Each was run in a node-like
# slot on marmot (2026-12-05; decision_tree_generator and horizon_test_bench, which seed SwiftPM from the
# artifacts directory there, on 2026-12-06). test-StarCpp stays local (a GPU-pyramid test differs on Apple
# silicon). test-gui and build-gui build their own Debug StarDecisionTrees and signs ad hoc where it has no identity.
ON_A_NODE = {
    "build-StarCpp", "build-cli", "build-daemon", "build-trail_tools",
    "test-cli", "test-daemon", "test-trail_tools",
    "build-decision_tree_generator", "test-decision_tree_generator",
    "build-horizon_test_bench", "test-horizon_test_bench",
    "test-gui", "build-gui",
}  # fmt: skip
# Need no artifacts, only uv: on a node whose job PATH has it (`needs = ["uv"]`), or on GitHub, where
# mason-run.yml installs it.
WITH_UV = {"t0-pipeline-static", "test-pipeline"}
# Need no artifacts, no network and only swift or python3: on any node, or on GitHub. Each passed on marmot
# from a copy of develop (2026-12-06; docs/decisions/1129, "Suites with no artifacts").
PLAIN = {
    "t0-i18n", "t0-xcodeproj", "t0-gherkin-generated", "t0-horizon-corpus-tools",
    "build-logging", "test-logging", "build-monitor", "test-monitor",
}  # fmt: skip
# Gradle suites that pick their JDK 21 with .mason/scripts/desktop-java-home.sh (Android Studio's on this Mac, the
# node job's JAVA_HOME on a node): on a node whose job has JAVA_HOME (`needs`).
DESKTOP = {"build-desktop", "test-desktop", "t0-proto-sync"}
GUI_ON_MACOS_26 = {"build-gui", "test-gui"}
PLACEABLE = ON_GITHUB | ON_A_NODE | WITH_UV | PLAIN | DESKTOP
LOCAL_DEP = re.compile(r'\.package\(\s*(?:name:\s*"[^"]+",\s*)?path:\s*"([^"]+)"')


def _suites() -> dict[str, dict[str, Any]]:
    return tomllib.loads((ROOT / ".mason/mason.toml").read_text())["suite"]


def _needs_artifacts(package: Path) -> bool:
    if package.name in ARTIFACT_PACKAGES:
        return True
    manifest = package / "Package.swift"
    code = "\n".join(line for line in manifest.read_text().splitlines() if not line.lstrip().startswith("//"))
    return any(_needs_artifacts((package / dep).resolve()) for dep in LOCAL_DEP.findall(code))


def _reason(command: str) -> str | None:
    if "JAVA_HOME=" in command:
        return "Android Studio's JAVA_HOME"
    # gui-tests.sh and build-gui.sh run xcodebuild
    if "xcodebuild" in command or "gui-tests.sh" in command or "build-gui.sh" in command:
        return "the signing identity"
    for package in re.findall(r"--package-path (\S+)", command):
        if _needs_artifacts(ROOT / package):
            return "linked OpenCV/StarDecisionTrees"
    return None


def _local_only() -> dict[str, str]:
    return {name: why for name, s in _suites().items() if (why := _reason(s["command"]))}


def test_the_expected_suites_are_found() -> None:
    assert set(_local_only()) == {
        "t0-proto-sync", "build-desktop", "test-desktop", "build-gui", "test-gui",
        "build-StarCpp", "build-StarCore", "build-cli", "build-daemon", "build-trail_tools",
        "build-decision_tree_generator", "test-StarCpp", "test-StarCpp-qos", "test-StarCpp-wgpu",
        "test-StarCore", "test-daemon", "test-cli", "test-trail_tools", "test-decision_tree_generator",
        "build-horizon_test_bench", "test-horizon_test_bench",
    }  # fmt: skip


def test_suites_needing_this_mac_are_not_remote() -> None:
    suites = _suites()
    placeable = {
        n: why
        for n, why in _local_only().items()
        if suites[n].get("remote") is not False and n not in PLACEABLE
    }
    assert not placeable, f"add `remote = false` to these suites (what a node lacks): {placeable}"


def test_the_github_suites_name_a_macos_runner() -> None:
    """mason-run.yml sets up their artifacts on macOS only (decision 1129, amended)."""
    suites = _suites()
    assert {n for n, s in suites.items() if s.get("remote") is not False} == PLACEABLE
    assert all(suites[n]["runs_on"].startswith("macos-") for n in ON_GITHUB)
    # The gui suites run on a node, but on GitHub they need macos-26: Xcode 26.3's actool crashes on macos-15.
    assert all(suites[n]["runs_on"] == "macos-26" for n in GUI_ON_MACOS_26)
    assert not any("runs_on" in suites[n] for n in (ON_A_NODE - GUI_ON_MACOS_26) | PLAIN | DESKTOP)


def test_the_plain_suites_fetch_nothing() -> None:
    """A node's job has no SwiftPM cache and https may be refused: a suite placed without seeding
    builds a package with no remote dependency."""
    suites = _suites()
    for name in PLAIN:
        for package in re.findall(r"--package-path (\S+)", suites[name]["command"]):
            manifest = (ROOT / package / "Package.swift").read_text()
            assert ".package(url:" not in manifest, f"{name}: {package} has a remote dependency"


def test_the_desktop_suites_pick_their_jdk_and_need_one() -> None:
    """Android Studio's JDK is 21 here and 25 on the second Mac, so a node-capable gradle suite must not name
    it: it asks the helper, and a node is sent it only if its jobs have JAVA_HOME (decision 1129)."""
    suites = _suites()
    helper = ROOT / ".mason/scripts/desktop-java-home.sh"
    assert helper.is_file() and helper.stat().st_mode & 0o111
    for name in DESKTOP:
        s = suites[name]
        for key in ("command", "narrow_command"):
            if key in s:
                assert ".mason/scripts/desktop-java-home.sh" in s[key], f"{name}.{key}"
                assert "Android Studio" not in s[key], f"{name}.{key}"
        assert "env:JAVA_HOME" in s["needs"], name


def test_suites_running_uv_need_it() -> None:
    """A node may lack uv (exit 127, task #1165): a suite that calls it and may leave this Mac says
    `needs = ["uv"]`, so only a node that has it is sent the suite (decision 1129, 2026-12-06)."""
    missing = [
        n
        for n, s in _suites().items()
        if re.search(r"\buv\b", s["command"]) and s.get("remote") is not False and "uv" not in s.get("needs", [])
    ]
    assert not missing, f'add `needs = ["uv"]` (or `remote = false`) to these suites: {missing}'


def test_the_github_runner_installs_uv_when_a_command_uses_it() -> None:
    """GitHub's macOS image need not have uv; mason-run.yml installs it for a command that calls it."""
    workflow = (ROOT / ".github/workflows/mason-run.yml").read_text()
    assert "brew install uv" in workflow
