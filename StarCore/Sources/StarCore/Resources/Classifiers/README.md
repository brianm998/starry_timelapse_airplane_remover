# Classifiers

Outlier-classifier models shipped as data, read by `TableForestClassifier`.

Files (both optional; absent means the built-in decision trees are used):

- `outlier_all.json`      tree type `all`
- `outlier_isolated.json` tree type `isolated`

They are produced by `decision_tree_generator/trainer/`, not written by hand.

## Format, version 1

```
{ "version": 1, "name": "<text>", "treeType": "all" | "isolated",
  "features": ["size", ...],        OutlierGroupFeature raw values the trees index into
  "decisionThreshold": 0.41,        probability that maps to score 0
  "trashThreshold": 0.02,           probability that maps to score -0.5
  "trees": [ { "feature": [..], "threshold": [..], "left": [..], "right": [..], "value": [..] } ] }
```

- Each input is sanitised first: NaN becomes 0, then it is clamped to ±1e30.
- A tree starts at node 0. At node n it goes to `left[n]` when `x[feature[n]] <= threshold[n]`,
  else `right[n]`. A child `c >= 0` is a node; a child `c < 0` is leaf `~c` with output `value[~c]`.
  A tree with no split has empty node arrays and one value.
- raw = sum of the trees' outputs; probability p = 1 / (1 + exp(-raw)).
- With t = trashThreshold and d = decisionThreshold: p <= t gives `-1 + 0.5 * p / t`;
  t < p <= d gives `-0.5 + 0.5 * (p - t) / (d - t)`; p > d gives `(p - d) / (1 - d)`.
