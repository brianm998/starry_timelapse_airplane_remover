# 1411 — decision_tree_generator links the release decision trees by default

`decision_tree_generator` links the `release/macos` StarDecisionTrees module and archive, as cli and daemon do, so
whatever keeps those builds working keeps this one working. `STAR_DT_CONFIG=debug` selects `debug/macos`, so
`re-run.sh` still verifies the trees `build_debug_lib.sh` has just written. The paths are absolute because swiftbuild
resolves a relative `-I` from the repo root. Alternative rejected: pointing at `debug/macos` and rebuilding it by hand;
nothing maintains those artifacts, so they would fall behind StarCore and turn the suite red again, and the worktrees
share them with the main checkout.
