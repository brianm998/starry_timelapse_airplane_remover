# Horizon upload relay spike (task #1410)

Question: can a free-plan Cloudflare Worker stream a ~1 GB chunked upload into assets of a draft
release in `star-horizon-test-data`?

## Status: NOT MEASURED

The relay (`horizon_corpus/relay/src/index.js`) and the test script (`spike_upload.sh`) are written
and pass `bash -n`, but they have not been run. This session had no Cloudflare account and no
GitHub token, and no network access. No timing, CPU or limit numbers exist, and none are invented here.

## Design facts (from the code, not measured)

- Parts are capped at 90 MB by a required `Content-Length` check (free plan body limit: 100 MB).
- `request.body` is passed straight to `fetch`, so the Worker never buffers it.
- Finding a draft release costs one list call per part (drafts have no tag lookup).

## To finish

Deploy (see `horizon_corpus/relay/README.md`), run `spike_upload.sh`, read CPU per request from
`wrangler tail`, then replace this section with the numbers (sha256 lines, per-part seconds and CPU
against the free limit) and change the verdict line to `VERDICT: WORKS` or `VERDICT: FAILS`
(if it fails: next-cheapest free option is Cloudflare R2 free tier).

VERDICT: UNMEASURED
