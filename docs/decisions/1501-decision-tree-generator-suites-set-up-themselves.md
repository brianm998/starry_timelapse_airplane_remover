# 1501: the decision_tree_generator suites set up their own worktree

Cause: a base run's worktree has had no `setup` step, so the gitignored StarDecisionTrees and OpenCV links are
missing (`no such module 'StarDecisionTrees'`; the same gap as decision 0309). Its fresh `.build` also has to clone
swift-argument-parser and Semaphore, which fails where https is refused (`transport 'https' not allowed`,
decision 1425). No source or `Package.swift` change is needed: the build passes once both are provided.

Choice: `build-decision_tree_generator` and `test-decision_tree_generator` run `link-artifacts.sh` (non-fatally, as in
0309: an unrelated missing artifact must not fail them, and a needed one still fails in swift), then
`seed-swiftpm.sh decision_tree_generator`, then swift with `--skip-update`. Decisions 1387 and 1411 stand.

Rejected: relying on the known-red ledger to run the setup step. That is MASON's code, outside this repository, and
would not seed SwiftPM.
