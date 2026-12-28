#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Run one Swift package's XCTest classes as several concurrent XCTest processes, and write JUnit.

An extension step for star's `.mason/` (Stage 27). `swift test --parallel` starts one xctest process per
test, about a second each, which loses on a package with many small tests (StarCore has 1,625). This
builds the tests once, then starts one process per shard (a group of classes): `xcrun xctest` on macOS, the
test bundle itself on Linux (where it is an executable). A class named in no shard
runs in one more, catch-all shard, so a class added later is never lost. Serial shards run one at a time
afterwards, each alone.

Each shard's lines are printed as they arrive, prefixed `[shard N]`. A shard that prints nothing for
`--silence-limit` seconds (default 420, 0: no limit) is hung: it is sampled (`/usr/bin/sample`, on Linux `lldb`), killed with its
descendants, the last test that started is named and written as failed in the JUnit file, and the run is red.
Time the shard spends stopped (SIGSTOP) is not silence.

    shards.py --package-path StarCore --junit out.xml --workers 8 \
        --shard HorizonConsensusTests --shard A,B --serial-shard MemoryMonitorTests

`--scratch-path` is passed to SwiftPM, `--verbose` to the build. A test bundle is `NAME.xctest`, or the
`NAME-test-runner` executable of SwiftPM's swiftbuild build system (Linux from Swift 6.4). A scratch folder shared by
several packages holds several: `--bundle` picks one by its name (with `-test-runner`), and without it more than one
is an error.

`--parse-only LOG` reads an xctest log, prints the counts and writes `--junit` from it, with no build:
that is how this file is tested without a star build.

After the run it prints `shards: slowest tests` and the `--slowest N` (default 15) longest cases, and last the
whole suite's `Executed N tests, with K tests skipped and F failures`, summed over the shards
(scripts/ci/prove-tests-ran.sh reads the last such line).

Exit status: 0 when every shard ran, said how many tests it executed and failed none; 1 otherwise
(a build failure, an unknown class, a shard that hung, crashed or printed no summary, a failed test, a test that
`swift test list` names and no shard reported).
Only XCTest is run here. Tests written with swift-testing (`@Test`) are not seen by `xctest`.
"""

from __future__ import annotations

import argparse
import os
import re
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

# A test case is `-[Module.Class test]` in Darwin's XCTest and `Class.test` in Linux's (swift-corelibs-xctest).
CASE_ID = r"'(?:-\[)?(?P<cls>[\w.]+)[ .](?P<name>[^\s\]']+)\]?'"
# Not anchored: a test's own unfinished output may precede the line.
CASE = re.compile(rf"Test Case {CASE_ID} (?P<verdict>passed|failed|skipped) \((?P<secs>[\d.]+) seconds\)")
BANNER = re.compile(r"^\s*Executed (?P<n>\d+) tests?, with (?:(?P<skipped>\d+) tests? skipped and )?(?P<failures>\d+) failures?")
FAILURE = re.compile(r"^(?P<where>\S.*): error: -\[(?P<cls>\S+) (?P<name>\S+)\] : (?P<msg>.*)$")
LINUX_FAILURE = re.compile(r"^(?P<where>\S.*:\d+): error: (?P<cls>\w+)\.(?P<name>\w+) : (?P<msg>.*)$")


STARTED = re.compile(rf"Test Case {CASE_ID} started")
ENDED = re.compile(rf"Test Case {CASE_ID} (?:passed|failed|skipped) \(")
SUITE = re.compile(r"Test Suite '.*' started")

SILENCE_LIMIT = 420.0
SAMPLE_LINES = 400


def parse_log(text: str) -> dict:
    """Cases and the banner out of one xctest log. `banner` is None when the process printed no summary."""
    cases: dict[tuple[str, str], dict] = {}
    banner = None
    for line in text.splitlines():
        if m := CASE.search(line):
            key = (m["cls"], m["name"])
            cases[key] = {"cls": m["cls"], "name": m["name"], "verdict": m["verdict"], "secs": float(m["secs"]), "msgs": cases.get(key, {}).get("msgs", [])}
        elif m := FAILURE.match(line) or LINUX_FAILURE.match(line):
            key = (m["cls"], m["name"])
            cases.setdefault(key, {"cls": m["cls"], "name": m["name"], "verdict": "failed", "secs": 0.0, "msgs": []})["msgs"].append(f"{m['where']}: {m['msg']}")
        elif m := BANNER.match(line):
            banner = {"executed": int(m["n"]), "skipped": int(m["skipped"] or 0), "failures": int(m["failures"])}
    return {"cases": list(cases.values()), "banner": banner}


def running_test(text: str) -> tuple[str, str] | None:
    """The last test case that started, if it has no verdict yet. A test's own output may precede either line."""
    last = None
    for line in text.splitlines():
        for m in ENDED.finditer(line):
            if (m["cls"], m["name"]) == last:
                last = None
        for m in STARTED.finditer(line):
            last = (m["cls"], m["name"])
    return last


def fail_case(result: dict, test: tuple[str, str], why: str) -> None:
    cls, name = test
    for c in result["cases"]:
        if (c["cls"], c["name"]) == test:
            break
    else:
        c = {"cls": cls, "name": name, "verdict": "failed", "secs": 0.0, "msgs": []}
        result["cases"].append(c)
    c["verdict"] = "failed"
    c["msgs"].append(why)


def process_table() -> dict[int, tuple[int, str, str]]:
    """pid -> (parent pid, state, command). Empty when `ps` cannot be run."""
    try:
        out = subprocess.run(["ps", "-axo", "pid=,ppid=,stat=,command="], capture_output=True, text=True,
                             errors="replace", timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    table = {}
    for line in out.splitlines():
        f = line.split(None, 3)
        if len(f) >= 3 and f[0].isdigit() and f[1].isdigit():
            table[int(f[0])] = (int(f[1]), f[2], f[3] if len(f) > 3 else "")
    return table


def descendants(table: dict[int, tuple[int, str, str]], root: int) -> dict[int, str]:
    """pid -> command of every process below `root`."""
    found: dict[int, str] = {}
    parents = [root]
    while parents:
        parent = parents.pop()
        for pid, (ppid, _, command) in table.items():
            if ppid == parent and pid not in found and pid != root:
                found[pid] = command
                parents.append(pid)
    return found


def kill_remembered(remembered: dict[int, str]) -> None:
    """SIGKILL the processes seen below a shard. The command must still match, in case a pid was reused."""
    table = process_table()
    for pid, command in remembered.items():
        if pid in table and table[pid][2] == command:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass


def lldb_sample(pid: int) -> str:
    """Every thread's stack in `pid`, from the toolchain's lldb, or why there is none. Linux has no `sample`."""
    lldb = shutil.which("lldb")
    if not lldb:
        return "shards: no sample: no lldb on PATH"
    # A runner lets a process trace only its own descendants, so this needs root: `sudo -n` never asks.
    cmd = [lldb, "--batch", "-p", str(pid), "-o", "thread backtrace all", "-o", "detach"]
    try:
        p = subprocess.run(["sudo", "-n", *cmd], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           errors="replace", timeout=90)
    except (OSError, subprocess.SubprocessError) as e:
        return f"shards: no sample: {e}"
    return "\n".join((p.stdout + p.stderr).splitlines()[:SAMPLE_LINES])


def sample(pid: int, platform: str = sys.platform) -> str:
    """The call graph `/usr/bin/sample` sees in `pid` over 5 s (Linux: `lldb_sample`), or why there is none."""
    if platform != "darwin":
        return lldb_sample(pid)
    try:
        with tempfile.TemporaryDirectory() as tmp:
            report = Path(tmp) / "sample.txt"
            p = subprocess.run(["/usr/bin/sample", str(pid), "5", "-file", str(report)], capture_output=True,
                               text=True, errors="replace", timeout=90)
            if not report.exists():
                return f"shards: no sample: {p.stderr.strip() or p.stdout.strip()}"
            text = report.read_text(errors="replace")
    except (OSError, subprocess.SubprocessError) as e:
        return f"shards: no sample: {e}"
    lines = text.split("\nBinary Images:", 1)[0].splitlines()
    return "\n".join(lines[:SAMPLE_LINES])


def run_shard(k: int, cmd: list[str], silence_limit: float, lock: threading.Lock, tick: float = 1.0,
              drain: float = 10.0, sampler=sample, emit=print) -> dict:
    """Run one shard, printing its lines as they arrive, and kill it if it stays silent past `silence_limit`.

    Returns `parse_log`'s dict plus `crashed` and `hung`. The shard stays in this process group, so a signal
    that stops the whole suite still reaches it.
    """
    def say(line: str) -> None:
        with lock:
            emit(line)

    lines: list[str] = []
    partial = b""

    def take(data: bytes) -> None:
        nonlocal partial
        *whole, partial = (partial + data).split(b"\n")
        for raw in whole:
            lines.append(raw.decode(errors="replace").rstrip("\r"))
            say(f"[shard {k}] {lines[-1]}")

    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0,
                         env={**os.environ, "NSUnbufferedIO": "YES"})  # or a test's print() waits in a buffer
    remembered: dict[int, str] = {}
    hung = False
    eof = False
    exited_at = None
    last_output = last_tick = time.monotonic()
    next_look = last_tick
    with selectors.DefaultSelector() as sel:
        sel.register(p.stdout, selectors.EVENT_READ)
        while True:
            if eof:
                time.sleep(min(tick, 0.05))
            elif sel.select(min(tick, 1.0)):
                data = os.read(p.stdout.fileno(), 65536)
                if data:
                    take(data)
                    last_output = time.monotonic()
                else:
                    eof = True
            now = time.monotonic()
            # This loop itself did not run for a long time: the whole tree was paused, which is not a hang.
            if now - last_tick > max(10 * tick, 5.0):
                last_output = now
            last_tick = now

            if p.poll() is not None:
                if eof:
                    break
                exited_at = exited_at or now
                if now - exited_at > drain:
                    say(f"shards: shard {k} exited but something still holds its output: not waiting for it")
                    kill_remembered(remembered)
                    break
                continue

            silent = silence_limit > 0 and now - last_output > silence_limit
            if now >= next_look or silent:
                next_look = now + tick
                table = process_table()
                remembered.update(descendants(table, p.pid))
                # masond pauses jobs (SIGSTOP) while the machine is hot.
                if "T" in table.get(p.pid, (0, "", ""))[1]:
                    last_output = now
                    continue
            if silent:
                hung = True
                break

    if hung:
        text = "\n".join(lines + [partial.decode(errors="replace")])
        test = running_test(text)
        say(f"shards: shard {k}: no output for {silence_limit:g} s: hung")
        if test:
            say(f"shards: shard {k}: last started test, still running: {test[0]} {test[1]}")
        else:
            suites = [line for line in lines if SUITE.search(line)]
            say(f"shards: shard {k}: no test was running; last suite: {suites[-1] if suites else 'none'}")
        say(f"shards: shard {k}: last line: {next((line for line in reversed(text.splitlines()) if line), 'none')}")
        remembered.update(descendants(process_table(), p.pid))
        for pid, command in remembered.items():
            say(f"shards: shard {k}: descendant {pid}: {command}")
        try:
            for line in sampler(p.pid).splitlines():
                say(f"[shard {k} sample] {line}")
        except Exception as e:  # nothing may stop the kill
            say(f"shards: shard {k}: no sample: {e}")
        remembered.update(descendants(process_table(), p.pid))
        kill_remembered(remembered)
        p.kill()
        p.wait()
        # What the shard wrote before it died. Something we did not find may still hold the pipe: do not wait long.
        end = time.monotonic() + drain
        with selectors.DefaultSelector() as sel:
            sel.register(p.stdout, selectors.EVENT_READ)
            while not eof and time.monotonic() < end and sel.select(0.2):
                data = os.read(p.stdout.fileno(), 65536)
                eof = not data
                take(data)
    if partial:
        take(b"\n")
    p.stdout.close()

    text = "\n".join(lines)
    r = parse_log(text)
    r["hung"] = hung
    r["crashed"] = not hung and p.returncode != 0 and not any(c["verdict"] == "failed" for c in r["cases"])
    test = running_test(text)
    if test and (hung or p.returncode != 0):
        fail_case(r, test, f"hung: no output for {silence_limit:g} s" if hung else "crashed while running")
    return r


def junit(results: list[dict], out: Path) -> None:
    cases = [c for r in results for c in r["cases"]]
    failed = sum(c["verdict"] == "failed" for c in cases)
    skipped = sum(c["verdict"] == "skipped" for c in cases)
    rows = []
    for c in cases:
        attrs = f"classname={quoteattr(c['cls'])} name={quoteattr(c['name'])} time={quoteattr(str(c['secs']))}"
        if c["verdict"] == "failed":
            msg = escape("\n".join(c["msgs"]) or "failed")
            rows.append(f"    <testcase {attrs}><failure message={quoteattr(msg[:200])}>{msg}</failure></testcase>")
        elif c["verdict"] == "skipped":
            rows.append(f"    <testcase {attrs}><skipped/></testcase>")
        else:
            rows.append(f"    <testcase {attrs}/>")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
        f'  <testsuite name="xctest-shards" tests="{len(cases)}" failures="{failed}" skipped="{skipped}">\n'
        + "\n".join(rows) + "\n  </testsuite>\n</testsuites>\n"
    )


def print_slowest(results: list[dict], n: int) -> None:
    """Print the `n` longest cases as `<secs> <class>.<name>`, longest first. Prints nothing when n <= 0."""
    if n <= 0:
        return
    cases = sorted((c for r in results for c in r["cases"]), key=lambda c: (-c["secs"], c["cls"], c["name"]))
    print("shards: slowest tests")
    for c in cases[:n]:
        print(f"{c['secs']:.1f} {c['cls']}.{c['name']}")


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def classes_of(listing: str) -> dict[str, str]:
    """`swift test list` lines are `Module.Class/test`; map each short class name to `Module.Class`."""
    out: dict[str, str] = {}
    for line in listing.splitlines():
        head = line.strip().split("/", 1)[0]
        if "." in head and " " not in head:
            out[head.rsplit(".", 1)[1]] = head
    return out


def plan(known: dict[str, str], shards: list[list[str]], serial: list[str]) -> tuple[list[list[str]], list[str]]:
    """Concurrent shards (catch-all first) and serial ones, as full class names. Raises on an unknown class."""
    named = [c for s in shards for c in s] + serial
    unknown = sorted(set(named) - set(known))
    if unknown:
        raise SystemExit(f"shards: the test bundle has no class {', '.join(unknown)}")
    rest = sorted(set(known) - set(named))
    groups = [rest] + shards
    return [[known[c] for c in g] for g in groups if g], [known[c] for c in serial]


def listed_tests(listing: str) -> set[tuple[str, str]]:
    """(short class, test) of every XCTest case in `swift test list`. swift-testing's entries end in `()`."""
    out = set()
    for line in listing.splitlines():
        head, _, test = line.strip().partition("/")
        if "." in head and test and " " not in head + test and "(" not in test:
            out.add((head.rsplit(".", 1)[1], test))
    return out


def never_ran(listed: set[tuple[str, str]], results: list[dict]) -> list[str]:
    """The listed tests no shard reported a case for, as `Class.test`."""
    ran = {(c["cls"].rsplit(".", 1)[-1], c["name"]) for r in results for c in r["cases"]}
    return [f"{cls}.{name}" for cls, name in sorted(listed - ran)]


def total_line(results: list[dict]) -> str:
    """One XCTest summary line for the whole suite, out of the shards' own."""
    banners = [r["banner"] for r in results if r["banner"]]
    n, k, f = (sum(b[key] for b in banners) for key in ("executed", "skipped", "failures"))
    return f"Executed {n} tests, with {k} tests skipped and {f} failures"


def shard_command(bundle: Path, classes: list[str], platform: str = sys.platform) -> list[str]:
    """Run `classes` (`Module.Class`) of a built test bundle. Linux's bundle is an executable taking the list."""
    if platform == "darwin":
        return ["xcrun", "xctest", "-XCTest", ",".join(classes), str(bundle)]
    return [str(bundle), ",".join(classes)]


def pick_bundle(bin_dir: Path, name: str | None) -> Path:
    """The test bundle in `bin_dir`. Raises when `name` is not there, or without one when there is not exactly one."""
    found = sorted([*bin_dir.glob("*.xctest"), *bin_dir.glob("*-test-runner")])
    if name:
        found = [b for b in found if name in (b.name, b.stem)]
    if len(found) != 1:
        what = f"no test bundle {name}" if name else "no test bundle" if not found else (
            f"more than one test bundle ({', '.join(b.name for b in found)}): say which with --bundle")
        raise SystemExit(f"shards: {what} in {bin_dir}")
    return found[0]


# SwiftPM reuses a stale build plan when a file is added to a local dependency (task #985).
SWIFTPM_FLAGS = ["--disable-build-manifest-caching"]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--package-path")
    ap.add_argument("--scratch-path", help="SwiftPM's build folder")
    ap.add_argument("--bundle", help="name of the test bundle to run, without .xctest")
    ap.add_argument("--verbose", action="store_true", help="build with --verbose (the log then names what was compiled)")
    ap.add_argument("--junit", required=True)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--shard", action="append", default=[], help="comma-separated classes run together")
    ap.add_argument("--serial-shard", action="append", default=[], help="one class, run alone afterwards")
    ap.add_argument("--parse-only", help="parse this xctest log instead of running anything")
    ap.add_argument("--slowest", type=int, default=15, help="print this many slowest tests at the end (0: none)")
    ap.add_argument("--silence-limit", type=float, default=SILENCE_LIMIT,
                    help="kill a shard that prints nothing for this many seconds (0: never)")
    a = ap.parse_args(argv)
    # A piped stdout is block-buffered otherwise, and everything in the buffer is lost when the suite is killed.
    sys.stdout.reconfigure(line_buffering=True)
    out = Path(a.junit)

    if a.parse_only:
        r = parse_log(Path(a.parse_only).read_text())
        junit([r], out)
        print(f"shards: parsed {len(r['cases'])} cases, banner {r['banner']}")
        print_slowest([r], a.slowest)
        return 0 if r["banner"] and all(c["verdict"] != "failed" for c in r["cases"]) else 1

    if not a.package_path:
        ap.error("--package-path is required")
    where = ["--package-path", a.package_path]
    if a.scratch_path:
        where += ["--scratch-path", a.scratch_path]
    build = run(["swift", "build", *(["--verbose"] if a.verbose else []), *SWIFTPM_FLAGS, "--build-tests", *where])
    print(build.stdout, end="")
    if build.returncode:
        return 1
    bin_dir = run(["swift", "build", *SWIFTPM_FLAGS, "--build-tests", *where, "--show-bin-path"]).stdout.strip().splitlines()[-1]
    bundle = pick_bundle(Path(bin_dir), a.bundle)
    listing = run(["swift", "test", "list", *SWIFTPM_FLAGS, "--skip-build", *where])
    if listing.returncode:
        print(listing.stdout, file=sys.stderr)
        return 1
    concurrent, serial = plan(classes_of(listing.stdout), [s.split(",") for s in a.shard], a.serial_shard)

    lock = threading.Lock()

    def one(k_classes: tuple[int, list[str]]) -> dict:
        k, classes = k_classes
        return run_shard(k, shard_command(bundle, classes), a.silence_limit, lock)

    results: list[dict] = []
    with ThreadPoolExecutor(max_workers=max(1, a.workers)) as ex:
        results += list(ex.map(one, enumerate(concurrent)))
    for i, c in enumerate(serial):
        results.append(one((len(concurrent) + i, [c])))

    junit(results, out)
    print_slowest(results, a.slowest)
    bad = False
    for k, r in enumerate(results):
        if r["hung"]:
            print(f"shards: shard {k} hung and was killed: counted red", file=sys.stderr)
            bad = True
        elif r["banner"] is None or r["crashed"]:
            print(f"shards: shard {k} printed no summary or crashed: counted red", file=sys.stderr)
            bad = True
        bad = bad or any(c["verdict"] == "failed" for c in r["cases"])
    if missing := never_ran(listed_tests(listing.stdout), results):
        print(f"shards: {len(missing)} listed tests never ran: counted red: {', '.join(missing[:50])}", file=sys.stderr)
        bad = True
    total = sum(len(r["cases"]) for r in results)
    print(f"shards: {total} test cases in {len(results)} shards")
    print(total_line(results))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
