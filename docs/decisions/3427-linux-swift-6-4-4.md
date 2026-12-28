# 3427: Linux builds with Swift 6.4.4

## Context

Linux CI and releases used Swift 6.0, so concurrency and Foundation fixes did not reach Linux users.

## Decision

- Every Linux `setup-swift` step uses 6.4.4. Windows (6.1, compnerd) and macOS (Xcode) are unchanged.
- The `dt-linux-*` cache keys name the Swift version, and `StarDecisionTrees/cache_key.sh` hashes
  `swift --version` on Linux, so no `.swiftmodule` from an older compiler is reused. Change the version in the
  keys together with `swift-version`, and in the Linux cache prefix of `.github/scripts/already_proven.py`.
- Swift 6.4 defaults to the swiftbuild build system. `release_linux.sh` asks `--show-bin-path` for the products,
  accepts a `.resources` or `.bundle` resource directory (the .deb still installs `.resources`), and leaves
  `cli/.build/release` pointing at the products.
- swiftbuild runs the compiler from the repo root, not the package, so `StarCpp/Package.swift` gives its Linux
  OpenCV include and library paths as absolute paths (`cli` and `daemon` already did for the decision trees).
  We fix such paths rather than pass `--build-system native`, which is deprecated.

- swiftbuild prints no `Compiling` lines unless asked, so the pr-gate Linux job builds and tests with `--verbose`
  for the warning check (3533) to see what was compiled.

## Oldest supported Linux

The release is built on ubuntu-24.04 (glibc 2.39) in no container, so that is the supported floor, as before.
`release_linux.sh` reads the oldest glibc the binary can load with (`scripts/deb-glibc-floor.sh`), prints it as
`Requires libc6 >= x.y` and puts it in the .deb's `Depends`.

## Seen only after landing

MASON's CI runs the base branch's workflows, and the release jobs need the release-signing environment:

- `cli.yml` Linux job: the .deb build, its smoke test and the `Requires libc6 >=` line.
- `kotlin-client.yml` Linux job: the desktop .deb.
- The full Gherkin matrix (nightly), and `wgpu.yml` and `removal-measure.yml` when next run.
