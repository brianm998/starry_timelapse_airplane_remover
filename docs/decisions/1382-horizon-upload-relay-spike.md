# Horizon upload relay spike (task #1410)

Question: can a free-plan Cloudflare Worker stream a ~1 GB chunked upload into assets of a draft
release in `star-horizon-test-data`?

## Result: measured, it works

Worker `star-horizon-relay-spike` (free plan, `horizon_test_bench/relay/src/index.js`) deployed 2026-11-28;
`spike_upload.sh` uploaded 1 GiB of random data as 12 parts (11 x 90 MiB + 1 x 34 MiB) to draft release
`incoming-dc6f218928c94fe4`, downloaded the assets back through the GitHub API and compared:

```
submission dc6f218928c94fe4
part 0 http/seconds: 200 37.668423
part 1 http/seconds: 200 37.402358
part 2 http/seconds: 200 39.667677
part 3 http/seconds: 200 35.806724
part 4 http/seconds: 200 67.635394
part 5 http/seconds: 200 39.120050
part 6 http/seconds: 200 38.693493
part 7 http/seconds: 200 36.031001
part 8 http/seconds: 200 38.658381
part 9 http/seconds: 200 38.863143
part 10 http/seconds: 200 35.116559
part 11 http/seconds: 200 14.395500
source sha256:      43c844fdcc658e28f2b048e2c01a7560d2230148d75ac7132162057922b0f68b
reassembled sha256: 43c844fdcc658e28f2b048e2c01a7560d2230148d75ac7132162057922b0f68b
exit 0
```

Total about 7.5 minutes of upload from the owner's Mac (about 2.4 MB/s, bounded by the client uplink).

## CPU per request (`wrangler tail`, `cpuTime` in ms)

| request | CPU ms | wall ms |
|---|---|---|
| POST /v1/submissions | 1 | 959 |
| PUT parts 0-3, 5-11 (11 parts, 90 MiB each except the last) | 2-5 (3, 2, 5, 3, 2, 4, 3, 2, 3, 2, 2) | 2728-7834 |
| POST complete | 1 | 430 |

The free plan allows 10 ms CPU per request, so the worst part (5 ms) is at half the limit. Streaming I/O
is not CPU time. The tail log has no line for part 4 (the tail connection dropped a ping; that part was
also the slow one at 67 s on the client), so its CPU is not measured; it returned 200.

## Limits hit

- No 429s, no Worker limit errors, no GitHub secondary rate limit.
- An earlier attempt failed on part 3 with curl exit 55 (send failure) after parts 0-2 took 113-214 s
  each; the Worker logged nothing for it. That run was on a slow, unstable uplink; the rerun above
  passed. A client must be ready to retry a part, and a retry must delete the half-uploaded asset first
  (GitHub rejects a duplicate asset name with 422). The spike does not implement that.
- `curl` from MacPorts on this Mac (7.46) has no usable TLS roots; the script puts `/usr/bin` first.

## Design facts

- Parts are capped at 90 MB by a required `Content-Length` check (free plan body limit: 100 MB).
- `request.body` goes straight to `fetch`, so nothing is buffered.
- Finding a draft release costs one list call per request (drafts have no tag lookup); fine at corpus volume.
- Token is a Worker secret; it never ships in the app.
- The spike relay has no authentication: anyone with its URL can create releases and upload with the
  owner's token. It was therefore deleted after the run (`wrangler delete`, 2026-11-28; `wrangler
  deployments list` before it showed it still live). Redeploy only for a measurement, and delete again.
- A failed GitHub list call (401, 403/429, 5xx) is answered 502 with GitHub's status, not 404, so a limit
  error shows up in a run (changed after the measured run; every measured part returned 200).
- The relay lives in `horizon_test_bench/relay/`, not the planned `horizon_corpus/relay/`: `horizon_corpus/`
  has no entry in the base impact map, so it selected every suite (the base-red
  `build-decision_tree_generator` included); `horizon_test_bench/**` maps to none.

VERDICT: WORKS
