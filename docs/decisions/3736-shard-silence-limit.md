# 3736 — A silent test shard is killed after 420 s

Task #3963. A hung XCTest shard used to end as a suite killed at its time limit, with nothing printed by
that shard and no test named.

Decision:

- `.mason/scripts/shards.py` prints each shard's lines as they arrive.
- A shard that prints nothing for `--silence-limit` seconds (default **420**, 0 disables) is sampled, killed
  with its descendants and counted red.
- The last test that started and has no verdict is written into the JUnit file as **failed**
  (`hung: no output for N s`, or `crashed while running` for a crash), so the suite's report names it.

Why silence and not a time limit per shard or per test: a shard's total time varies with the machine and grows
with the tests, while a healthy one prints a line at every test start and end. 420 s fits inside the 30 min
suite limit, is under masond's 15 min silent kill, and leaves wide room above the slowest test. Time a shard
spends stopped (masond pauses jobs for heat) does not count.

A hang that starts later than 7 min before the suite's time limit is still cut off by that limit; the streamed
log then shows the last started test.
