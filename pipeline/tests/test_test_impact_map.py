"""scripts/ci/test_impact_map.py: the per-test coverage maps (task #1521, docs/test-impact-map.md).

No build, test or coverage tool of star's runs here: each suite's coverage is made up.
"""

from __future__ import annotations

import importlib.util
import json
import re
import sys
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci" / "test_impact_map.py"


def load() -> Any:
    spec = importlib.util.spec_from_file_location("test_impact_map", SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# suite -> (a source file of its own target, the classes that run it)
SAMPLES = {
    "starcore": ("StarCore/Sources/StarCore/Config.swift", ["ConfigTests", "MergeTests"]),
    "cli": ("cli/Sources/star/StarCli.swift", ["FlagTests", "LoadTests"]),
    "daemon": ("daemon/Sources/stard/Mapping.swift", ["MappingTests", "SessionTests"]),
    "gui": ("gui/star/ViewModel.swift", ["ViewModelTests", "ArtTests"]),
    "desktop": (
        "star-desktop/src/main/kotlin/com/star/desktop/ui/App.kt",
        ["com.star.desktop.ui.AppTest", "com.star.desktop.ui.OtherTest"],
    ),
}


def write(root: Path, rel: str, text: str = "") -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


def record(source: str, lines: dict[int, int]) -> str:
    body = "".join(f"DA:{line},{hits}\n" for line, hits in sorted(lines.items()))
    return f"SF:{source}\n{body}end_of_record\n"


class Fake:
    """Stands in for one suite's build and test run. Everything after that is the script's own."""

    def __init__(self) -> None:
        self.broken_builds: set[str] = set()
        self.failing: set[str] = set()
        self.no_profile: set[str] = set()
        self.silent: set[str] = set()

    def install(self, tool: Any, monkeypatch: pytest.MonkeyPatch, root: Path) -> None:
        fake = self

        class FakeRunner(tool.Runner):
            def build(self) -> list[str]:
                if self.suite in fake.broken_builds:
                    raise tool.ImpactError("the build failed")
                return list(SAMPLES[self.suite][1])

            def run_class(self, name: str) -> bool:
                return name not in fake.failing

            def export_class(self, name: str) -> Any:
                if name in fake.no_profile:
                    return None
                source, classes = SAMPLES[self.suite]
                first = classes.index(name) == 0
                # Line 10 runs for both, 11 and 12 for the first only, 13 for nobody; 20 is after a gap.
                hit = 0 if name in fake.silent else 1
                lines = {10: hit, 11: hit if first else 0, 12: hit if first else 0, 13: 0, 20: 0}
                lcov = write(
                    root,
                    f"fake/{self.suite}/{name}.lcov",
                    record(str(root / source), lines)
                    + record(str(root / "StarCore/Tests/StarCoreTests/ATests.swift"), {1: 1})
                    + record(str(root / "daemon/Sources/StarDaemonMessages/star.pb.swift"), {1: 1})
                    + record("/usr/include/elsewhere.h", {1: 1}),
                )
                return tool.read_lcov(root, lcov)

        def abc(_repo: Path) -> str:
            return "abc123"

        def nothing(_repo: Path) -> None:
            return None

        def make(suite: str, repo: Path, out: Path, workers: int, timeout: int) -> Any:
            return FakeRunner(suite, repo, Path(out) / "raw" / suite, workers, timeout)

        monkeypatch.setattr(tool, "make_runner", make)
        monkeypatch.setattr(tool, "prepare", nothing)
        monkeypatch.setattr(tool, "commit_of", abc)


@pytest.fixture
def setup(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> tuple[Any, Fake, Path, Path]:
    tool = load()
    fake = Fake()
    fake.install(tool, monkeypatch, tmp_path)
    published = tmp_path / "published"
    monkeypatch.setenv("STAR_TEST_IMPACT_DIR", str(published))
    monkeypatch.setenv("STAR_USE_GPU_FOR_MERGE", "1")
    return tool, fake, tmp_path, published


def read(path: Path) -> Any:
    return json.loads(path.read_text())


def test_all_five_maps_answer_for_a_line_of_their_target(
    setup: tuple[Any, Fake, Path, Path], capsys: pytest.CaptureFixture[str]
) -> None:
    tool, _, root, _ = setup
    assert tool.main(["generate"], root=root) == 0
    out = root / ".build/test-impact"
    assert sorted(p.name for p in out.glob("*.json")) == [
        f"test-{n}.json" for n in ("StarCore", "cli", "daemon", "desktop", "gui")
    ]
    assert tool.os.environ["STAR_USE_GPU_FOR_MERGE"] == "0"
    for suite, (source, classes) in SAMPLES.items():
        found = read(out / f"{tool.NAMES[suite]}.json")
        assert (found["schema"], found["suite"], found["commit"]) == (1, tool.NAMES[suite], "abc123")
        assert set(found["seconds"]) == {"build", "run", "export"}
        assert found["incomplete"] == []
        # Only the repository's own sources: no test, generated or outside file.
        assert list(found["files"]) == [source]
        assert tool.lookup(found, source, 10) == classes
        assert tool.lookup(found, source, 12) == classes[:1]
        assert tool.lookup(found, source, 13) == []
        # Lines 14 to 19 are not instrumented: no range reaches over them.
        assert tool.lookup(found, source, 15) is None
        assert tool.lookup(found, source, 20) == []
        assert len(found["files"][source]) == 4
        capsys.readouterr()
        assert tool.main(["query", f"{source}:11"], root=root) == 0
        said = capsys.readouterr().out.splitlines()
        assert f"{tool.NAMES[suite]} @ abc123: {classes[0]}" in said
        assert sum("unknown" in line for line in said) == 4


def test_query_tells_unrun_from_unknown(
    setup: tuple[Any, Fake, Path, Path], capsys: pytest.CaptureFixture[str]
) -> None:
    tool, _, root, _ = setup
    assert tool.main(["generate", "cli"], root=root) == 0
    source = SAMPLES["cli"][0]
    capsys.readouterr()
    assert tool.main(["query", f"{root / source}:13"], root=root) == 0
    assert "instrumented, executed by no class" in capsys.readouterr().out
    assert tool.main(["query", f"{source}:14"], root=root) == 1
    assert "unknown" in capsys.readouterr().out
    assert tool.main(["query", "cli/Sources/star/Other.swift:10"], root=root) == 1
    assert tool.main(["query", "--map-dir", str(root / "empty"), f"{source}:10"], root=root) == 2


def test_failed_and_profileless_classes_are_incomplete(
    setup: tuple[Any, Fake, Path, Path], capsys: pytest.CaptureFixture[str]
) -> None:
    tool, fake, root, _ = setup
    source, classes = SAMPLES["daemon"]
    fake.failing = {classes[0]}
    assert tool.main(["generate", "daemon"], root=root) == 0
    found = read(root / ".build/test-impact/test-daemon.json")
    assert found["incomplete"] == [classes[0]]
    # What a failed class did run is still recorded.
    assert tool.lookup(found, source, 11) == classes[:1]
    capsys.readouterr()
    tool.main(["query", f"{source}:13"], root=root)
    assert f"test-daemon always select (incomplete): {classes[0]}" in capsys.readouterr().out

    fake.failing, fake.no_profile = set(), {classes[1]}
    assert tool.main(["generate", "daemon"], root=root) == 0
    assert read(root / ".build/test-impact/test-daemon.json")["incomplete"] == [classes[1]]


def test_a_suite_without_coverage_writes_no_map(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, fake, root, _ = setup
    out = root / ".build/test-impact"
    assert tool.main(["generate", "cli", "gui"], root=root) == 0
    fake.silent = set(SAMPLES["cli"][1])
    assert tool.main(["generate", "cli", "gui"], root=root) == 1
    # The earlier run's cli map does not stand in for this one's.
    assert not (out / "test-cli.json").exists()
    assert (out / "test-gui.json").exists()
    fake.silent, fake.no_profile = set(), set(SAMPLES["cli"][1])
    assert tool.main(["generate", "cli"], root=root) == 1
    assert not (out / "test-cli.json").exists()


def test_mostly_incomplete_is_a_failed_suite(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, fake, root, _ = setup
    fake.failing = set(SAMPLES["gui"][1])
    assert tool.main(["generate", "gui"], root=root) == 1
    assert not (root / ".build/test-impact/test-gui.json").exists()


def test_publish_replaces_only_with_successful_maps(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, fake, root, published = setup
    write(published, "test-cli.json", "old cli")
    write(published, "test-gui.json", "old gui")
    fake.broken_builds = {"cli"}
    assert tool.main(["generate", "cli", "gui", "--publish"], root=root) == 1
    assert (published / "test-cli.json").read_text() == "old cli"
    assert read(published / "test-gui.json")["commit"] == "abc123"
    assert sorted(p.name for p in published.iterdir()) == ["test-cli.json", "test-gui.json"]


def test_publish_is_refused_for_a_partial_run(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, _, root, published = setup
    assert tool.main(["generate", "gui", "--only", "ArtTests", "--publish"], root=root) == 64
    assert not published.exists()


def test_only_picks_classes_by_short_or_full_name(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, _, root, published = setup
    only = ["--only", "ArtTests", "--only", "AppTest"]
    assert tool.main(["generate", "gui", "desktop", *only], root=root) == 0
    out = root / ".build/test-impact"
    assert read(out / "test-gui.json")["classes"] == ["ArtTests"]
    assert read(out / "test-desktop.json")["classes"] == ["com.star.desktop.ui.AppTest"]
    assert tool.main(["generate", "cli", *only], root=root) == 1
    assert not published.exists()


def test_unknown_suite(setup: tuple[Any, Fake, Path, Path]) -> None:
    tool, _, root, _ = setup
    assert tool.main(["generate", "monitor"], root=root) == 64


def test_a_timed_out_command_is_killed_with_its_children() -> None:
    tool = load()
    code = "import subprocess, sys; subprocess.run([sys.executable, '-c', 'import time; time.sleep(60)'])"
    status, _ = tool.run([sys.executable, "-c", code], timeout=1, capture=True)
    # communicate() returns only once the grandchild, which holds the pipe, is gone too.
    assert status is None


def test_swift_class_runs_alone_with_its_own_profile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    tool = load()
    runner = tool.make_runner("daemon", ROOT, tmp_path, workers=2, timeout=7)
    runner.bundle = "Tests.xctest"
    calls: list[tuple[Any, dict[str, Any]]] = []
    banner = "\t Executed 2 tests, with 0 failures (0 unexpected) in 1.0 (1.0) seconds\n"
    answers = [(0, banner), (None, ""), (0, banner.replace("2 tests", "0 tests")), (1, banner)]

    def fake_run(cmd: list[Any], **kwargs: Any) -> tuple[Any, str]:
        calls.append((cmd, kwargs))
        return answers[len(calls) - 1]

    monkeypatch.setattr(tool, "run", fake_run)
    assert [runner.run_class(n) for n in ("A", "B", "C", "D")] == [True, False, False, False]
    command, options = calls[0]
    assert command == ["xcrun", "xctest", "-XCTest", "StarDaemonTests.A", "Tests.xctest"]
    assert options["env"]["LLVM_PROFILE_FILE"] == str(tmp_path / "raw/daemon/A/%m-%p.profraw")
    assert options["timeout"] == 7
    # No profile was written: no coverage, so the class is incomplete.
    assert runner.export_one("A") == ("A", None, False)


@pytest.mark.parametrize("kept_before", [False, True])
def test_listing_swift_classes_leaves_no_profile_in_the_package(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kept_before: bool
) -> None:
    tool = load()
    runner = tool.make_runner("cli", tmp_path, tmp_path / "out", workers=1, timeout=1)
    bin_dir = tmp_path / "bin"
    write(tmp_path, "bin/starPackageTests.xctest/Contents/MacOS/starPackageTests", "")
    stray = tmp_path / "cli/default.profraw"
    stray.parent.mkdir()
    if kept_before:
        stray.write_text("someone else's")

    def fake_run(cmd: list[Any], **_: Any) -> tuple[int, str]:
        if "list" in cmd:
            stray.write_text("listing's")
            return 0, "starTests.ATests/testA\nStarCoreTests.BTests/testB\n"
        return 0, f"{bin_dir}\n"

    monkeypatch.setattr(tool, "run", fake_run)
    assert runner.build() == ["ATests"]
    assert stray.exists() == kept_before


def test_gui_classes_are_those_the_suite_can_narrow_to(tmp_path: Path) -> None:
    tool = load()
    classes = tool.make_runner("gui", ROOT, tmp_path, workers=4, timeout=1).classes()
    assert {"IdRegistryTests", "NoHardCodedStringsTests"} <= set(classes)
    ui = "".join(p.read_text() for p in (ROOT / "gui/starUITests").glob("*.swift"))
    assert not [c for c in classes if re.search(rf"class {c}\b", ui)]


def test_desktop_classes_results_and_package_paths(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    tool = load()
    base = "star-desktop/src/test/kotlin/com/star/desktop"
    write(
        tmp_path,
        f"{base}/ATest.kt",
        "package com.star.desktop\n\nprivate class Helper\n\nclass ATest {\n    @Test fun a() {}\n}\n\n"
        "class SecondTest {\n    @kotlin.test.Test fun b() {}\n}\n\n"
        "abstract class BaseTest {\n    @Test fun c() {}\n}\n",
    )
    write(tmp_path, f"{base}/CrashTest.kt", "package com.star.desktop\nclass CrashTest { @Test fun a() {} }\n")
    # A Kotlin file's directory need not match its package.
    source = "star-desktop/src/main/kotlin/flat/App.kt"
    write(tmp_path, source, "package com.star.desktop.ui\n")
    runner = tool.make_runner("desktop", tmp_path, tmp_path / "out", workers=4, timeout=1)
    names = runner.classes()
    assert names == [f"com.star.desktop.{n}" for n in ("ATest", "CrashTest", "SecondTest")]

    def gradle(*tasks: str) -> int:
        if tasks[0] == "test":
            assert "--rerun" in tasks and "--tests" not in tasks
            results = runner.work / "results/xml"
            ok = '<testsuite failures="0" errors="0"/>'
            write(tmp_path, f"{results}/TEST-com.star.desktop.ATest.xml", ok)
            failed = '<testsuite failures="1" errors="0"/>'
            write(tmp_path, f"{results}/TEST-com.star.desktop.SecondTest$Nested.xml", failed)
            return 1
        if tasks[0] == "testImpactExport":
            lcov = record("com/star/desktop/ui/App.kt", {3: 1}) + record("com/other/Gone.kt", {1: 1})
            write(runner.work, "com.star.desktop.ATest.lcov", lcov)
        return 0

    monkeypatch.setattr(runner, "gradle", gradle)
    # CrashTest left no result, so it is incomplete as the failed class is.
    assert runner.run_all(names) == {"com.star.desktop.CrashTest", "com.star.desktop.SecondTest"}
    coverage = tool.load_script("scripts/ci/coverage_report.py")
    runner.sources = coverage.kotlin_sources_by_package("desktop", str(tmp_path))
    exported = {name: (files, whole) for name, files, whole in runner.export_all(names)}
    assert exported["com.star.desktop.ATest"] == ({source: {3: True}}, True)
    assert exported["com.star.desktop.CrashTest"] == (None, False)


def test_never_the_ui_tests_the_gpu_or_a_queue_inside_the_queue() -> None:
    text = SCRIPT.read_text()
    code = re.sub(r'""".*?"""', "", text, flags=re.DOTALL)
    for word in ("starUITests", "caffeinate", '"test-without-building"', "starpipe", '"mason", "run"'):
        assert word not in code
    assert 'os.environ["STAR_USE_GPU_FOR_MERGE"] = "0"' in code


def test_ordinary_gui_and_desktop_runs_are_unchanged() -> None:
    gui = (ROOT / ".mason/scripts/gui-tests.sh").read_text()
    assert '"${STAR_GUI_SKIP_BUILD:-0}" != 1' in gui
    assert '"${STAR_GUI_BUILD_ONLY:-0}" != 1' in gui
    assert '"${STAR_GUI_PROFILE:-$dd/gui-tests.profraw}"' in gui
    text = (ROOT / "star-desktop/build.gradle.kts").read_text()
    gradle = "\n".join(line for line in text.splitlines() if not line.startswith("//"))
    guarded = gradle.split('if (project.hasProperty("star.testimpact")) {', 1)
    assert len(guarded) == 2
    block, after = guarded[1].split("\n}\n", 1)
    for word in ("forkEvery", "ForkEvery", "testImpact"):
        assert word not in guarded[0] + after
    assert "setForkEvery(1L)" in block
    # Gradle runs last time's failed classes first, so a per-class run's results must stay out of the ordinary ones.
    for where in ("binaryResultsDirectory", "reports.junitXml.outputLocation", "reports.html.outputLocation"):
        assert f'{where}.set(File(impactDir, "results/' in block
