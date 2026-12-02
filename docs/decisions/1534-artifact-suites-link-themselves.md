# 1534: every artifact-needing swift suite links its own artifacts

Cause: a worktree that skipped the `setup` step (the known-red ledger, a base run; decision 0309) has no gitignored
OpenCV or StarDecisionTrees links, so the StarCpp, StarCore, cli, daemon, trail_tools and horizon_test_bench suites
failed with `opencv2/core.hpp not found` or `no such module 'StarDecisionTrees'`. Decision 1501 fixed only the
decision_tree_generator suites.

Choice: those suites' `command`, and the `narrow_command` of test-StarCpp, test-StarCore, test-daemon and test-cli, start
with `bash .mason/scripts/link-artifacts.sh; `. The `;` is non-fatal, as in 1501: an unneeded missing artifact must not
fail a suite, a needed one still fails in swift. The script is idempotent, and on a GitHub runner it sees it is in the main
checkout and exits 0. test-horizon-corpus links too. `pipeline/tests/test_mason_toml_links_artifacts.py` pins it.

Rejected: having the known-red ledger run the project's setup step. That is MASON's code, outside this repository
(also rejected in 1501).
