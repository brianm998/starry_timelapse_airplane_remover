# Horizon upload relay

Cloudflare Worker that takes a horizon submission in chunks, stores it as a draft release
`incoming-<id>` of the private repository `star-horizon-test-data`, and opens a review issue there.
Protocol: [PROTOCOL.md](PROTOCOL.md). State and per-IP limits live in one SQLite-backed Durable Object,
which the free plan includes; there is no database to set up.

## Tests

`node --test test/*.test.js` (Node's own runner, no dependencies, no network). Or
`bash scripts/exit/s1422.sh` from the repository root.

## Deploy (owner)

Run in this directory. `GITHUB_OWNER` and `REPO` are in `wrangler.toml`.

1. `star-horizon-test-data` must be **private**, with Issues enabled and at least one commit.
2. In it, create the label `horizon-submission`.
3. Create a fine-grained GitHub token limited to that one repository, with **Contents: read and write**
   (releases and assets) and **Issues: read and write**. Note its expiry date: when it expires every
   request answers `502` with `status: 401`.
   For `POST /v1/help` the token also needs **Issues: read and write** on star's own repository
   (`HELP_REPO`, `starry_timelapse_airplane_remover`); add it to the token's repositories. GitHub creates
   the `user-help` label on first use. Remove `HELP_REPO` to switch the endpoint off (`503`).
   Help requests that attach logs also use the token's **Contents: read and write** on the private `REPO`: the
   logs are assets of draft releases `help-<issue number>`, visible only to people with access to that
   repository, and deleted by the cron after `HELP_LOG_RETENTION_DAYS` (default 90).
4. `npx wrangler login` (once).
5. `npx wrangler deploy`
6. `npx wrangler secret put GITHUB_TOKEN` and paste the token. It lives only in the Worker secret:
   never in a file here, in the app or in a log. Optionally also `wrangler secret put IP_SALT` with a
   random string (otherwise the token salts the stored IP hashes).
7. `npx wrangler deployments list` shows it; the hourly cron appears in the dashboard under Triggers.

`npx wrangler tail` shows requests, CPU time and errors.

To stop uploads, `npx wrangler delete` (the draft releases and issues stay).

## End-to-end check against a dev Worker

The `dev` environment is a separate Worker (`star-horizon-relay-dev`) with 1 MiB parts and 100
submissions per IP per day. It writes to the same repository; the script removes what it makes.

```sh
npx wrangler deploy --env dev
npx wrangler secret put GITHUB_TOKEN --env dev
# From the repository root; GITHUB_TOKEN here only reads back and tidies up.
RELAY_URL=https://star-horizon-relay-dev.<subdomain>.workers.dev \
  GITHUB_TOKEN=... GITHUB_OWNER=brianm998 bash scripts/exit/s1422-real.sh
npx wrangler delete --env dev
```

It uploads a submission and verifies the draft release, every file's sha256 and the issue (A1); then
cuts an upload off mid-body, resumes it and verifies again (A2). It deletes the releases and closes the
issues. Delete the dev Worker afterwards: anyone with its URL can upload to the repository.
