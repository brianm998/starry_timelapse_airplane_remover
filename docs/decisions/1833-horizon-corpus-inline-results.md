# 1833 — The horizon corpus gate prints its results inline

Task #2041. `test-horizon-corpus` ran on node marmot although `remote = false`; the parser plugin runs on the
coordinator and could not open the node's `results.json`, so the suite was red for every change.

Decision: do not depend on where MASON places the suite. `gate.sh` prints `HORIZON-CORPUS-RESULTS-JSON` (results
reduced to aggregates and dev sample metrics: no per-frame arrays, no holdout rows) and
`HORIZON-CORPUS-BASELINE-JSON` (the checkout's baseline.json). The parser judges them without reading any file.
Only one record, or a bad schema in either, is an error. No inline records: the path route as before.
`remote = false` stays.

After landing, the owner must re-approve the extension, because its files changed:
`mason extension approve horizon-corpus --project star`.
