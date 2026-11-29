# 1426 — Suites for horizon_test_bench

- **Cause.** The impact map sent `horizon_test_bench/**` to no suites and no suite named the package, so
  its tests were never run by the pipeline.
- **Suites.** `build-horizon_test_bench` and `test-horizon_test_bench`, in `[step.test].suites`, local only
  (the package reaches StarCpp through StarCore) and on the CPU merge. The test suite has a floor of 47.
  No narrow command: the suite is small and runs whole.
- **One glob.** The whole `horizon_test_bench/**` selects both: `testCommittedManifestIsConsistent` reads
  `corpus/manifest.json`. `relay/` and the Python script select them needlessly; accepted, since the map is
  a union and narrower globs would need explicit empty entries for the rest.
- **Not mapped from StarCore, StarCpp or logging.** The other tool packages are not either. So a StarCore
  API change can still break the bench until a bench task runs it. Replaced by decision 1425 (task #1429).
- **No CI job.** Nothing is added under `.github/`.
