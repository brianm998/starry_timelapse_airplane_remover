# 1464 — the pr-gate video tests run once, in the full StarCore run

Task #1467.

- **The "StarCore video tests" step is removed.** It was there only because the full Linux StarCore run crashed
  before reaching VideoConvertTests and VideoFrameSourceTests; #1458 fixed the crash, so they ran twice. This
  supersedes the filtered-step bullet of decision 1435.
- **Both classes stay checked.** "Prove tests ran" still names them, now against starcore-test.log. "StarCore tests"
  keeps `shell: bash`, so a failing or crashing run reds the job through the pipe into `tee`.
- **Not seen on CI.** No CI log was read for this change. The repository records that the full Linux run reached its
  end (docs/stages/s1448.md), not that both classes passed in it. The first GitHub pr-gate run is the proof. If a
  class does not run or only skips there, that run is red with
  `no test of VideoConvertTests passed in starcore-test.log` (or the same for VideoFrameSourceTests).
