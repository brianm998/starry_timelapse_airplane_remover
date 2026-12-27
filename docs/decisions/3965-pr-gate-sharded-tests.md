# 3965: pr-gate runs the Swift suites as class shards (shards.py), not `swift test --parallel`

## Measured

Green Linux runs 52066767993, 52069320878 and 52070556228, serial: daemon tests 36–41 s (399–400 tests, 3 skipped),
StarCore 208–221 s (2122–2125 tests, 15 skipped). About 4.3 minutes of tests, of which `MemoryMonitorTests` alone is 45 s.
The expected saving is about 2 minutes a run, mostly StarCore. That is an estimate, not a measurement.

## Decided

- **`.mason/scripts/shards.py`**, as MASON's own suites use. `swift test --parallel` prints no `Test Case … passed` lines
  and no `Executed N tests, with K tests skipped` total, which `prove-tests-ran.sh` and the per-class checks read.
- `MemoryMonitorTests` and `BackgroundExtractionSessionTests` each run alone, after the concurrent shards.
- `HorizonSubmissionUploaderTests` runs alone too. In the first of three sharded runs (52154975719, Linux) its
  `testTheStreamOfEveryUploadEndsWhenNoneIsActive` hung for 420 s in a concurrent shard. The cause is not known: it had
  passed in the serial runs looked at, the shards share no folder or port it uses, and there was no stack. Running it
  alone takes away the one difference found, the load of the other processes. The test now reports where it stops, and
  `shards.py` dumps a hung shard's stacks with `lldb` on Linux.
- 4 processes on the Linux runner, 3 on the smaller macOS one.
- A class that collides with another in a concurrent run goes into a `--serial-shard`; if a runner runs out of memory,
  lower `--workers`.
- A class named in no `--shard` runs in the catch-all shard. A class named in one and then removed or renamed fails the
  step with `the test bundle has no class`, so edit pr-gate.yml with it.
