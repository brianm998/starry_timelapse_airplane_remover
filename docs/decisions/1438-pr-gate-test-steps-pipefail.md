# 1438 — pr-gate test steps run with pipefail, and the Linux crash that exposed

## pipefail

- **Cause.** A step with no `shell:` runs under `bash -e {0}`, without pipefail, so `swift test ... | tee` passed
  whatever the tests did. Only a build failure was caught, by the "at least one test ran" check.
- **Per step.** Each such step sets `shell: bash`, as `wgpu.yml` does. Rejected: `defaults.run.shell` on the job,
  which changes every other step and is easy to miss when a step is copied to another workflow.
- **Skip without ffmpeg.** `CancellableFFmpegTests` throw `XCTSkip` where `external_binaries/bin/ffmpeg` is
  absent, as the export end-to-end tests do. Rejected here: fetching ffmpeg in the CI job.

## One-character paths on Linux

- **Cause.** swift-corelibs Foundation 6.0.3 traps in `String._startOfLastPathComponent` unless the string has more
  than one character. `NSString.deletingLastPathComponent` of `"a"` reaches it and the process dies with SIGILL.
- **Fix in the product.** `String.pathLastComponent`, `pathDeletingLastComponent`, `pathFileExtension` and
  `pathDeletingExtension` answer the short strings as Darwin does and ask Foundation about the rest. A one-letter
  relative directory reaches the same trap from a user's command line. Rejected: renaming the frames in the test,
  which leaves the trap; and moving CI to a newer Swift, which leaves it in builds made with 6.0.
- **All four properties.** Only the parent folder was seen to crash. The other three share the same helper in
  Foundation or are one change from it, so none of them is left to be found one run at a time.

## URL comparisons in StarResourcesTests

- **Compare paths in the test.** The seven failures differ only by a trailing slash, and nothing in the product
  compares these URLs with `==` (the search order de-duplicates by `path`). Rejected: normalizing the URLs in
  `StarResources`, which changes shipped code to suit a test; and skipping the tests on Linux, where the
  `share/star` layout they cover is the one the .deb installs.
