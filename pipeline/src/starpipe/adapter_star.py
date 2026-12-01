"""Everything that is specific to star: the impact map, artifact links, heavy-command patterns.

Nothing else in starpipe may name a star path or tool. Per-machine facts (slot counts, timings)
live in config.toml, not here.
"""

from __future__ import annotations

import json
import os
import re
import shlex
import sys
from dataclasses import dataclass, field
from pathlib import Path

# star-desktop needs a JDK 21 (sourceCompatibility 21); a launchd agent has no JAVA_HOME, and the system `java` shim picks
# an older JDK. Used when neither config.java_home nor the environment names one.
JAVA_HOME_CANDIDATES = ["/Applications/Android Studio.app/Contents/jbr/Contents/Home"]
OWNER = "brianm998"
REPO = "starry_timelapse_airplane_remover"

# Gitignored build artifacts a worktree gets by symlink from the main checkout
# (memory gui-worktree-build). A diff adding any of these is rejected by T0.
ARTIFACT_LINKS = [
    "opencv/include",
    "opencv/lib",
    "opencv/opencv2.framework",
    "StarDecisionTrees/include",
    "StarDecisionTrees/lib",
    "gui/videos",
    "external_binaries/bin",
]

# A Bash command that starts one of these is a heavy job (one at a time on this Mac).
HEAVY_PATTERN = re.compile(
    r"(?:^|[;&|(]|&&|\|\||\n)\s*(?:[\w./-]+/)?"
    r"(?:swift\s+(?:build|test|run)\b|xcodebuild\b|gradle\b|gradlew\b"
    r"|\.build/[\w-]+/(?:star|stard)\b|star-gherkin\b)"
)

# The nightly (plan §8.1 T4): every local suite, then the Gherkin features, against origin/develop's tip. Which features exist
# is read from the worktree being tested (gherkin/generated/*.json), so a new feature is picked up without touching this file.
def gherkin_test_name(feature: str) -> str:
    return "test" + feature[:1].upper() + feature[1:] + "Feature"


# Local gui builds sign with the owner's Apple Development certificate (team G3L75S65V9), not ad hoc (`-`). An ad-hoc signature's
# code requirement is its cdhash, which changes with every build, so macOS never matches an earlier Allow and asks again on every
# run ("“Star” would like to access files on a removable volume": the worktrees are on the external /Volumes/sp). A certificate gives
# one requirement for every build and worktree, so one Allow sticks. CI (.github/workflows) has no certificate and stays ad hoc.
_SIGN_IDENTITY = os.environ.get("STAR_TEST_SIGN_IDENTITY") or "Apple Development"  # "-" keeps ad hoc, as for the MASON suites
LOCAL_SIGNING = (f"CODE_SIGN_IDENTITY={_SIGN_IDENTITY}", "CODE_SIGN_STYLE=Manual",
                 "DEVELOPMENT_TEAM=" + ("" if _SIGN_IDENTITY == "-" else "G3L75S65V9"))

NIGHTLY_ENV = (("STAR_TEST_DATA", "{test_data}"), ("STAR_FFMPEG_DIR", "{root}/external_binaries/bin"),
               ("STAR_REMOVAL_REPORTS", "{build}/removal-reports"))


def nightly_setup() -> list[CheckSpec]:
    """Builds the Gherkin cli leg's Then steps shell out to."""
    return [
        CheckSpec("setup:removal_tools", "swift build removal_tools (release)",
                  ("swift", "build", "-c", "release", "--package-path", "removal_tools")),
        CheckSpec("setup:trail_tools", "swift build trail_tools (release)",
                  ("swift", "build", "-c", "release", "--package-path", "trail_tools")),
    ]


def nightly_gherkin_cli(root: Path, env: tuple[tuple[str, str], ...]) -> list[CheckSpec]:
    features: list[str] = json.loads((root / "gherkin/generated/features-cli.json").read_text())
    return [
        CheckSpec(
            f"gherkin:cli/{f}", f"gherkin cli: {f}",
            ("swift", "test", "-c", "release", "-Xswiftc", "-enable-testing", "--disable-swift-testing", "--package-path", "cli",
             "--filter", f"GherkinTests.GeneratedFeatureTests/{gherkin_test_name(f)}"),
            parser="xctest", expect=1, env=env,
        )
        for f in features
    ]


def nightly_gherkin_ui(root: Path, env: tuple[tuple[str, str], ...]) -> CheckSpec | None:
    """The mac gui's @ui features as one xcodebuild run under caffeinate (needs UI automation and the display)."""
    features = [f for f in json.loads((root / "gherkin/generated/features-mac-gui.json").read_text()) if f.startswith("ui")]
    if not features:
        return None
    only = tuple(f"-only-testing:starUITests/GeneratedFeatureUITests/{gherkin_test_name(f)}" for f in features)
    return CheckSpec(
        "gherkin:gui-ui", f"gherkin mac gui @ui ({len(features)} features)",
        ("xcodebuild", "test", "-project", "gui/star.xcodeproj", "-scheme", "star", "-configuration", "Release",
         "-derivedDataPath", "{build}/gui-ui-dd", "ENABLE_TESTABILITY=YES", *only,
         *LOCAL_SIGNING),
        parser="xctest", expect=len(features), ui=True, env=tuple((("TEST_RUNNER_" + k, v) for k, v in env)) + env,
    )


def nightly_local_checks() -> list[str]:
    """Every local test suite the impact map knows."""
    return [cid for cid in CHECKS if cid.startswith("test:")]


# Top-level directories that hold no source the impact map needs to know about.
IGNORED_TOP_LEVEL = {
    ".claude", ".mason", ".git", ".github", "docs", "plans", "demo_videos", "test_data", "ffmpeg", "opencv",
    "wgpu", "external_binaries", "logging-objc", "StarDecisionTrees", "removal_tools",
    "horizon_test_bench", "horizon_corpus", "outlier_feature_data_classifier",
    "tile_extractor", "tools", "emacs_load_swift.sh", "packaging",
    ".mason", "scripts",  # MASON tooling: its configuration and per-stage exit scripts, not star code
    "assets",  # static art (SVG icons), no code, not yet wired into the clients
}


@dataclass(frozen=True)
class CheckSpec:
    id: str
    title: str
    argv: tuple[str, ...]
    cwd: str = "."
    parser: str = "exit"  # exit | xctest | xunit | pytest | gradle
    heavy: bool = True
    ui: bool = False  # keep the display awake (caffeinate -d -u)
    results_glob: str | None = None  # gradle JUnit XML directory, relative to cwd
    env: tuple[tuple[str, str], ...] = ()  # extra environment; values may use {root}
    expect: int | None = None  # exactly this many tests must have executed (a partial run is not green)
    # parser="xunit": the xunit files swift test wrote ({log_dir} is the check's log directory); the counts are summed
    xunit: tuple[str, ...] = ()
    # The test classes skipped from the parallel run, run here as a second, serial `swift test --filter` pass (its own heavy job)
    serial_argv: tuple[str, ...] = ()
    # parser="xctest" run as concurrent shards (starpipe.shards): one log per shard ({log_dir} allowed), each parsed on its own and
    # the counts summed, since parse_xctest takes the largest banner of one log. A missing log or one without a banner is red.
    shard_logs: tuple[str, ...] = ()
    lock: str = ""  # the heavy lock's job class when the command alone does not say (job_class); empty: from the command


def _swift_build(pkg: str, *extra: str) -> CheckSpec:
    return CheckSpec(f"build:{pkg}", f"swift build {pkg}", ("swift", "build", "--package-path", pkg, *extra))


# xctest prints "Test Case ... started" through buffered stdio, and the check log is a file, so the lines reached it only when the
# process exited: a hung test (#209) left a log of build output and no name. `script` runs the command on a pty, which makes
# xctest line-buffer, and passes the command's exit code through (`--verbose` does not unbuffer anything). The \r, ^D and
# backspaces it adds are dropped or ignored by the parsers.
# That is BSD `script`. util-linux's reads `-q /dev/null cmd…` as a typescript file and an extra argument, so on Linux (CI's
# static checks) the command never ran: there Python's own pty does the same job and keeps the command's argv apart.
_PTY_RUN = "import os,pty,sys;sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))"
LIVE_LOG = ("script", "-q", "/dev/null") if sys.platform == "darwin" else (sys.executable, "-c", _PTY_RUN)


# The swift test suites that run with `--parallel`, each with the test classes that must not share the machine with other
# tests (they measure time, QoS or the whole machine's memory, or write fixed paths): those run in the second, serial pass of
# the check. Found empirically (ticket #238, this iMac Pro, 8 workers, seconds inside the heavy lock):
#   StarCpp   803 -> 367, 254 tests, 0 failed: a few huge classes (CloudAwareMergeTests) and few tests, so it wins.
#   StarCore  not `--parallel`: SwiftPM runs XCTest `--parallel` as one `xctest` process per test, and a launch costs ~1 s on this
#             machine whatever the worker count (MappingTests, 46 trivial tests: 9 s serial, 41-47 s with 2, 8 or 16 workers),
#             so 1,619 tests cannot beat the 380 s serial run. It runs as class shards instead (SHARDS below, #250).
#   daemon    not `--parallel`, same launch floor (313 tests, 132 s serial); class shards too, and
#             BackgroundExtractionSessionTests, which hangs beside others, runs alone in a serial shard.
# `--parallel --xunit-output` records no `<skipped>`: an XCTSkip reads as a pass (StarCpp's serial banner says 7 skipped, its
# xunit file 0), so an unexpected skip in a parallel suite goes unseen. A suite is added here only when it wins by that much.
SERIAL_CLASSES: dict[str, tuple[str, ...]] = {
    "test:StarCpp": ("OpenCVQoSTests",),  # measures QoS-dependent worker counts; skipped here, but never beside other tests
}


@dataclass(frozen=True)
class ShardPlan:
    """How a swift test suite is cut into concurrent `xcrun xctest` processes (starpipe.shards).

    `concurrent` groups of XCTest classes run side by side; every class named nowhere runs in one more, catch-all shard, so a
    new class is never lost. `serial` classes run alone afterwards, one process each."""

    concurrent: tuple[tuple[str, ...], ...] = ()
    serial: tuple[str, ...] = ()


# Test suites run as class shards instead of `--parallel` (ticket #250): the tests are built once and one `xcrun xctest`
# process runs per shard, so a launch (~1 s) is paid per shard, not per test, and each shard's XCTest banner keeps its skip
# counts. Shards use `xctest` on the built bundle, not `swift test --skip-build --filter`: every `swift test` holds SwiftPM's
# lock on .build for its whole run, so those ran back to back (seen in the log: "Another instance of SwiftPM ... waiting").
# Class names must be real XCTestCase classes (a test checks); shard 0 of the log is the catch-all (every unnamed class).
# Measured here, 8 shard processes allowed, test phase only (iMac Pro, busy with other work: load average 12-20), 3 green runs
# each, same test and skip counts as the serial run:
#   StarCore  399 s serial -> 171, 173, 174 s (1,625 tests, 8 skipped). Longest shards: HorizonConsensusTests 124 s serial
#             (118 beside others), VideoFrameSourceTests 102 s; MemoryMonitorTests (44 s) alone afterwards.
#   daemon    132 s serial -> ~105 s (314 tests, 3 skipped): ExportSequenceTests and ExportVideoAudioTests ran 47 -> 71 s beside
#             each other, and BackgroundExtractionSessionTests (34-50 s) cannot overlap, so the gain is small.
SHARDS: dict[str, ShardPlan] = {
    "test:StarCore": ShardPlan(
        concurrent=(
            ("HorizonConsensusTests",),  # 124 s serial: the longest pole, multi-threaded
            ("VideoFrameSourceTests",),  # 102 s serial, ffmpeg-bound
            ("TemporalHorizonDetectorTests", "FullFrameBlobberIdentityTests", "VideoConvertTests"),
        ),
        serial=("MemoryMonitorTests",),  # reads the whole machine's memory
    ),
    "test:daemon": ShardPlan(
        concurrent=(("ExportSequenceTests",), ("ExportVideoAudioTests", "SessionConfigPersistenceTests")),  # 47 s and 43 s serial
        serial=("BackgroundExtractionSessionTests",),  # hangs beside other tests
    ),
}


def _sharded(check_id: str, pkg: str, plan: ShardPlan) -> CheckSpec:
    stem = log_stem(check_id)
    argv: list[str] = [sys.executable, "-m", "starpipe.shards", "--package-path", pkg, "--log-dir", "{log_dir}", "--stem", stem,
                       "--concurrency", "{workers}"]
    for group in plan.concurrent:
        argv += ["--shard", "|".join(group)]
    for cls in plan.serial:
        argv += ["--serial-shard", cls]
    logs = tuple("{log_dir}/" + f"{stem}.shard{k}.log" for k in range(1 + len(plan.concurrent) + len(plan.serial)))
    return CheckSpec(check_id, f"swift test {pkg} (sharded)", tuple(argv), parser="xctest", shard_logs=logs)


# Test classes and features that need the machine to themselves, so a `swift test` naming one is exclusive.
EXCLUSIVE_TEST_MARKERS = ("Gherkin", *(cls for classes in SERIAL_CLASSES.values() for cls in classes))

# The heavy lock's job classes (heavy.py): builds share the machine, test suites run one at a time beside builds, exclusive jobs
# have it to themselves. The order is how demanding each is, for a shell command running several.
BUILD, TEST, EXCLUSIVE = "build", "test", "exclusive"
_DEMAND = {BUILD: 0, TEST: 1, EXCLUSIVE: 2}
_SHELLS = ("bash", "sh", "zsh")
_SEGMENT = re.compile(r"&&|\|\||[;|&\n()`]")
_ENV_WORD = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
_PREFIXES = {"time", "env", "exec", "nice", "command"}


def _class_of(words: list[str]) -> str | None:
    """The class of one command, or None when it is not a heavy tool at all (cd, echo, tee, grep...)."""
    for wrapper in (LIVE_LOG, ("script", "-q", "/dev/null")):  # the pty wrapper around xctest, as built here or on macOS
        if words[:3] == list(wrapper):
            words = words[3:]
            break
    while words and (_ENV_WORD.match(words[0]) or words[0] in _PREFIXES):
        words = words[1:]
    if words[:1] == ["caffeinate"]:
        return EXCLUSIVE  # keeping the display awake: a UI run
    if not words:
        return None
    tool = words[0].rsplit("/", 1)[-1]
    if tool in _SHELLS and len(words) > 2 and words[1] in ("-c", "-lc", "-ec"):
        return _class_of_script(words[2])
    if tool == "swift" and len(words) > 1:
        if words[1] == "build":
            return BUILD
        if words[1] == "test":
            filters = [words[i + 1] for i, w in enumerate(words[:-1]) if w == "--filter"]  # `--skip X` is the parallel pass
            return EXCLUSIVE if any(m in f for f in filters for m in EXCLUSIVE_TEST_MARKERS) else TEST
        return EXCLUSIVE  # swift run: may be star itself
    if tool.startswith("python") and words[1:3] == ["-m", "starpipe.shards"]:
        return TEST  # a sharded suite: its serial classes inject what they measure; measured green beside other work (#250)
    if tool in ("gradle", "gradlew"):
        tasks = [w for w in words[1:] if not w.startswith("-")]
        # Packaging (createDistributable, packageDmg, jar, proguard...) is a build too: it compiles and bundles,
        # runs no tests and uses no display, so it shares the machine like compile. test/check/build/run stay exclusive.
        build_tasks = ("compile", "assemble", "checkProtoSync", "create", "package", "jar", "proguard")
        return BUILD if tasks and all(t.startswith(build_tasks) for t in tasks) else EXCLUSIVE
    if tool == "xcodebuild":
        actions = {w for w in words[1:] if w in ("build", "build-for-testing", "test", "test-without-building", "archive")}
        return BUILD if actions and actions <= {"build", "build-for-testing"} else EXCLUSIVE  # a gui test needs the display
    if tool in ("star", "stard") or "gherkin" in tool:
        return EXCLUSIVE
    return EXCLUSIVE if words[0].startswith(("./", "/", ".build")) else None


def _class_of_script(script: str) -> str:
    """The most demanding class among a shell script's commands; exclusive when none of them is recognised."""
    found: str | None = None
    for part in _SEGMENT.split(script):
        try:
            words = shlex.split(part)
        except ValueError:
            return EXCLUSIVE
        kind = _class_of(words) if words else None
        if kind is not None and (found is None or _DEMAND[kind] > _DEMAND[found]):
            found = kind
    return found or EXCLUSIVE


def _display_words(words: list[str]) -> bool:
    """Whether one command is an xcodebuild test run that includes the UI tests (`starUITests`), which drive the mouse and keyboard.
    One that names only `starTests` (the unit tests, hosted in the app but never driving the cursor) does not."""
    while words and (_ENV_WORD.match(words[0]) or words[0] in _PREFIXES):
        words = words[1:]
    if not words or words[0].rsplit("/", 1)[-1] != "xcodebuild":
        return False
    if not {"test", "test-without-building"} & set(words[1:]):
        return False
    only = [w.split(":", 1)[1] for w in words if w.startswith("-only-testing:")]
    return not only or any(not o.startswith("starTests") for o in only)  # no filter: the whole scheme, UI tests included


def drives_display(argv: list[str]) -> bool:
    """Whether a heavy job runs the mac gui's UI tests. A shell command (`bash -c "<script>"`, how the PreToolUse hook wraps a
    session's Bash) counts when any command in its script does."""
    if len(argv) > 2 and argv[0].rsplit("/", 1)[-1] in _SHELLS and argv[1] in ("-c", "-lc", "-ec"):
        for part in _SEGMENT.split(argv[2]):
            try:
                if _display_words(shlex.split(part)):
                    return True
            except ValueError:
                continue
        return False
    return _display_words(list(argv))


def job_class(cmd: str) -> str:
    """`build` for a compile (swift build, xcodebuild build, a gradle compile), `test` for a test suite that only needs not to
    share the machine with another suite, `exclusive` for everything else: star/stard runs, Gherkin, xcodebuild test (the
    display), gradle test, the EXCLUSIVE_TEST_MARKERS classes, and any command not recognised. `bash -c "<script>"` (how the
    PreToolUse hook wraps a session's Bash) is classed by the most demanding command in the script: before, every hooked
    command was `bash` and so exclusive."""
    try:
        words = shlex.split(cmd)
    except ValueError:
        return EXCLUSIVE
    return _class_of(words) or EXCLUSIVE


def swift_test(pkg: str, *extra: str, tid: str | None = None) -> CheckSpec:
    check_id = f"test:{tid or pkg}"
    if check_id in SHARDS and not extra:
        return _sharded(check_id, pkg, SHARDS[check_id])
    if check_id not in SERIAL_CLASSES:
        return CheckSpec(check_id, f"swift test {pkg}", (*LIVE_LOG, "swift", "test", "--package-path", pkg, *extra), parser="xctest")
    # --parallel prints no per-bundle "Executed N tests" totals, so the verdict comes from the xunit files
    name = log_stem(check_id)
    serial = SERIAL_CLASSES[check_id]
    skips = tuple(arg for cls in serial for arg in ("--skip", cls))
    xml = "{log_dir}/" + name + ".xml"
    parallel = (*LIVE_LOG, "swift", "test", "--package-path", pkg, *extra, "--parallel", "--num-workers", "{workers}",
                "--xunit-output", xml, *skips)
    xml_serial = "{log_dir}/" + name + "-serial.xml"
    # one worker is still serial, and a non-parallel `swift test` writes no XCTest xunit file
    serial_argv = (*LIVE_LOG, "swift", "test", "--package-path", pkg, "--parallel", "--num-workers", "1", "--xunit-output", xml_serial,
                   *(arg for cls in serial for arg in ("--filter", cls))) if serial else ()
    files = (xml, xml.removesuffix(".xml") + "-swift-testing.xml")
    if serial:
        files += (xml_serial, xml_serial.removesuffix(".xml") + "-swift-testing.xml")
    return CheckSpec(check_id, f"swift test {pkg} (parallel)", parallel, parser="xunit", xunit=files, serial_argv=serial_argv)


def log_stem(check_id: str) -> str:
    """A check id as a file name: `build:pipeline/monitor` must not become a nested path."""
    return check_id.replace(":", "_").replace("/", "_")


GUI_DD = "{build}/gui-dd"
PIPELINE_STATIC = (
    "uv run --project pipeline ruff check pipeline"
    " && uv run --project pipeline pyright --project pipeline/pyproject.toml"
)

CHECKS: dict[str, CheckSpec] = {
    c.id: c
    for c in [
        _swift_build("logging"),
        _swift_build("StarCpp"),
        _swift_build("StarCore"),
        _swift_build("cli"),
        _swift_build("daemon", "-c", "release"),
        _swift_build("trail_tools"),
        _swift_build("decision_tree_generator"),
        CheckSpec(
            "build:gui", "xcodebuild gui (scheme star)",
            ("xcodebuild", "-project", "gui/star.xcodeproj", "-scheme", "star", "-configuration", "Debug",
             "-derivedDataPath", GUI_DD, *LOCAL_SIGNING, "build"),
        ),
        CheckSpec(
            "build:desktop", "gradle compile star-desktop",
            ("./gradlew", "compileKotlin", "compileTestKotlin", "--no-daemon"), cwd="star-desktop",
        ),
        swift_test("logging"),
        _swift_build("pipeline/monitor"),
        swift_test("pipeline/monitor"),
        swift_test("StarCpp", "--filter", "StarCppBridgeTests", tid="StarCpp"),
        swift_test("StarCpp", "--filter", "StarCppWGPUTests", tid="StarCpp-wgpu"),
        swift_test("StarCore"),
        swift_test("cli", "--skip", "GherkinTests"),
        swift_test("daemon"),
        swift_test("gherkin/StarGherkin", tid="gherkin"),
        swift_test("trail_tools"),
        swift_test("decision_tree_generator"),
        CheckSpec(
            "test:gui", "xcodebuild test gui starTests",
            ("xcodebuild", "-project", "gui/star.xcodeproj", "-scheme", "star", "-configuration", "Debug",
             "-derivedDataPath", GUI_DD, *LOCAL_SIGNING, "-only-testing:starTests", "test"),
            parser="xctest",  # never ui=True: that is `caffeinate -u`, which turns a sleeping display on, and these tests need no display
        ),
        CheckSpec(
            "test:desktop", "gradle test star-desktop",
            ("./gradlew", "test", "--no-daemon"), cwd="star-desktop", parser="gradle",
            results_glob="build/test-results/test",
        ),
        CheckSpec(
            "test:pipeline", "pytest pipeline",
            ("uv", "run", "pytest", "-q"), cwd="pipeline", parser="pytest", heavy=False,  # from pipeline/, so its pytest ini applies
        ),
        CheckSpec(
            "t0:pipeline-static", "pyright + ruff pipeline",
            ("bash", "-c", PIPELINE_STATIC),
            heavy=False,
        ),
        CheckSpec("t0:diff-check", "git diff --check", ("git", "diff", "--check", "{mergebase}"), heavy=False),
        CheckSpec(
            "t0:proto-sync", "gradle checkProtoSync",
            ("./gradlew", "checkProtoSync", "--no-daemon"), cwd="star-desktop",
        ),
        CheckSpec("t0:gherkin-generated", "gherkin/generate.sh output unchanged", ("gherkin/generate.sh",),
                  lock=BUILD),  # `swift run` of the generator: a build and a few seconds of codegen, never star
    ]
}


@dataclass
class Rule:
    """Paths under any prefix select these builds and test targets."""

    prefixes: tuple[str, ...]
    builds: tuple[str, ...] = ()
    tests: tuple[str, ...] = ()
    note: str = ""
    # package changed -> its dependents are built too (see DEPENDENTS)
    package: str | None = None


# Build graph. A changed package builds itself and everything downstream, so an API break
# is caught; only the changed packages' own test targets run (D4, plan §8.1).
DEPENDENTS: dict[str, list[str]] = {
    "logging": ["StarCpp"],
    "StarCpp": ["StarCore"],
    "StarCore": ["cli", "daemon", "gui"],
    "cli": [],
    "daemon": [],
    "gui": [],
}

RULES: list[Rule] = [
    Rule(("logging/",), tests=("test:logging",), package="logging"),
    Rule(("StarCpp/",), tests=("test:StarCpp",), package="StarCpp"),
    Rule(("StarCore/Sources/StarCore/Resources/Localizations/",), tests=(), note="i18n: T0 checks it"),
    Rule(("StarCore/",), tests=("test:StarCore",), package="StarCore"),
    Rule(("cli/Tests/GherkinTests/",), note="gherkin runners: CI / nightly"),
    Rule(("cli/",), tests=("test:cli",), package="cli"),
    Rule(("gherkin/StarGherkin/", "gherkin/steps.json", "gherkin/features/", "gherkin/generated/"),
         tests=("test:gherkin",), note="step coverage of the three runners; generated-files check (T0)"),
    Rule(("gherkin/",), note="generated-files check (T0); features run when the plan names them"),
    Rule(("daemon/proto/",), builds=("build:daemon", "build:desktop"), tests=("test:daemon",), package="daemon"),
    Rule(("daemon/",), tests=("test:daemon",), package="daemon"),
    Rule(("art/",), builds=("build:desktop",), tests=("test:gui", "test:desktop"),
         note="art masters and export.py: the StarArt slots of both clients"),
    Rule(("gui/",), tests=("test:gui",), package="gui"),
    Rule(("star-desktop/",), builds=("build:desktop",), tests=("test:desktop",)),
    Rule(("trail_tools/",), builds=("build:trail_tools",), tests=("test:trail_tools",)),
    Rule(("decision_tree_generator/",), builds=("build:decision_tree_generator",),
         tests=("test:decision_tree_generator",)),
    Rule(("pipeline/monitor/",), builds=("build:pipeline/monitor",), tests=("test:pipeline/monitor",),
         note="swift build + test of the monitor"),
    Rule(("pipeline/",), tests=("test:pipeline",), note="pyright + ruff (T0)"),
]

# Paths that need no check at all.
NO_CHECK_PREFIXES = (".claude/", "docs/", "plans/", ".github/", "ffmpeg/", "opencv/", "wgpu/", "i18n/", ".mason/")
NO_CHECK_SUFFIXES = (".md",)


@dataclass
class T0Triggers:
    """Which T0 checks a set of paths turns on, besides the always-on diff check."""

    proto: bool = field(default=False)
    gherkin: bool = field(default=False)
    i18n: bool = field(default=False)
    pipeline: bool = field(default=False)


def worktree_name(root: Path) -> str:
    return root.name
