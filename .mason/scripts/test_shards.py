# SPDX-License-Identifier: GPL-3.0-or-later
"""Tests of shards.py's shard runner, with small Python children as fake shards. No Swift build."""

import os
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import shards  # noqa: E402

STARTED = "Test Case '-[M.FakeTests testHangs]' started."
DONE = "Test Case '-[M.FakeTests testHangs]' passed (0.001 seconds)."
BANNER = "\t Executed 1 test, with 0 failures (0 unexpected) in 0.001 (0.001) seconds"

# The limit is far above a child's start-up time, even on a loaded machine.
LIMIT = 3.0


def alive(pid: int) -> bool:
    state = shards.process_table().get(pid, (0, "Z", ""))[1]
    return "Z" not in state


class RunShardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.lines: list[str] = []
        self.sampled: list[int] = []

    def shard(self, body: str, limit: float = LIMIT, emit=None, sampler=None, drain: float = 10.0) -> dict:
        def fake_sample(pid):
            self.sampled.append(pid)
            return "fake call graph"

        cmd = [sys.executable, "-c", "import os, signal, subprocess, sys, time\n" + body]
        return shards.run_shard(2, cmd, limit, threading.Lock(), tick=0.1, drain=drain,
                                sampler=sampler or fake_sample, emit=emit or self.lines.append)

    def test_a_line_is_printed_while_the_shard_runs(self):
        flag = self.dir / "seen"

        def emit(line):
            self.lines.append(line)
            if line == "[shard 2] first":
                flag.touch()

        # The child waits for the flag, so it can only finish if its first line was passed on while it ran.
        r = self.shard(f"""
print("first", flush=True)
while not os.path.exists({str(flag)!r}):
    time.sleep(0.05)
print({BANNER!r})
""", emit=emit)
        self.assertFalse(r["hung"])
        self.assertEqual(r["banner"]["executed"], 1)

    def test_unfinished_last_line_and_bad_bytes_are_kept(self):
        self.shard("sys.stdout.buffer.write(b'a\\xff\\nlast')")
        self.assertEqual(self.lines, ["[shard 2] a\ufffd", "[shard 2] last"])

    def test_a_silent_shard_is_killed_and_the_test_named(self):
        r = self.shard(f"""
print("noise then " + {STARTED!r}, flush=True)
time.sleep(600)
""")
        self.assertTrue(r["hung"])
        self.assertEqual(len(self.sampled), 1)
        self.assertFalse(alive(self.sampled[0]))
        output = "\n".join(self.lines)
        self.assertIn("still running: M.FakeTests testHangs", output)
        self.assertIn("[shard 2 sample] fake call graph", output)
        out = self.dir / "junit.xml"
        shards.junit([r], out)
        case = ElementTree.parse(out).find(".//testcase")
        self.assertEqual(case.get("name"), "testHangs")
        self.assertIn("hung: no output", case.find("failure").text)

    def test_a_hang_between_tests_is_hung_with_no_failed_case(self):
        r = self.shard(f"""
print("Test Suite 'FakeTests' started at now")
print({STARTED!r})
print({DONE!r}, flush=True)
time.sleep(600)
""")
        self.assertTrue(r["hung"])
        self.assertEqual([c["verdict"] for c in r["cases"]], ["passed"])
        self.assertIn("no test was running; last suite: Test Suite 'FakeTests'", "\n".join(self.lines))

    def test_a_failing_sampler_does_not_stop_the_kill(self):
        pids = []

        def broken(pid):
            pids.append(pid)
            raise OSError("no sample here")

        r = self.shard("time.sleep(600)", sampler=broken)
        self.assertTrue(r["hung"])
        self.assertFalse(alive(pids[0]))

    def test_the_grandchild_of_a_hung_shard_dies_too(self):
        r = self.shard("""
c = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(600)"])
print("grandchild", c.pid, flush=True)
time.sleep(600)
""")
        self.assertTrue(r["hung"])
        pid = int(next(line for line in self.lines if "] grandchild " in line).split()[-1])
        self.assertFalse(alive(pid))

    def test_a_held_pipe_does_not_block(self):
        start = time.monotonic()
        r = self.shard(f"""
c = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(600)"])
print("grandchild", c.pid)
print({BANNER!r}, flush=True)
time.sleep(1)
""", drain=1.0)
        self.assertLess(time.monotonic() - start, 60)
        self.assertFalse(r["hung"])
        self.assertFalse(r["crashed"])
        self.assertIn("still holds its output", "\n".join(self.lines))
        pid = int(next(line for line in self.lines if "] grandchild " in line).split()[-1])
        self.assertFalse(alive(pid))

    def test_a_chatty_shard_outlives_the_limit(self):
        r = self.shard(f"""
for i in range(10):
    print(i, flush=True)
    time.sleep(0.5)
print({BANNER!r})
""")
        self.assertFalse(r["hung"])
        self.assertFalse(r["crashed"])

    def test_a_stopped_shard_is_not_hung(self):
        def emit(line):
            self.lines.append(line)
            if line.startswith("[shard 2] pid "):
                threading.Timer(2 * LIMIT, os.kill, (int(line.split()[-1]), signal.SIGCONT)).start()

        start = time.monotonic()
        r = self.shard(f"""
print("pid", os.getpid(), flush=True)
os.kill(os.getpid(), signal.SIGSTOP)
print({BANNER!r})
""", emit=emit)
        self.assertGreater(time.monotonic() - start, LIMIT)
        self.assertFalse(r["hung"])
        self.assertEqual(r["banner"]["executed"], 1)

    def test_a_crash_names_the_running_test(self):
        r = self.shard(f"""
print({STARTED!r}, flush=True)
os.kill(os.getpid(), signal.SIGABRT)
""")
        self.assertTrue(r["crashed"])
        self.assertEqual(r["cases"][0]["msgs"], ["crashed while running"])


class PipeTests(unittest.TestCase):
    def test_lines_reach_a_pipe_before_the_run_ends(self):
        """main() makes a piped stdout line-buffered, so a kill at the suite's time limit loses nothing."""
        with tempfile.TemporaryDirectory() as tmp:
            code = f"""
import sys, time
sys.path.insert(0, {str(HERE)!r})
import shards
def build(cmd, **kw):
    print("building")
    time.sleep(600)
shards.run = build
shards.main(["--package-path", "x", "--junit", {tmp + "/j.xml"!r}])
"""
            p = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, text=True)
            timer = threading.Timer(30, p.kill)
            timer.start()
            try:
                self.assertEqual(p.stdout.readline(), "building\n")
            finally:
                timer.cancel()
                p.kill()
                p.wait()
                p.stdout.close()


class SampleTests(unittest.TestCase):
    @unittest.skipUnless(Path("/usr/bin/sample").exists(), "no /usr/bin/sample")
    def test_sample_prints_a_call_graph_without_the_images(self):
        p = subprocess.Popen(["/bin/sleep", "60"])
        try:
            text = shards.sample(p.pid)
        finally:
            p.kill()
            p.wait()
        self.assertIn("Call graph:", text)
        self.assertNotIn("Binary Images:", text)


if __name__ == "__main__":
    unittest.main()
