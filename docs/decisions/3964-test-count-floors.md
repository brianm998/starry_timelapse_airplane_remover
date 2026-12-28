# 3964 — Test-count floors sit just under what runs

**Decision.** A minimum test count is about 98% of the tests a green run executed, and counts as stale when it is above
the real count or more than 5% under it (`scripts/ci/check_test_floors.py`).

**Why.** Floors of 1, and floors 15–40% under reality, let whole test classes vanish while the gate stayed green. Floors
set from static counts of test functions failed healthy runs (#1171), so only executed counts are used.

**Consequences.** Deleting more than about 2% of a suite's tests means lowering its floor in the same change. Suites of a
few tests have floor = count, so removing one does too. Nothing raises floors by itself: run the script to see which
have fallen behind. `pr-gate:` floors are compared with the log's "Executed N tests", which includes skips; the skip
ceilings bound those.
