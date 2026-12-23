# 3536: the daemon tests run on Windows as an env-gated subset

`stard` has Windows-only behaviour (file replace, stdio setup), and `swift test --package-path daemon` ran only on Linux and
macOS. The `windows` job of `.github/workflows/cli.yml` now runs part of the suite.

The whole suite cannot run there as it is: SwiftPM on Windows does not rename an executable target's `main` for the test
bundle ("duplicate symbol: main"), and many daemon test files are POSIX-only, while `swift test` compiles the whole target.

So `daemon/Package.swift` reads `STARD_TEST_LIBRARY`. When it is set, `stard` is a library without `@main` and the test
target compiles only the listed files (`FramingTests`, `LabelImageCacheTests`, `StdioTransportTests`). Unset, nothing changes.

- Only that test step may set the variable: with it set there is no `stard` program.
- **A new test of Windows-only behaviour has to be added to the list in `daemon/Package.swift`**, or it does not run there.
- Not chosen: splitting `stard` into a library target and a small executable. It would let the whole suite link on Windows
  (the POSIX-only tests would still need conditions) and is the longer-term follow-up.
- The job skips pull requests, so a red shows after the merge to `develop`. It also holds back `windows-e2e` and the release.
