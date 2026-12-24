import os, time, shutil, subprocess, tempfile, unittest, pathlib

SRC = pathlib.Path(__file__).resolve().parent.parent / "run_eval.sh"

STUB = r'''#!/bin/bash
echo "$*" >> "$STUB_LOG"
case "$*" in
  *--version*) echo "stub swift 1"; exit 0;;
  *--show-bin-path*) echo "$STUB_BIN"; exit 0;;
esac
pkg=""; prev=""
for a in "$@"; do [ "$prev" = "--package-path" ] && pkg="$a"; prev="$a"; done
stale="error: file '/x/ImageAligner.h' has been modified since the module file '/x/StarCpp.pcm' was built: size changed"
[ "$STUB_FAIL" = other ] && { mkdir -p "$pkg/.build"; touch "$pkg/.build/kept"; echo "error: missing argument" >&2; exit 65; }
[ "$STUB_FAIL" = always ] && { echo "$stale" >&2; exit 1; }
[ -e "$pkg/.build/stale" ] && { echo "$stale" >&2; exit 1; }
if [ -n "$pkg" ]; then
  if [ ! -f "$STUB_STAMP" ] || [ -n "$(find "$pkg/.." -type f -newer "$STUB_STAMP" 2>/dev/null | head -1)" ]; then echo compile >> "$STUB_LOG"; fi
fi
touch "$STUB_STAMP"
'''
BENCH = '#!/bin/bash\necho "SRCDIR=$STAR_BENCH_SOURCE_DIR" >> "$STUB_LOG"\nwhile [ $# -gt 0 ]; do [ "$1" = "--out" ] && mkdir -p "$2"; shift; done\n'


class RunEval(unittest.TestCase):
    def setUp(self):
        self.t = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        repo = self.t / "repo"
        (repo / "horizon_corpus").mkdir(parents=True)
        shutil.copy(SRC, repo / "horizon_corpus" / "run_eval.sh")
        for d in ("horizon_test_bench", "StarCore", "StarCpp", "logging"):
            (repo / d).mkdir()
            (repo / d / "a.swift").write_text(d)
        (repo / "horizon_test_bench" / "Package.resolved").write_text("{}")
        self.repo = repo
        bindir = self.t / "stubbin"
        bindir.mkdir()
        (bindir / "swift").write_text(STUB)
        (bindir / "swift").chmod(0o755)
        self.bin = self.t / "bench"
        self.bin.mkdir()
        (self.bin / "horizon_test_bench").write_text(BENCH)
        (self.bin / "horizon_test_bench").chmod(0o755)
        self.log = self.t / "log"
        self.cache = self.t / "cache"
        self.env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", HOME=str(self.t),
                        STAR_BUILD_CACHE=str(self.cache), STUB_LOG=str(self.log), STUB_BIN=str(self.bin),
                        STUB_STAMP=str(self.t / "stamp"))

    def run_eval(self, returncode=0, **extra):
        env = dict(self.env, **extra)
        r = subprocess.run(["bash", str(self.repo / "horizon_corpus" / "run_eval.sh"), str(self.t / "out")],
                           env=env, capture_output=True, text=True)
        self.assertEqual(r.returncode, returncode, r.stderr)
        return r

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def tree(self):
        return next((self.cache / "horizon-corpus").glob("*/tree"))

    def builds(self):
        return [c for c in self.calls() if c.startswith("build ") and "--show-bin-path" not in c]

    def bench_ran(self):
        return any(c.startswith("SRCDIR=") for c in self.calls())

    def test_stale_module_is_rebuilt_from_clean(self):
        self.run_eval()
        stale = self.tree() / "horizon_test_bench" / ".build" / "stale"
        stale.parent.mkdir(exist_ok=True)
        stale.touch()
        self.log.write_text("")
        r = self.run_eval()
        self.assertFalse(stale.exists())
        self.assertEqual(r.stderr.count("warning"), 1)
        self.assertEqual(len(self.builds()), 2)
        self.assertTrue(self.bench_ran())

    def test_unrelated_failure_is_not_retried(self):
        self.run_eval(returncode=65, STUB_FAIL="other")
        self.assertEqual(len(self.builds()), 1)
        self.assertTrue((self.tree() / "horizon_test_bench" / ".build" / "kept").exists())
        self.assertFalse(self.bench_ran())

    def test_persistent_stale_module_is_retried_once(self):
        self.run_eval(returncode=1, STUB_FAIL="always")
        self.assertEqual(len(self.builds()), 2)
        self.assertFalse(self.bench_ran())

    def test_identical_second_run_compiles_nothing(self):
        self.run_eval()
        self.assertIn("compile", self.calls())  # first run: new tree
        self.log.write_text("")
        (self.t / "stamp").touch()
        self.run_eval()
        self.assertNotIn("compile", self.calls())
        self.assertTrue(any(str(self.tree()) in c for c in self.calls()))

    def test_bench_asks_git_about_the_worktree(self):
        self.run_eval()
        self.assertIn("SRCDIR=%s" % (self.repo / "horizon_test_bench" / "Sources"), self.calls())

    def test_changed_source_is_synced(self):
        self.run_eval()
        self.log.write_text("")
        (self.t / "stamp").touch()
        time.sleep(1.1)
        (self.repo / "StarCore" / "a.swift").write_text("changed")
        self.run_eval()
        self.assertEqual((self.tree() / "StarCore" / "a.swift").read_text(), "changed")
        self.assertIn("compile", self.calls())

    def test_unwritable_cache_builds_in_worktree(self):
        blocker = self.t / "file"
        blocker.write_text("x")
        r = self.run_eval(STAR_BUILD_CACHE=str(blocker / "sub"))
        self.assertEqual(r.stderr.count("warning"), 1)
        self.assertIn("--package-path horizon_test_bench", "\n".join(self.calls()))

    def test_held_lock_falls_back(self):
        self.run_eval()
        key = next((self.cache / "horizon-corpus").glob("*/")).name
        (self.cache / "horizon-corpus" / (key + ".lock")).mkdir()
        self.log.write_text("")
        r = self.run_eval(STAR_BUILD_CACHE_LOCK_WAIT_S="1")
        self.assertEqual(r.stderr.count("warning"), 1)
        self.assertIn("--package-path horizon_test_bench", "\n".join(self.calls()))

    def test_prune_keeps_four(self):
        root = self.cache / "horizon-corpus"
        for i in range(5):
            (root / f"old{i}").mkdir(parents=True)
            os.utime(root / f"old{i}", (1000 + i, 1000 + i))
        self.run_eval()
        dirs = [p.name for p in root.iterdir() if p.is_dir() and not p.name.endswith(".lock")]
        self.assertEqual(len(dirs), 4)
        self.assertNotIn("old0", dirs)
        self.assertNotIn("old1", dirs)


if __name__ == "__main__":
    unittest.main()
