# 1411 — decision_tree_generator links the release decision trees unless told otherwise

`decision_tree_generator` links the `release/macos` StarDecisionTrees module and archive by default (decision 1387).
On macOS, `STAR_DT_CONFIG=debug` selects `debug/macos`, so `re-run.sh` still verifies the trees
`build_debug_lib.sh` has just written instead of the older release ones. Alternative rejected: linking `debug/macos`
by default and rebuilding it by hand; nothing maintains those artifacts, so they would fall behind StarCore and turn
the suite red again, and the worktrees share them with the main checkout.
