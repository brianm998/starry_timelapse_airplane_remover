# 1908 — build-gui Debug StarDecisionTrees cache

Context: build-gui timed out at 1800 s on macos-26 because the Debug StarDecisionTrees library was rebuilt every run.

Decision: (1) actions/cache restores files with their old mtimes after checkout wrote fresh sources, so the script's `find -newer` always saw stale sources. In CI the script now trusts the restored library, since the key hashes exactly the sources it checks. (2) `actions/cache` saves only in a post step of a green job; the debug cache is now restored and saved separately, the save running `always()` on a miss. No restore-keys prefix: a stale library is useless. (3) The suite limit is `timeout = "45m"`.

Consequences: branch-scoped caches (mason/run/* read only their own branch and develop) still need one develop-side save to be shared; with the always-save a cold run warms its own branch. The "pass_regex matched but recorded as a timeout red" judging is MASON's and was filed as a proposal.
