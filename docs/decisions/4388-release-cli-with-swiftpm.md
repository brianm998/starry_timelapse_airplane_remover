# 4388 — The released macOS cli is built with SwiftPM

Decision: `cli/release.sh` builds the macOS cli with `swift build -c release`, the package build CI tests, once for
arm64 and once for x86_64, and joins the two with `lipo`. `cli/star.xcodeproj` is gone.

Why: the project was a second build definition that nothing tested (Swift 5 language mode, `-ld_classic`, the
sources listed by hand), so users got a binary unlike the tested one.

- One `swift build` per architecture, each with its own `--scratch-path`, so each slice is the single-architecture
  build the tests run.
- The script fails if a slice is missing, or if the binary depends on a library outside `/usr/lib` and `/System`
  (an `@rpath` Swift back-deployment library would be in no user's package).
- Signing is unchanged: hardened runtime, no entitlements, a secure timestamp with the real identity.
