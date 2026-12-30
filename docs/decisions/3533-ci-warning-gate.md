# 3533: CI fails on a new compiler warning in star's code

## Context

Warnings were cleared once (#259, #260) and came back, because nothing failed on them.

## Decision

- A script reads the logs of builds CI already runs. No extra builds, and no `-warnings-as-errors`, which would
  also stop local builds and would fail on the first warning rather than list them all.
- A warning counts when it names a file and line in the repository, outside build folders, fetched dependencies and
  vendored code (`opencv/`, `wgpu/`, `external_binaries/`, `StarCpp/Sources/kht/`, `StarCore/Sources/StarCoreSQLite/`).
  Linker and tool warnings with no line are ignored.
- Exceptions go in `scripts/ci/warnings-allow.txt`, one per file and message, each naming the task that removes it.
- One exception covers a whole directory: the Compose v1 UI test API, deprecated by the 1.13 upgrade and used in some
  thirty test files. Its migration changes how tests schedule coroutines, so it is a task of its own, and until then
  a new test written like its neighbours must not turn CI red.

## Why the logs checked come from real compiles

A cached build prints no warnings.

- SwiftPM and Xcode: hosted runners start with no `.build` or DerivedData, and no workflow caches either (only the
  prebuilt OpenCV, StarDecisionTrees and protoc).
- Gradle: the warm-up and test steps of pr-gate pass `--no-build-cache`.
- From Swift 6.4 the default build system (swiftbuild) names what it compiles only under `--verbose`, so the
  pr-gate Linux builds and tests pass it (docs/decisions/3427-linux-swift-6-4-4.md). A release build compiles whole
  modules and names each as `Compile X (arch)`, which the Windows builds print (#4657).
- `--must-compile` names the targets or Gradle tasks a log must show compiling. If caching is added later, the gate
  turns red instead of passing on an empty log.

## Where it runs

| Workflow | Compiles checked |
|---|---|
| pr-gate `linux` | cli, daemon, StarCore tests, daemon tests |
| pr-gate `macos` | cli, daemon, StarCore tests |
| pr-gate `desktop` (Linux, Windows) | main, test and Gherkin Kotlin |
| gherkin.yml macOS smoke | cli tests, mac gui |
| gherkin.yml Windows desktop | stard |
| cli.yml Windows (not on a release) | cli |

Not gated: the macOS daemon and gui unit test targets on hosted runners, `trail_tools`, `removal_tools`, the test
bench, the decision tree generator, and StarDecisionTrees when it comes from its cache.
