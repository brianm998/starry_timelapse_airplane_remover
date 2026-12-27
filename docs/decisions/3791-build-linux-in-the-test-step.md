# 3791 — The test step compiles cli and daemon on Linux

## Problem
No test-step suite built for Linux, so a Linux-only compile error first showed in landing CI's Linux job (#3597,
batch #2257) and stopped landing for everyone.

## Decision
- Suite `build-linux` (`runs_on = "ubuntu-24.04"`) runs `swift build` for `cli` and `daemon`. Compile only; the Linux
  tests stay in `pr-gate.yml`.
- The impact map selects it for `Sources/**/*.swift` and `Package.swift` of `logging`, `StarCpp`, `StarCore`, `cli` and
  `daemon`. Not for their tests (not compiled), C++ sources, `star-desktop` or docs. As with any suite, a path the map
  does not name at all still selects it.
- `mason-run.yml` sets up Linux only for the label `ubuntu-24.04`, so the `ubuntu-latest` Python checks stay quick.
  Swift 6.0 and the OpenCV and StarDecisionTrees cache keys are pr-gate's: change them in both.

## Time added
From pr-gate's Linux job in run 51867915652 (develop, caches warm): 5 min 11 s from checkout to the end of the daemon
build (cli 110 s, daemon 141 s). That is under the 10 minute limit, so both are built. It is a GitHub run beside the
other suites, so a test step grows by at most this plus the wait for a runner. A cold StarDecisionTrees or OpenCV build
costs more and is not measured.

## Limit
A Linux-only error in C++ or in test code still first shows in landing CI.
