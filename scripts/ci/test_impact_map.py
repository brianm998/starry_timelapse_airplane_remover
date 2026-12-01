#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Per-test coverage maps of star's suites, for test impact selection (docs/test-impact-map.md).

    test_impact_map.py generate [starcore cli daemon gui desktop] [--out DIR] [--only CLASS]...
                                [--workers N] [--timeout S] [--publish]
    test_impact_map.py query [--map-dir DIR] FILE:LINE

`generate` builds each suite once with coverage, runs every test class on its own and writes
DIR/test-<suite>.json: source file -> line ranges -> the test classes that executed them. A suite whose
build fails, or whose classes give no coverage, writes no map; the others still run, and the exit status
is 1. `--publish` then copies the maps that were made to $STAR_TEST_IMPACT_DIR
(default ~/.config/mason/test-impact/star).

Heavy: on this Mac queue it once, as `pipeline/bin/starpipe heavy -- python3 scripts/ci/test_impact_map.py
generate`. It must not queue anything itself: a queue wrapper inside another waits for ever. The gui runs
starTests only, through .mason/scripts/gui-tests.sh: nothing appears on screen. Python 3.9, standard
library only.
"""

from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMA = 1
SUITES = ("starcore", "cli", "daemon", "gui", "desktop")
# The command-line name of a suite -> MASON's name for it, which also names its map.
NAMES = {
    "starcore": "test-StarCore",
    "cli": "test-cli",
    "daemon": "test-daemon",
    "gui": "test-gui",
    "desktop": "test-desktop",
}
# Every suite's map keeps all of these it executes: a client's tests run StarCore too.
SOURCE_DIRS = (
    "StarCore/Sources/",
    "StarCpp/Sources/",
    "logging/Sources/",
    "cli/Sources/",
    "daemon/Sources/",
    "gui/star/",
    "star-desktop/src/main/kotlin/",
)
EXTENSIONS = (".swift", ".c", ".cc", ".cpp", ".h", ".hpp", ".m", ".mm", ".kt")
# SwiftPM suites: package directory, test module, the executable that holds code the test bundle may not
# link, and classes that must run with nothing beside them (as the suite runs them).
SWIFT = {
    "starcore": ("StarCore", "StarCoreTests", None, ("MemoryMonitorTests",)),
    "cli": ("cli", "starTests", "star", ()),
    "daemon": ("daemon", "StarDaemonTests", "stard", ("BackgroundExtractionSessionTests",)),
}
EXPORT_IGNORE = r"(/\.build/|/Tests/|/starTests/|\.pb\.swift$|sqlite3\.c$)"
PUBLISH_DEFAULT = "~/.config/mason/test-impact/star"
JAVA_HOME_DEFAULT = "/Applications/Android Studio.app/Contents/jbr/Contents/Home"


class ImpactError(Exception):
    pass


def load_script(rel):
    """Another of the repository's scripts as a module, so its parsing is not written twice."""
    path = Path(__file__).resolve().parents[2] / rel
    spec = importlib.util.spec_from_file_location(path.stem, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def say(text):
    print(f"test-impact: {text}", flush=True)


# --- reading coverage ---------------------------------------------------------------------------------


def kept(rel):
    if rel.endswith(".pb.swift") or os.path.basename(rel) == "sqlite3.c":
        return False
    return rel.startswith(SOURCE_DIRS) and rel.endswith(EXTENSIONS)


def read_lcov(root, path, resolve=None):
    """{repo-relative file: {line: executed}} for the kept sources. Repeated records are merged.

    `resolve` turns an SF: value into a repo-relative file (or None); by default it is a path."""
    real_root = os.path.realpath(str(root))
    seen = {}

    def by_path(source):
        full = os.path.realpath(os.path.join(real_root, source))
        return os.path.relpath(full, real_root).replace(os.sep, "/")

    files = {}
    current = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            if raw.startswith("DA:"):
                if current is not None:
                    fields = raw[3:].split(",")
                    line = int(fields[0])
                    current[line] = current.get(line, False) or int(fields[1]) > 0
            elif raw.startswith("SF:"):
                source = raw[3:].strip()
                if source not in seen:
                    seen[source] = (resolve or by_path)(source)
                rel = seen[source]
                current = files.setdefault(rel, {}) if rel and kept(rel) else None
            elif raw.startswith("end_of_record"):
                current = None
    return files


class MapBuilder:
    """Collects each class's coverage into one map. A line's classes are a bit mask until the end."""

    def __init__(self, classes):
        self.classes = list(classes)
        self.index = {name: i for i, name in enumerate(self.classes)}
        self.files = {}

    def add(self, name, files):
        bit = 1 << self.index[name]
        for rel, lines in files.items():
            masks = self.files.setdefault(rel, {})
            for line, executed in lines.items():
                masks[line] = masks.get(line, 0) | (bit if executed else 0)

    def result(self, suite, commit, generated, seconds, incomplete):
        sets = []
        numbers = {}
        files = {}
        executed = False
        for rel in sorted(self.files):
            ranges = []
            for line, mask in sorted(self.files[rel].items()):
                if mask not in numbers:
                    numbers[mask] = len(sets)
                    sets.append([i for i in range(len(self.classes)) if mask >> i & 1])
                executed = executed or mask != 0
                # Only neighbouring lines join: a gap is a line nothing is known about.
                if ranges and ranges[-1][1] == line - 1 and ranges[-1][2] == numbers[mask]:
                    ranges[-1][1] = line
                else:
                    ranges.append([line, line, numbers[mask]])
            if ranges:
                files[rel] = ranges
        if not executed:
            raise ImpactError(f"{suite}: no kept source line was executed by any class")
        return {
            "schema": SCHEMA,
            "suite": suite,
            "commit": commit,
            "generated": generated,
            "seconds": seconds,
            "classes": self.classes,
            "incomplete": sorted(incomplete),
            "sets": sets,
            "files": files,
        }


def lookup(test_map, rel, line):
    """The classes that executed the line ([] if instrumented and run by none), or None if unknown."""
    for first, last, number in test_map["files"].get(rel, []):
        if first <= line <= last:
            return [test_map["classes"][i] for i in test_map["sets"][number]]
    return None


# --- running ------------------------------------------------------------------------------------------

RUNNING = set()
RUNNING_LOCK = threading.Lock()


def kill_group(process):
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (OSError, AttributeError):
        process.kill()


def run(cmd, env=None, timeout=None, capture=False, stdout=None):
    """(exit status, output). The status is None after a timeout; the whole process group is then killed."""
    full_env = dict(os.environ, **(env or {}))
    if capture:
        stdout = subprocess.PIPE
    process = subprocess.Popen(
        [str(c) for c in cmd],
        env=full_env,
        stdin=subprocess.DEVNULL,
        stdout=stdout,
        stderr=subprocess.STDOUT if stdout is not None else None,
        start_new_session=True,
    )
    with RUNNING_LOCK:
        RUNNING.add(process)
    try:
        try:
            output, _ = process.communicate(timeout=timeout)
            status = process.returncode
        except subprocess.TimeoutExpired:
            kill_group(process)
            output, _ = process.communicate()
            status = None
    except BaseException:
        kill_group(process)
        raise
    finally:
        with RUNNING_LOCK:
            RUNNING.discard(process)
    return status, (output or b"").decode("utf-8", errors="replace")


def must(cmd, env=None):
    status, _ = run(cmd, env=env)
    if status != 0:
        raise ImpactError(f"exit {status} from {' '.join(str(c) for c in cmd)}")


def pool_map(function, items, workers):
    with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
        return list(pool.map(function, items))


class Runner:
    """One suite: build it, run each class on its own, then export each class's coverage."""

    serial = ()

    def __init__(self, suite, root, work, workers=4, timeout=1800):
        self.suite = suite
        self.root = Path(root)
        self.work = Path(work)
        self.workers = workers
        self.timeout = timeout

    def build(self):
        """Builds the instrumented tests and returns the class names."""
        raise NotImplementedError

    def run_class(self, name):
        """Runs one class. False if it failed, timed out or ran nothing."""
        raise NotImplementedError

    def export_class(self, name):
        """{file: {line: executed}} of one class that has run, or None if it left no usable profile."""
        raise NotImplementedError

    def class_dir(self, name):
        return self.work / name

    def run_all(self, names):
        """The names of the classes that did not run to a pass."""

        def one(name):
            started = time.monotonic()
            ok = self.run_class(name)
            say(f"{self.suite}: {name} {'ran' if ok else 'FAILED'} in {time.monotonic() - started:.0f}s")
            return ok

        together = [n for n in names if n not in self.serial]
        results = list(zip(together, pool_map(one, together, self.workers)))
        results += [(n, one(n)) for n in names if n in self.serial]
        return {name for name, ok in results if not ok}

    def export_all(self, names):
        """Yields (name, coverage or None, whether the coverage is whole)."""
        with ThreadPoolExecutor(max_workers=max(1, self.workers)) as pool:
            yield from pool.map(self.export_one, names)

    def export_one(self, name):
        try:
            files = self.export_class(name)
        except (ImpactError, OSError, ValueError) as error:
            say(f"{self.suite}: {name}: {error}")
            files = None
        return name, files, files is not None


class LLVMRunner(Runner):
    """A suite whose classes write LLVM raw profiles into their own directory."""

    binaries = ()

    def profile_pattern(self, name):
        directory = self.class_dir(name)
        shutil.rmtree(directory, ignore_errors=True)
        directory.mkdir(parents=True)
        # %m-%p: a file per binary and process, so a subprocess (stard) does not overwrite its parent's.
        return str(directory / "%m-%p.profraw")

    def export_one(self, name):
        directory = self.class_dir(name)
        try:
            raws = sorted(directory.glob("*.profraw"))
            if not raws:
                raise ImpactError("no profile")
            data = directory / "class.profdata"
            merge = ["xcrun", "llvm-profdata", "merge", "-sparse"]
            whole = run(merge + raws + ["-o", data], capture=True)[0] == 0
            if not whole:
                # A killed process leaves a broken profile. Keep what the others recorded.
                status, output = run(merge + ["-failure-mode=all"] + raws + ["-o", data], capture=True)
                if status != 0:
                    raise ImpactError(f"llvm-profdata failed: {output.strip()[-500:]}")
            lcov = directory / "class.lcov"
            command = ["xcrun", "llvm-cov", "export", "-format=lcov", "--skip-functions", "--skip-branches"]
            command += [f"-ignore-filename-regex={EXPORT_IGNORE}", f"-instr-profile={data}", self.binaries[0]]
            for binary in self.binaries[1:]:
                command += ["-object", binary]
            with open(lcov, "wb") as out, tempfile.TemporaryFile() as errors:
                process = subprocess.run([str(c) for c in command], stdout=out, stderr=errors, check=False)
                if process.returncode != 0:
                    errors.seek(0)
                    raise ImpactError(f"llvm-cov failed: {errors.read()[-500:]!r}")
            return name, read_lcov(self.root, lcov), whole
        except (ImpactError, OSError, ValueError) as error:
            say(f"{self.suite}: {name}: {error}")
            return name, None, False
        finally:
            shutil.rmtree(directory, ignore_errors=True)


class SwiftPMRunner(LLVMRunner):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.package, self.module, self.executable, self.serial = SWIFT[self.suite]
        self.shards = load_script(".mason/scripts/shards.py")
        self.bundle = None

    def build(self):
        package = self.root / self.package
        flags = ["--disable-build-manifest-caching", "--package-path", package]
        # Where https is refused, resolve from seeded repositories and stay off the network (decision 1425).
        if run(["swift", "package", "--package-path", package, "resolve"])[0] != 0:
            must(["bash", self.root / ".mason/scripts/seed-swiftpm.sh", package])
            flags.append("--skip-update")
        for stale in (package / ".build").glob("**/codecov"):
            shutil.rmtree(stale, ignore_errors=True)
        must(["swift", "build", *flags, "--build-tests", "--enable-code-coverage"])
        status, output = run(["swift", "build", *flags, "--show-bin-path"], capture=True)
        if status != 0 or not output.strip():
            raise ImpactError(f"{self.suite}: no bin path: {output.strip()[-500:]}")
        # The output has stderr in it; the path is the line that is one.
        paths = [line for line in output.splitlines() if line.startswith("/")]
        bin_dir = Path(paths[-1])
        bundles = sorted(bin_dir.glob("*.xctest"))
        binaries = [b for bundle in bundles for b in sorted(bundle.glob("Contents/MacOS/*")) if b.is_file()]
        if not binaries:
            raise ImpactError(f"{self.suite}: no test bundle under {bin_dir}")
        self.bundle = bundles[0]
        if self.executable and (bin_dir / self.executable).is_file():
            binaries.append(bin_dir / self.executable)
        self.binaries = binaries
        # Listing runs the instrumented tests' binary, which leaves a profile in the package directory.
        stray = package / "default.profraw"
        had_stray = stray.exists()
        status, listing = run(
            ["swift", "test", "list", *flags, "--skip-build", "--enable-code-coverage"], capture=True
        )
        if not had_stray and stray.exists():
            stray.unlink()
        if status != 0:
            raise ImpactError(f"{self.suite}: swift test list failed: {listing.strip()[-1000:]}")
        known = self.shards.classes_of(listing)
        return sorted(short for short, full in known.items() if full.startswith(self.module + "."))

    def run_class(self, name):
        pattern = self.profile_pattern(name)
        status, output = run(
            ["xcrun", "xctest", "-XCTest", f"{self.module}.{name}", self.bundle],
            env={"LLVM_PROFILE_FILE": pattern},
            timeout=self.timeout,
            capture=True,
        )
        parsed = self.shards.parse_log(output)
        banner = parsed["banner"]
        ok = status == 0 and banner is not None and banner["executed"] > 0
        ok = ok and all(case["verdict"] != "failed" for case in parsed["cases"])
        if not ok:
            say(f"{self.suite}: {name}: exit {status}; the end of its output:\n{output[-3000:]}")
        return ok


class GUIRunner(LLVMRunner):
    """starTests through gui-tests.sh, one app launch per class, one at a time. Never starUITests."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.workers = 1
        self.derived = self.work.parent / "gui-dd"

    def script(self):
        return self.root / ".mason/scripts/gui-tests.sh"

    def classes(self):
        """The classes the suite's narrow_split finds, as .mason/mason.toml has it."""
        config = (self.root / ".mason/mason.toml").read_text(encoding="utf-8")
        section = re.search(r"^\[suite\.test-gui\]$(.*?)(?=^\[|\Z)", config, re.MULTILINE | re.DOTALL)
        split = section and re.search(r'^narrow_split = (".*")$', section.group(1), re.MULTILINE)
        if not split:
            raise ImpactError("gui: no narrow_split for test-gui in .mason/mason.toml")
        pattern = re.compile(json.loads(split.group(1)))
        found = set()
        for source in (self.root / "gui/starTests").glob("*.swift"):
            found.update(pattern.findall(source.read_text(encoding="utf-8", errors="replace")))
        return sorted(found)

    def build(self):
        # New derived data has no copy of the app's remote packages (decision 1425).
        seed = self.root / ".mason/scripts/seed-swiftpm.sh"
        must(["bash", seed, self.root / "StarCore", self.derived / "SourcePackages"])
        must(
            ["bash", self.script()],
            env={"STAR_GUI_COVERAGE": "1", "STAR_GUI_DD": str(self.derived), "STAR_GUI_BUILD_ONLY": "1"},
        )
        app = self.derived / "Build/Products/Debug/Star.app/Contents/MacOS"
        # A debug build keeps the app's code in a dylib beside a stub executable.
        binary = app / "Star.debug.dylib"
        self.binaries = [binary if binary.is_file() else app / "Star"]
        return self.classes()

    def run_class(self, name):
        pattern = self.profile_pattern(name)
        status, output = run(
            ["bash", self.script(), f"-only-testing:starTests/{name}"],
            env={"STAR_GUI_DD": str(self.derived), "STAR_GUI_SKIP_BUILD": "1", "STAR_GUI_PROFILE": pattern},
            timeout=self.timeout,
            capture=True,
        )
        if status != 0:
            say(f"{self.suite}: {name}: exit {status}; the end of its output:\n{output[-3000:]}")
        return status == 0


class DesktopRunner(Runner):
    """Gradle runs every class in a JVM of its own; a listener dumps JaCoCo's data after each."""

    TOP_LEVEL = re.compile(r"^(?:(?:public|internal|private|final|open|abstract)\s+)*class\s+\w+", re.MULTILINE)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.only = ()
        self.sources = {}

    def gradle(self, *tasks):
        project = self.root / "star-desktop"
        command = [project / "gradlew", "-p", project, *tasks, "-Pstar.testimpact"]
        command += [f"-Pstar.testimpact.dir={self.work}", "--no-daemon"]
        env = {"JAVA_HOME": os.environ.get("JAVA_HOME") or JAVA_HOME_DEFAULT}
        # No timeout of our own: MASON's schedule has one, and a failed run must still be exported.
        return run(command, env=env)[0]

    def classes(self):
        """The fully qualified names of the classes in src/test/kotlin that hold a @Test."""
        found = set()
        for source in (self.root / "star-desktop/src/test/kotlin").glob("**/*.kt"):
            text = source.read_text(encoding="utf-8", errors="replace")
            package = re.search(r"^\s*package\s+([\w.]+)", text, re.MULTILINE)
            starts = [m for m in self.TOP_LEVEL.finditer(text)]
            ends = [m.start() for m in starts[1:]] + [len(text)]
            for match, end in zip(starts, ends):
                words = match.group(0).split()
                if "abstract" not in words and re.search(r"@(?:[\w.]+\.)?Test\b", text[match.start():end]):
                    found.add(f"{package.group(1)}.{words[-1]}" if package else words[-1])
        return sorted(found)

    def build(self):
        if self.gradle("compileKotlin", "compileTestKotlin", "testImpactClasses") != 0:
            raise ImpactError("desktop: the build failed")
        coverage = load_script("scripts/ci/coverage_report.py")
        self.sources = coverage.kotlin_sources_by_package("desktop", str(self.root))
        return self.classes()

    def results(self):
        return self.root / "star-desktop/build/test-results/test"

    def run_all(self, names):
        shutil.rmtree(self.work, ignore_errors=True)
        shutil.rmtree(self.results(), ignore_errors=True)
        self.work.mkdir(parents=True)
        filters = [word for name in names for word in ("--tests", name)] if self.only else []
        # --rerun: a test task restored from the build cache runs nothing and dumps nothing.
        status = self.gradle("test", *filters, "--rerun")
        passed = set()
        failed = set()
        for report in self.results().glob("TEST-*.xml"):
            top = report.name[len("TEST-"):-len(".xml")].split("$")[0]
            try:
                suite = ET.parse(str(report)).getroot()
                bad = int(suite.get("failures", "0")) + int(suite.get("errors", "0"))
            except (ET.ParseError, ValueError):
                bad = 1
            (failed if bad else passed).add(top)
        incomplete = failed | {name for name in names if name not in passed}
        if status != 0:
            say(f"desktop: the test task exited {status}; {len(incomplete)} classes incomplete")
        return incomplete

    def export_all(self, names):
        status = self.gradle("testImpactExport")
        if status != 0:
            raise ImpactError(f"desktop: testImpactExport exited {status}")
        for name in names:
            yield self.export_one(name)

    def export_class(self, name):
        lcov = self.work / f"{name}.lcov"
        if not lcov.is_file():
            return None

        def resolve(source):
            package, _, file_name = source.rpartition("/")
            return self.sources.get((package, file_name))

        return read_lcov(self.root, lcov, resolve)


def make_runner(suite, root, out, workers, timeout):
    kind = {"gui": GUIRunner, "desktop": DesktopRunner}.get(suite, SwiftPMRunner)
    return kind(suite, root, Path(out) / "raw" / suite, workers=workers, timeout=timeout)


# --- the commands -------------------------------------------------------------------------------------


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def generate_suite(runner, commit, only=()):
    """One suite's map. Raises ImpactError if none can be made."""
    name = NAMES[runner.suite]
    started = time.monotonic()
    classes = runner.build()
    built = time.monotonic()
    if only:
        classes = [c for c in classes if c in only or c.rsplit(".", 1)[-1] in only]
        runner.only = tuple(only)
    if not classes:
        raise ImpactError(f"{name}: no test class{' matches --only' if only else ' found'}")
    say(f"{name}: built in {built - started:.0f}s; {len(classes)} classes")
    incomplete = set(runner.run_all(classes))
    ran = time.monotonic()
    builder = MapBuilder(classes)
    for cls, files, whole in runner.export_all(classes):
        if files:
            builder.add(cls, files)
        if not whole or not any(any(lines.values()) for lines in (files or {}).values()):
            incomplete.add(cls)
    seconds = {
        "build": round(built - started),
        "run": round(ran - built),
        "export": round(time.monotonic() - ran),
    }
    result = builder.result(name, commit, now(), seconds, incomplete)
    # Such a map selects nearly everything, and must not replace a good one.
    if len(incomplete) * 2 > len(classes):
        raise ImpactError(f"{name}: {len(incomplete)} of {len(classes)} classes are incomplete")
    return result


def write_atomically(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(temporary, 0o644)
        os.replace(temporary, str(path))
    finally:
        if os.path.exists(temporary):
            os.remove(temporary)


def commit_of(root):
    git = ["git", "-C", str(root)]
    head = subprocess.run(git + ["rev-parse", "HEAD"], capture_output=True, text=True, check=True)
    changed = subprocess.run(git + ["diff", "--quiet", "HEAD"], check=False).returncode != 0
    return head.stdout.strip() + ("+changes" if changed else "")


def prepare(root):
    # OpenCV, the decision trees and the gui's videos are links into the main checkout.
    if run(["bash", root / ".mason/scripts/link-artifacts.sh"])[0] != 0:
        say("link-artifacts failed; building anyway")


def generate(args, root):
    suites = args.suites or list(SUITES)
    unknown = [s for s in suites if s not in SUITES]
    if unknown:
        print(f"test-impact: unknown suite {', '.join(unknown)} (one of: {' '.join(SUITES)})", file=sys.stderr)
        return 64
    if args.publish and args.only:
        print("test-impact: --publish is refused with --only: a partial map must not replace a whole one", file=sys.stderr)
        return 64
    # This Mac cannot run the GPU median merge (CLAUDE.md).
    os.environ["STAR_USE_GPU_FOR_MERGE"] = "0"
    out = Path(args.out).resolve() if args.out else root / ".build/test-impact"
    out.mkdir(parents=True, exist_ok=True)
    for suite in suites:
        stale = out / f"{NAMES[suite]}.json"
        if stale.exists():
            stale.unlink()
    commit = commit_of(root)
    prepare(root)
    failed = []
    for suite in suites:
        say(f"=== {NAMES[suite]} ===")
        path = out / f"{NAMES[suite]}.json"
        try:
            runner = make_runner(suite, root, out, args.workers, args.timeout)
            result = generate_suite(runner, commit, tuple(args.only))
            text = json.dumps(result, separators=(",", ":")) + "\n"
            write_atomically(path, text)
        except Exception as error:  # one suite's surprise must not lose the others' maps
            say(f"{NAMES[suite]}: FAILED: {error}")
            failed.append(NAMES[suite])
            continue
        say(
            f"{NAMES[suite]}: {len(result['classes'])} classes ({len(result['incomplete'])} incomplete), "
            f"{len(result['files'])} files, {len(text)} bytes, seconds {result['seconds']}"
        )
        if args.publish:
            published = Path(os.path.expanduser(os.environ.get("STAR_TEST_IMPACT_DIR") or PUBLISH_DEFAULT))
            try:
                write_atomically(published / path.name, text)
                say(f"{NAMES[suite]}: published to {published / path.name}")
            except OSError as error:
                say(f"{NAMES[suite]}: FAILED to publish: {error}")
                failed.append(NAMES[suite])
    say(f"maps in {out}")
    if failed:
        say(f"FAILED: {' '.join(failed)}")
        return 1
    return 0


def query(args, root):
    path, _, number = args.location.rpartition(":")
    if not path or not number.isdigit():
        print("test-impact: query takes FILE:LINE", file=sys.stderr)
        return 64
    if os.path.isabs(path):
        path = os.path.relpath(os.path.realpath(path), os.path.realpath(str(root)))
    path = os.path.normpath(path).replace(os.sep, "/")
    directory = Path(args.map_dir) if args.map_dir else root / ".build/test-impact"
    maps = sorted(directory.glob("test-*.json"))
    if not maps:
        print(f"test-impact: no map in {directory}", file=sys.stderr)
        return 2
    known = False
    for file in maps:
        with open(file, encoding="utf-8") as f:
            test_map = json.load(f)
        if test_map.get("schema") != SCHEMA:
            print(f"test-impact: {file}: unknown schema {test_map.get('schema')}", file=sys.stderr)
            return 2
        title = f"{test_map['suite']} @ {test_map['commit']}"
        classes = lookup(test_map, path, int(number))
        if classes is None:
            print(f"{title}: unknown (not in this map; do not narrow by it)")
            continue
        known = True
        print(f"{title}: {' '.join(classes) if classes else 'instrumented, executed by no class'}")
        if test_map["incomplete"]:
            print(f"{test_map['suite']} always select (incomplete): {' '.join(test_map['incomplete'])}")
    return 0 if known else 1


def parser():
    top = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    commands = top.add_subparsers(dest="command", required=True)
    make = commands.add_parser("generate", help="build and run the suites, and write their maps")
    make.add_argument("suites", nargs="*", help=f"of: {' '.join(SUITES)} (default: all)")
    make.add_argument("--out", help="where the maps go (default: .build/test-impact)")
    make.add_argument("--only", action="append", default=[], help="run only this class (repeatable)")
    make.add_argument("--workers", type=int, default=4, help="SwiftPM classes run at once (default 4)")
    make.add_argument("--timeout", type=int, default=1800, help="seconds for one Swift class (default 1800)")
    make.add_argument("--publish", action="store_true", help="copy the maps made to the published directory")
    ask = commands.add_parser("query", help="which classes execute a line")
    ask.add_argument("--map-dir", help="directory of maps (default: .build/test-impact)")
    ask.add_argument("location", metavar="FILE:LINE")
    return top


def main(argv, root=ROOT):
    args = parser().parse_args(argv)
    return (generate if args.command == "generate" else query)(args, Path(root))


def stop(signum, _frame):
    with RUNNING_LOCK:
        for process in list(RUNNING):
            kill_group(process)
    os._exit(128 + signum)


if __name__ == "__main__":
    # The children are in process groups of their own, so stopping this script must stop them too.
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    sys.exit(main(sys.argv[1:]))
