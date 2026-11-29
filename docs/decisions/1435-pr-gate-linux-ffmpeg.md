# 1435 — ffmpeg in the pr-gate Linux job

Task #1453.

- pr-gate.yml reuses ffmpeg-gpu.yml (`platforms: linux`), as gherkin.yml does, rather than building or installing
  another ffmpeg: the tests run what ships, and the cache is shared. A cold cache builds ffmpeg first, which can push
  pr-gate past its 30 minute target.
- The called linux matrix also starts the linux-arm64 job on an arm runner, whose steps are all skipped. It already
  does that for gherkin.yml and is left unchanged.
- A failed ffmpeg job skips `linux`, and so `macos`, as a failed OpenCV job does; the failed job reds the workflow.
- Most of these tests skip without ffmpeg, so the prove step names each class and wants a pass from it.
- The prove step also fails on a failed test of those classes. The test steps pipe to `tee` with no `shell: bash`, so
  GitHub runs them as `bash -e` without pipefail and a failing `swift test` does not red them, whatever the comment
  there says. Making them do so affects every test in the job and the macOS one, so it is filed separately.
- VideoConvertTests and VideoFrameSourceTests run again in a filtered step of their own, whose output is redirected so
  that its exit status counts. The full Linux StarCore run's process crashes before it reaches them (#1458), which left
  the prove step with nothing to read. Rejected: dropping the two classes from the prove step (they would be unchecked),
  and fixing the crash here (its own task). Once #1458 is fixed they run twice; the step can then be folded back.
- The macOS and desktop jobs are unchanged.
