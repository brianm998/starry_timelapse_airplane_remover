# Horizon relay protocol v1 (task #1411)

Builds on the spike (decision 1382, verdict WORKS). Protocol: `horizon_test_bench/relay/PROTOCOL.md`;
deployment: `horizon_test_bench/relay/README.md`.

## Decisions

- **One SQLite-backed Durable Object** holds submission state and the per-IP counts. It makes check and
  reservation atomic, is on the free plan and needs no set-up.
- **The relay checks lengths, not hashes.** The free plan allows 10 ms CPU per request and a part is
  90 MiB, so bodies are streamed through. The drain (S9) must verify every sha256 against `files.json`.
- **A part is recorded only when GitHub answers `uploaded` with the expected size.** A retry looks for an
  asset left by the earlier attempt, keeps a good one and deletes a broken one.
- **Finding that asset lists the release's assets** (GitHub has no lookup by name). With several hundred
  assets, parsing the list may pass 10 ms CPU. It happens only on a retry; not measured.
- **A release whose review issue may exist is never deleted**: after a `complete` that failed or died,
  cancel and the cron look the issue up first.
- **`DELETE /v1/submissions/<id>`** was added so that cancelling frees the sender's concurrent slot.
- **The thumbnail is linked from the draft release's asset URL.** GitHub shows it only to someone signed
  in with access to the repository. Whether the image renders inline in the issue is not verified.
- **No authentication** beyond the per-IP limits and the unguessable id. The app cannot hold a secret.
- **The directory is `horizon_test_bench/relay/`**, not `horizon_corpus/relay/` (decision 1382: an
  unmapped directory selects every suite).
- Tests use Node's `node:test`, with no dependencies. No `.mason` suite runs them;
  `scripts/exit/s1422.sh` does.

## Verification

Unit tests: `bash scripts/exit/s1422.sh`.

Local runtime (2026-11-28): `wrangler dev` (wrangler 4.169.0, local workerd and Durable Object) with
outgoing GitHub calls pointed at the in-memory fake of `test/fakes.js`, network limited to localhost.
`e2e.mjs` passed both cycles and the scheduled handler ran (200). Excerpt of the resumed cycle:

```
  dropped file 0 part 1 after 524288 B
  GET parts: file 0 received [0,2] of 3
  early complete: 409 {"error":"incomplete","missing":[{"file":0,"path":"frames/image_0001.tiff","part":1}]}
  asset left by the drop: none
  PUT file 0 part 1 (1048576 B): 200 {"file":0,"part":1}
  frames/image_0001.tiff: 2621440 B in 3 asset(s), sha256 matches
A2 ok
```

This is **not** A1 or A2: GitHub was a fake and nothing was deployed.

## Live run against a deployed dev Worker

The owner ran it (the develop step may not reach the network): deployed `--env dev`, ran
`scripts/exit/s1422-real.sh` and deleted the dev Worker afterwards. Recorded 2026-11-29, output as
the owner pasted it:

```
A1: created 8b2f801529a81d31, part_size 1048576
  PUT file 0 part 0 (1048576 B): 200 {"file":0,"part":0}
  PUT file 0 part 1 (1048576 B): 200 {"file":0,"part":1}
  PUT file 0 part 2 (524288 B): 200 {"file":0,"part":2}
  PUT file 1 part 0 (524288 B): 200 {"file":1,"part":0}
  PUT file 2 part 0 (2000 B): 200 {"file":2,"part":0}
  PUT file 3 part 0 (134 B): 200 {"file":3,"part":0}
  complete: 200 issue #1
  frames/image_0001.tiff: 2621440 B in 3 asset(s), sha256 matches
  frames/image_0002.tiff: 524288 B in 1 asset(s), sha256 matches
  masks/sky.tiff: 2000 B in 1 asset(s), sha256 matches
  thumbnail.jpg: 134 B in 1 asset(s), sha256 matches
  draft release incoming-8b2f801529a81d31: f000.p0000 f000.p0001 f000.p0002 f001.p0000 f002.p0000 files.json submission.json thumbnail.jpg
  issue #1: "Horizon submission 8b2f801529a81d31 (stationary, 2 frames, exact)" labels horizon-submission
A1 ok
A2: created 993d5e6651ccece8, part_size 1048576
  PUT file 0 part 0 (1048576 B): 200 {"file":0,"part":0}
  dropped file 0 part 1 after 524288 B
  PUT file 0 part 2 (524288 B): 200 {"file":0,"part":2}
  PUT file 1 part 0 (2000 B): 200 {"file":1,"part":0}
  PUT file 2 part 0 (134 B): 200 {"file":2,"part":0}
  GET parts: file 0 received [0,2] of 3
  early complete: 409 {"error":"incomplete","missing":[{"file":0,"path":"frames/image_0001.tiff","part":1}]}
  asset left by the drop: none
  PUT file 0 part 1 (1048576 B): 200 {"file":0,"part":1}
  complete: 200 issue #2
  frames/image_0001.tiff: 2621440 B in 3 asset(s), sha256 matches
  masks/sky.tiff: 2000 B in 1 asset(s), sha256 matches
  thumbnail.jpg: 134 B in 1 asset(s), sha256 matches
  draft release incoming-993d5e6651ccece8: f000.p0000 f000.p0001 f000.p0002 f001.p0000 files.json submission.json thumbnail.jpg
  issue #2: "Horizon submission 993d5e6651ccece8 (stationary, 1 frames, exact)" labels horizon-submission
A2 ok
tidied 8b2f801529a81d31, closed issue #1
tidied 993d5e6651ccece8, closed issue #2
```

A1 and A2 passed against GitHub. Not covered by this run:

- The drop left no asset on GitHub, so removing a broken asset on retry ran only in the unit tests.
- Parts were 1 MiB (the dev setting). CPU times from `wrangler tail` were not recorded; the spike
  (decision 1382) measured 90 MiB parts.
- The cron cleanup was not exercised on the deployed Worker.
