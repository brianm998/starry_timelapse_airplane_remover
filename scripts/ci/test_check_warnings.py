#!/usr/bin/env python3
"""Tests for check_warnings.py on small sample logs: python3 scripts/ci/test_check_warnings.py"""
import contextlib
import io
import os
import tempfile
import unittest

import check_warnings

MAC = "/Users/runner/work/star/star"
LINUX = "/home/runner/work/star/star"
WINDOWS = "D:\\a\\star\\star"


class CheckWarningsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def write(self, name, text, encoding="utf-8"):
        path = os.path.join(self.dir.name, name)
        with open(path, "w", encoding=encoding) as f:
            f.write(text)
        return path

    def run_check(self, root, log, allow="", must=(), encoding="utf-8"):
        args = ["--repo-root", root, "--allow", self.write("allow.txt", allow)]
        for name in must:
            args += ["--must-compile", name]
        args.append(self.write("build.log", log, encoding))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = check_warnings.main(args)
        return code, out.getvalue()

    def assert_fails_naming(self, root, log, path, line, message):
        code, out = self.run_check(root, log)
        self.assertEqual(code, 1, out)
        self.assertIn(f"::error file={path},line={line}::{message}", out)
        self.assertIn(f"  {path}:{line}: {message}", out)

    # ─── one new warning fails and is named ─────────

    def test_macos_swift(self):
        warning = f"{MAC}/gui/star/RightPanel.swift:12:5: warning: unused variable 'x'\n"
        # Swift repeats the line and adds a snippet; it is still one warning.
        log = warning + "12 |     let x = 1\n   |     `- warning: unused variable 'x'\n" + warning
        self.assert_fails_naming(MAC, log, "gui/star/RightPanel.swift", 12, "unused variable 'x'")
        self.assertIn("1 new compiler warning(s)", self.run_check(MAC, log)[1])

    def test_linux_swift_with_job_log_timestamp(self):
        log = (f"2026-12-23T05:39:00.1234567Z {LINUX}/daemon/Sources/stard/Dispatcher.swift:147:17: "
               "warning: no 'async' operations occur within 'await' expression\n")
        self.assert_fails_naming(LINUX, log, "daemon/Sources/stard/Dispatcher.swift", 147,
                                 "no 'async' operations occur within 'await' expression")

    def test_windows_swift(self):
        log = f"{WINDOWS}\\daemon\\Sources\\stard\\Stard.swift:9:3: warning: 'freopen' is deprecated\r\n"
        self.assert_fails_naming(WINDOWS, log, "daemon/Sources/stard/Stard.swift", 9, "'freopen' is deprecated")

    def test_windows_msvc(self):
        log = f"d:\\a\\star\\star\\StarCpp\\Sources\\StarCpp\\Merge.cpp(88,14): warning C4267: possible loss of data\n"
        self.assert_fails_naming(WINDOWS, log, "StarCpp/Sources/StarCpp/Merge.cpp", 88, "C4267: possible loss of data")

    def test_windows_utf16_log(self):
        log = f"{WINDOWS}\\cli\\Sources\\star\\Main.swift:1:1: warning: odd\n"
        code, out = self.run_check(WINDOWS, log, encoding="utf-16")
        self.assertEqual(code, 1, out)
        self.assertIn("cli/Sources/star/Main.swift", out)

    def test_gradle_kotlin(self):
        for root, uri in ((LINUX, "file://" + LINUX), (WINDOWS, "file:///D:/a/star/star")):
            log = f"w: {uri}/star-desktop/src/main/kotlin/App.kt:10:44 'fun old()' is deprecated.\n"
            self.assert_fails_naming(root, log, "star-desktop/src/main/kotlin/App.kt", 10,
                                     "'fun old()' is deprecated.")

    def test_javac(self):
        log = f"{LINUX}/star-desktop/src/main/java/A.java:4: warning: [deprecation] old\n"
        self.assert_fails_naming(LINUX, log, "star-desktop/src/main/java/A.java", 4, "[deprecation] old")

    # ─── what is not star's passes ─────────

    def test_dependencies_build_folders_vendored_code_and_fileless_lines_pass(self):
        log = "\n".join([
            "/opt/homebrew/include/eigen3/Eigen/Core:3:1: warning: eigen",
            "C:\\eigen3\\Eigen\\src\\Core.h(12): warning C4127: constant",
            f"{LINUX}/cli/.build/checkouts/swift-argument-parser/Sources/A.swift:1:1: warning: dep",
            f"{LINUX}/star-desktop/build/generated/source/A.java:1: warning: generated",
            f"{LINUX}/opencv/opencv/modules/core/src/a.cpp:5:2: warning: vendored",
            f"{LINUX}/StarCpp/Sources/kht/kht.cpp:5:2: warning: vendored",
            f"{LINUX}/cli/.build/x/../../../opencv/include/a.hpp:5:2: warning: vendored",
            f"warning: {LINUX}/StarDecisionTrees/.build/ModuleCache/Foundation.pcm: No such file or directory",
            "warning: 'semaphore': skipping cache due to an error",
            "/usr/lib/libFoundation.a(Data.swift.o):x.o:function y:(.text+0x22f1): warning: mktemp",
            "w: Detected multiple Kotlin daemon sessions",
        ])
        code, out = self.run_check(LINUX, log)
        self.assertEqual(code, 0, out)

    def test_allow_list_is_per_file(self):
        allow = "# comment\nstar-desktop/A.kt | painterResource | #3640\n"
        line = "w: file://{}/star-desktop/{}:1:1 'fun painterResource()' is deprecated.\n"
        code, out = self.run_check(LINUX, line.format(LINUX, "A.kt"), allow)
        self.assertEqual(code, 0, out)
        self.assertIn("1 allow-listed", out)
        code, out = self.run_check(LINUX, line.format(LINUX, "B.kt"), allow)
        self.assertEqual(code, 1, out)
        self.assertIn("star-desktop/B.kt", out)

    def test_shipped_allow_list_parses_and_names_its_task(self):
        entries = check_warnings.read_allow(check_warnings.DEFAULT_ALLOW)
        root = os.path.join(os.path.dirname(__file__), "..", "..")
        for path, _ in entries:
            exists = os.path.isdir if path.endswith("/") else os.path.isfile
            self.assertTrue(exists(os.path.join(root, path)), path)

    def test_allow_directory_covers_only_what_is_below_it(self):
        allow = "star-desktop/src/test/ | fun runComposeUiTest( | a task\n"
        line = "w: file://{}/star-desktop/src/{}:1:1 'fun {}(x: Int): Unit' is deprecated.\n"
        code, out = self.run_check(LINUX, line.format(LINUX, "test/a/New.kt", "runComposeUiTest"), allow)
        self.assertEqual(code, 0, out)
        for path, name in (("main/A.kt", "runComposeUiTest"), ("testImpact/A.kt", "runComposeUiTest"),
                           ("test/a/New.kt", "other")):
            code, out = self.run_check(LINUX, line.format(LINUX, path, name), allow)
            self.assertEqual(code, 1, out)

    def test_malformed_allow_line_fails(self):
        with self.assertRaises(SystemExit):
            self.run_check(LINUX, "ok\n", "only a path\n")

    # ─── a log that compiled nothing proves nothing ─────────

    def test_swiftpm_compile_evidence(self):
        for log in ("[1/9] Compiling StarCore Config.swift\n", "[123/196] Emitting module StarCore\n"):
            self.assertEqual(self.run_check(LINUX, log, must=["StarCore"])[0], 0, log)
        log = "[1/9] Compiling StarCoreTests A.swift\nBuild complete!\n"
        code, out = self.run_check(LINUX, log, must=["StarCore"])
        self.assertEqual(code, 1)
        self.assertIn("StarCore was compiled", out)

    def test_swiftbuild_compile_evidence(self):
        self.assertEqual(self.run_check(LINUX, "Emitting module for StarCore\n", must=["StarCore"])[0], 0)
        # A progress line or a product's name is not a compile: without --verbose there is no proof.
        for log in ("[95 / 155] StarCore\n", "[9 / 9] StarCore-product\n", "Emitting module for StarCoreTests\n"):
            self.assertEqual(self.run_check(LINUX, log, must=["StarCore"])[0], 1, log)

    def test_swiftbuild_release_compile_evidence(self):
        self.assertEqual(self.run_check(LINUX, "Compile StarCore (x86_64)\n", must=["StarCore"])[0], 0)
        # Planning is not compiling, and neither is a C++ file or another module with a similar name.
        for log in ("Planning Swift module StarCore (x86_64)\n", "Compile StarCore.cpp (x86_64)\n",
                    "Compile StarCoreTests (x86_64)\n"):
            self.assertEqual(self.run_check(LINUX, log, must=["StarCore"])[0], 1, log)

    def test_xcode_compile_evidence(self):
        line = "SwiftCompile normal arm64 Compiling\\ A.swift /x/A.swift (in target '{}' from project 'star')\n"
        self.assertEqual(self.run_check(MAC, line.format("Star"), must=["Star"])[0], 0)
        self.assertEqual(self.run_check(MAC, line.format("starTests"), must=["Star"])[0], 1)

    def test_gradle_task_must_have_run(self):
        self.assertEqual(self.run_check(LINUX, "> Task :compileKotlin\n", must=[":compileKotlin"])[0], 0)
        for state in (" UP-TO-DATE", " FROM-CACHE", " SKIPPED", " NO-SOURCE"):
            log = f"> Task :compileKotlin{state}\n"
            self.assertEqual(self.run_check(LINUX, log, must=[":compileKotlin"])[0], 1, state)

    def test_missing_or_empty_log_fails(self):
        self.assertEqual(self.run_check(LINUX, "")[0], 1)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = check_warnings.main(["--repo-root", LINUX, os.path.join(self.dir.name, "none.log")])
        self.assertEqual(code, 1)
        self.assertIn("cannot read", out.getvalue())


if __name__ == "__main__":
    unittest.main()
