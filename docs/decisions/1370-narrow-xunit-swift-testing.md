# 1370 — `--disable-swift-testing` in narrowed test commands

Context: in task #1365 run 8391 the narrowed test-StarCore run passed 157 XCTest cases but only
`.build/test-StarCore-swift-testing.xml` (0 tests) existed, so MASON reported the results file missing.
SwiftPM runs a swift-testing pass too and writes its results beside the XCTest file.

Decision: add `--disable-swift-testing` to the narrow_command of test-StarCore, test-daemon and test-StarCpp.
None of those packages has a swift-testing test (no `import Testing`, no `@Test`), so nothing is lost.
A failing XCTest still fails the run and appears in the xml.

Not verified in this session: the shell refuses swift test; the exit script runs it where allowed.
