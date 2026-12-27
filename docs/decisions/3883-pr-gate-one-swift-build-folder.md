# 3883: pr-gate's Linux job uses one Swift build folder and caches no `.build`

## Measured

Linux job logs of runs 52038419185 and 52059437300 (times in seconds):

| step | run 1 | run 2 | StarCore compiled |
|---|---|---|---|
| `swift build` cli | 83 | 66 | yes |
| `swift build` daemon | 108 | 90 | yes, again |
| `swift test` StarCore, build part | 116 | 95 | yes, again |
| `swift test` daemon, build part | 36 | 31 | no: it reused `daemon/.build` |

The expected saving is about 2 minutes a run. That is an estimate from these numbers, not a measurement.

## Decided

- **One scratch folder, `daemon/.build`**, for all four SwiftPM calls. It must be that folder: the daemon tests run
  `daemon/.build/debug/stard`, found by `#filePath`.
- "The daemon package as the single root" is not possible: SwiftPM does not run a dependency's tests from a root package.
- **`--disable-build-manifest-caching` on each call.** Without it, `swift build --build-tests --package-path StarCore`
  into the daemon's folder finished in 0.33 s having built nothing (the daemon's plan was reused).
- **Daemon tests before StarCore tests.** StarCore's package graph has no swift-argument-parser or swift-protobuf, so
  resolving it in the shared folder can drop their checkouts.
- **No `actions/cache` of any `.build`**, although the task asked for the build to be reused between runs. The repository
  is nearly at GitHub's 10 GB cache limit; a fresh checkout has new file times and inodes, so SwiftPM's incremental reuse
  is unreliable; and a warm cache prints no compile lines, which the warning gate's `--must-compile` rejects
  (decision 3533). With no cache, every file is compiled once per run and every warning is printed in one of the four logs.

The macOS job is unchanged.
