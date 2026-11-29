# 1381 — Horizon corpus is read through a committed manifest

The corpus lives on the owner's NAS; the repo holds `horizon_test_bench/corpus/manifest.json` (schema 1) listing each accepted
submission with `scene_group`, `split` (`dev`/`holdout`, assigned once, never recomputed), precision, tags and a sha256
per file. `CorpusLoader` refuses a scene group that sits in two splits, and a missing root or file is an error, never an
empty set or a skip. The old-layout `TestDataLoader` shuffles whole sequences (`sequenceName`) instead of frames, which
removes the near-duplicate leak between train and test. Alternative rejected: deriving the split from a hash of the group
name at load time, because the split must not move when data is added.

Path: the task named `horizon_corpus/manifest.json`, but the base impact map has no entry for `horizon_corpus/`, and an
unmapped path selects every suite, including `build-decision_tree_generator`, which is red at the base (StarDecisionTrees
not found). Four test rounds went red on that alone. The manifest therefore lives at `horizon_test_bench/corpus/manifest.json`,
under the already-mapped `horizon_test_bench/**`. It can move back to `horizon_corpus/` once a separate `.mason` task maps that path.
