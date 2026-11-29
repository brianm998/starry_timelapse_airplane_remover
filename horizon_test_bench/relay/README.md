# Horizon upload relay (spike)

Worker that streams chunked uploads into a draft release of `star-horizon-test-data`.

1. `GITHUB_OWNER` in `wrangler.toml` (set to `brianm998` for the spike).
2. `wrangler secret put GITHUB_TOKEN` (fine-grained, that repo only, contents read/write).
3. `wrangler deploy`
4. `wrangler tail` in another terminal to read per-request CPU time.
5. `GITHUB_TOKEN=... GITHUB_OWNER=... ./spike_upload.sh https://<worker>.workers.dev [size_mb]`

Routes: `POST /v1/submissions`, `PUT /v1/submissions/<id>/parts/<n>?name=<file>` (<= 90 MB,
Content-Length required), `POST /v1/submissions/<id>/complete`.

The spike has no authentication: `wrangler delete` it as soon as a measurement is done.
