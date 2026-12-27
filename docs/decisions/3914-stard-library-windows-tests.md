# 3914: stard is a library and a program, and a daemon test runs on Windows unless excluded

2026-12-26, task #4062. Replaces 3536.

On every platform `stard`'s code is the library `StardLib` (`daemon/Sources/stard`) and the program `stard` is
`daemon/Sources/stard-main/main.swift`. Tests import `StardLib`, so nothing is switched by an environment variable.

- Only the program imports and links StarDecisionTrees, and it passes the classifier registration to
  `StardProgram.run`. A library that imports it breaks SwiftPM's test discovery on Windows ("missing required module
  'StarDecisionTrees'"), so keep that import out of `StardLib`. A test that needs the classifiers cannot get them from
  `StardLib`.
- On Windows the test target builds every file except those in `testsNotBuiltHere` in `daemon/Package.swift`, each
  with its reason. **A new test runs on Windows without being listed**, so it has to compile there. For POSIX-only
  parts use `#if !os(Windows)` around the test, or the helpers in `TestTimeout.swift` (`forceKill`,
  `setTestEnvironment`, `builtStardPath`).
- The Windows job skips pull requests, so a red shows after the merge to `develop`, and it holds back `windows-e2e`
  and the release.
