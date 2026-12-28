# 3965: pr-gate runs the Swift suites as class shards (shards.py), not `swift test --parallel`

## Measured

Green Linux runs 52066767993, 52069320878 and 52070556228, serial: daemon tests 36–41 s (399–400 tests, 3 skipped),
StarCore 208–221 s (2122–2125 tests, 15 skipped). About 4.3 minutes of tests, of which `MemoryMonitorTests` alone is 45 s.
The expected saving is about 2 minutes a run, mostly StarCore. That is an estimate, not a measurement.

## Decided

- **`.mason/scripts/shards.py`**, as MASON's own suites use. `swift test --parallel` prints no `Test Case … passed` lines
  and no `Executed N tests, with K tests skipped` total, which `prove-tests-ran.sh` and the per-class checks read.
- `MemoryMonitorTests` and `BackgroundExtractionSessionTests` each run alone, after the concurrent shards.
- 4 processes on the Linux runner, 3 on the smaller macOS one.
- A class that collides with another in a concurrent run goes into a `--serial-shard`; if a runner runs out of memory,
  lower `--workers`.
- On Linux, Swift 6.4's build system makes `<Target>-test-runner` executables instead of `<Package>PackageTests.xctest`
  (docs/decisions/3427-linux-swift-6-4-4.md), so `--bundle` names those there, and `--verbose` goes to the build for
  the warning check.
- A class named in no `--shard` runs in the catch-all shard. A class named in one and then removed or renamed fails the
  step with `the test bundle has no class`, so edit pr-gate.yml with it.
