# 3799: the desktop client's real-engine tests are a MASON suite

Decision: `test-desktop-interop` runs `InteropIntegrationTest` against a release stard, in a task's test step, when the
change reaches stard, the protocol or the client's engine code. It is not a workflow job (owner's choice).

- The class only: `test-desktop` already runs the rest, and there the class is now reported as skipped.
- The sequence is a scratch copy of `test_data/test_a7sii_10` (19 frames, in the repository, so no fetch).
- CPU merge (`STAR_USE_GPU_FOR_MERGE=0`).
- `min_tests` counts executed tests, so a run that skips them all is red.
- Not in `landing.toml`'s batch tier: it is long, and a wire change selects it in its own task's test step.
  Add it there if a union of tasks ever breaks the wire.
- StarCore changes do not select it: its behaviour has its own suites, and this one is about the wire.

Undo: remove the suite, its impact entries and `.mason/scripts/desktop-interop.sh`.
