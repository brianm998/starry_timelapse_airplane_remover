# 1444 — Horizon submission uploader

## Relay and packager

The relay refused what the packager writes. `submission.json` schema 1 is the corpus contract, so the relay changed:
`auto-masks/` is a folder, `auto_mask` is null or a list of `{file, sha256, applies_to}`, and an `extra` frame may be
in `frames-reduced/`. The review picture keeps both names: the packager writes `overlay.jpg`, the uploader sends it
as `thumbnail.jpg`. A stationary package holds at most 48 frames, painted ones (sampled past 48) before extras.

## Uploader

- **Background** means a task in the running process, not a background `URLSession`, which Linux and Windows lack.
  What an app that quits leaves is carried on at the next `resumePending()`.
- **State** is under `<application support>/star/horizon-uploads` (`STAR_HORIZON_UPLOAD_DIR`): `staging/<id>/` and
  `queue/<id>.json`. gui and daemon share it; a per-upload file lock keeps them from sending the same part. A cancel
  from the process without the lock leaves `queue/<id>.cancel`, which the sender acts on.
- **One upload at a time**, since the relay allows one open submission per address. Those the relay already has open
  go first, and one waiting on a limit gives way to them.
- **Retries:** network errors, 408, 5xx and the retryable 409s back off, and after 8 in a row with no part getting
  through the upload fails as retryable. 429 waits. 404 or 410 `expired` starts again, at most twice. Other
  refusals are final, and the submission is deleted at the relay so it does not hold the slot.
- **Cancel** lets an in-flight create finish, so that its id can be deleted. A DELETE that cannot be sent leaves a
  `cancelling` record for `resumePending()`.
- Finished records are kept 30 days; staging folders with no record go after a day.

## Daemon

It resumes nothing at startup. `Horizon.SubmissionProgress` calls `resumePending()`, so starting `stard` (as many
tests do) never sends a user's queue.

## No relay address yet

None is recorded, so `HorizonRelay.defaultBaseURL` is empty and uploading refuses with `relayNotConfigured` unless
`STAR_HORIZON_RELAY_URL` is set. A guessed `workers.dev` address could belong to someone else.
