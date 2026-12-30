# 4065: Windows builds with Swift 6.4.4

## Context

Linux moved to 6.4.4 (3427); Windows stayed on 6.1, so concurrency and Foundation fixes did not reach Windows users.

## Decision

- Every Windows Swift setup step uses 6.4.4. Change it together with the Linux steps and the `dt-*-swift*` cache keys.
  `StarDecisionTrees/cache_key.sh` hashes `swift --version` on Windows too.
- The MSVC 14.40 and Windows SDK 10.0.22621.0 pins stay, as does the OpenCV build made with them. A missing
  `$SDKROOT\usr\share` is now a warning.
- As on Linux, we fix what swiftbuild breaks rather than pass `--build-system native`: absolute paths in
  `StarCpp/Package.swift`, `--show-bin-path` in `release_windows.sh`, `--verbose` for the warning check (3533), and
  `scripts/swift-bin-link.sh` (a junction) for everything that looks in `<package>/.build/release`.
  `StarDaemonTests` and `GherkinTests` build with `-disable-cmo` on Windows: release cross-module optimization copies
  short test bodies into `<Target>-test-runner.exe`, which links only the test module, so the link misses `StardLib` or
  `StarGherkinKernel` symbols.
- swift-protobuf: every release build now resolves the pinned 1.44.0. The 1.37.0 floor stays so that an older local
  toolchain still resolves. This supersedes, for Windows, the 6.1 parts of 3427 and 3576.

## Seen only after landing (or a dry run of the workflows on the branch)

- `cli.yml`: the Windows job (build, smoke test, warning check, daemon tests and their floor) and `windows-e2e`.
- `kotlin-client.yml`: `windows-package` and its `windows-e2e`.
- `wgpu.yml`: the Windows job.
- `gherkin.yml`: both Windows legs.

Two things could not be checked without a Windows machine: that the action installs 6.4.4 and it builds with the
pinned MSVC and SDK, and what swiftbuild names the decision trees' static library (`release.sh` accepts
`libStarDecisionTrees.a` or `StarDecisionTrees.lib` and lists the directory if it finds neither).
