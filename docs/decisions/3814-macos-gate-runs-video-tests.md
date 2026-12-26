# 3814: the macOS gate runs the video tests

2026-12-26, task #4140.

pr-gate's macOS job downloads star's own ffmpeg and runs the video tests, instead of raising the skip ceiling each
time a video test is added. Raising it would only postpone the next red and leave those tests unrun on macOS in CI.
The cost is one more job in the gate (a cache hit uses no macOS runner) and a longer macOS test step.
