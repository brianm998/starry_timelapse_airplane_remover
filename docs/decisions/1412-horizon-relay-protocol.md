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

NOT RUN. The develop step may not reach the network, so it deployed nothing. To run it, follow
"End-to-end check against a dev Worker" in the relay README and record the output here, with the CPU
times from `wrangler tail`.
