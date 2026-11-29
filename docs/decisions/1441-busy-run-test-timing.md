# 1441 — the busy-run test gets a wider hang window

Task #1459.

- Failure: CI got exit 75 (HUNG) from `test_busy_run_is_not_killed` in `pipeline/tests/test_xcodebuild_wrapper.py`.
- Cause, read from the code and not reproduced: the test used a 2 s window and a 1 CPU-second threshold. Bash's
  whole-second `SECONDS` can reach 2 after about 1 s of real time, and Linux `ps -o cputime=` reports whole seconds,
  so a busy shell just under 1 CPU second reads as 0. A starved runner widens the same gap.
- The test changes, not the script: with the defaults (600 s window, 10 s threshold) one second of rounding does
  not matter.
- The busy case now uses a 5 s window (first check after at least about 4 s of real time, so a 25% CPU share
  passes) and a 10 s busy loop that outlives it. No skip, no retry. The other tests keep `make()`'s 2 s window.
