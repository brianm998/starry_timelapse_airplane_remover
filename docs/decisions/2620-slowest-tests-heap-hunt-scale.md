# 2620 — Slowest tests list and heap-hunt scale 4 in MASON runs

The full-scale heap hunt (twelve 6000x4000 masks, three rounds) ran in every MASON StarCore test run. MASON runs now set `STAR_HEAP_HUNT_SCALE=4` (1500x1000 frames, 3 masks); CI's `swift test --package-path StarCore` sets nothing and keeps full scale.

`shards.py` already kept per-test times; it now prints the slowest N (default 15) so the log names them. Per-class `setUp` was measured as not the cost, so harnesses are unchanged. Recording `time=` in MASON's JUnit reader is a separate MASON task.
