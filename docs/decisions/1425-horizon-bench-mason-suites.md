# 1425 — MASON suites for horizon_test_bench

Task #1429. `horizon_test_bench/**` mapped to no suites, so its XCTests never ran before landing or in CI,
and an upstream API change could break it unnoticed. Task #1430 landed first with both suites, the
`horizon_test_bench/**` mapping and `Package.resolved` (docs/decisions/1426). This record extends it and
replaces its "Not mapped from StarCore, StarCpp or logging" point.

## Decisions

1. Two suites, `build-horizon_test_bench` and `test-horizon_test_bench`, both `remote = false` (the bench
   depends on StarCore, so it needs the linked OpenCV/StarDecisionTrees) and both with
   `STAR_USE_GPU_FOR_MERGE=0`. The build suite passes `--build-tests`.
2. `horizon_test_bench/**` builds and tests the bench. `logging/**`, `StarCpp/**` and `StarCore/**` build it
   (test code included) but do not run its tests. Other gates may select the bench's paths too (the horizon
   corpus gate, #1408), so the pipeline test pins only that these two are selected.
3. `test-horizon_test_bench` is in the landing batch tier. pr-gate is unchanged: the test step and the batch
   cover "before landing" without adding CI minutes. So no GitHub workflow runs the bench's tests.
4. `horizon_test_bench/Package.resolved` stays as #1430 committed it (the pins `trail_tools` has).
5. Both suites run `.mason/scripts/seed-swiftpm.sh horizon_test_bench` first and pass `--skip-update`.

## Why a resolved file alone is not enough offline

For a fresh `.build`, SwiftPM has no copy of the dependency repositories there and goes to the network to
fetch or update them; in a task session that fails with `transport 'https' not allowed` (task #1406). The
script copies the pinned repositories from `~/Library/Caches/org.swift.swiftpm/repositories` into
`.build/repositories` (same directory names), and with `--skip-update` SwiftPM then checks out from those.
A repository missing from the cache is left to SwiftPM, which works wherever https is allowed. SwiftPM calls
`--skip-update` deprecated; if a toolchain drops it, these two commands need its replacement.

## Not changed

Other packages' suites, `pipeline/src/starpipe/adapter_star.py` (starpipe still runs no bench check), and
product code.
