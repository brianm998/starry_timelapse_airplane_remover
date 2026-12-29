# Horizon submission upload protocol, version 1

How a client sends one horizon submission to the relay Worker. The relay stores it as a draft release
`incoming-<id>` of `star-horizon-test-data` and, once complete, opens a review issue there.

Flow: **create** → **upload parts** (in any order; resumable) → **complete**. All responses are JSON.
There is no authentication: the id returned by create (64 random bits) is what lets a client work on its
submission, so a client keeps it private.

## Routes

### `POST /v1/submissions` (create)

Body (at most 512 KiB):

```json
{
  "protocol": 1,
  "submission": { "schema": 2, "...": "the corpus submission.json" },
  "files": [ { "path": "frames/image_0001.tiff", "size": 123, "sha256": "<64 lowercase hex>" } ]
}
```

`201`:

```json
{ "id": "0123456789abcdef", "part_size": 94371840,
  "files": [ { "index": 0, "path": "frames/image_0001.tiff", "size": 123, "parts": 1 } ] }
```

`index` is the file's position in the request's `files`; part URLs use it.

#### `files`

- `path` is `thumbnail.jpg`, or `frames/<name>`, `frames-reduced/<name>`, `masks/<name>`,
  `auto-masks/<name>` or `interaction/<name>`. `<name>` is one path component of 1-200 characters: no `/`, `\` or control character, no leading `.`. Paths are unique,
  also when case is ignored.
- `size` is the exact byte count (≥ 1); `sha256` is of the whole file.
- `thumbnail.jpg` is required: a small JPEG of a frame with the mask overlaid, at most 1,000,000 bytes (and
  at most one part). It is shown in the review issue.
- Every other file must be referenced by `submission`, except those in `frames-reduced/`.
- Clients no longer send reduced copies of the frames in `frames/`; ingest makes them. The only
  files a client puts in `frames-reduced/` are the extras it sends only reduced.

#### `submission`

The corpus schema 1 or 2 (`README.md` in the corpus root). Schema 2 adds `interaction`:

| key | rule |
|---|---|
| `schema` | `1` or `2` |
| `sequence` | `name` (1-500 characters), `kind` `stationary` or `moving`, `frame_count`, `width`, `height` (integers ≥ 1), `bit_depth` 8 or 16, `format` `jpg`, `jpeg`, `tif`, `tiff` or `png` |
| `scene_group` | 1-500 characters |
| `licence` | 1-2000 characters |
| `precision` | `exact` or `approximate` (required in an upload) |
| `frames[]` | `name` (plain file name, unique), `index` (≥ 0), `role` `masked` or `extra`, `file` in `frames/` (an `extra` may instead be in `frames-reduced/`), `sha256` equal to that of the file |
| `masks[]` | `file` in `masks/`, `sha256`, `applies_to`; optional `precision` (`exact` or `approximate`) and `tags` (strings), see below |
| stationary | at most 48 frames; exactly one mask, `applies_to: "all"` |
| moving | exactly one mask per `masked` frame, `applies_to` its name; at least one |
| `auto_mask` | absent, `null`, or a non-empty list of `{ "file": "auto-masks/...", "sha256": "...", "applies_to": "..." }`; `applies_to` is `all` (stationary) or a masked frame's name (moving) |
| `interaction` | schema 2 only, and required there: `null`, or a non-empty list with at most one record per `masked` frame: `{ "frame": "<its name>", "method": "combined-band" or "automatic", "star_version": "<1-100 characters>", "band": { "file": "interaction/...", "sha256": "..." } or null, "first_mask": { "file": "interaction/...", "sha256": "..." } }`; `band` is a file for `combined-band` and `null` for `automatic`; no file is used twice |
| `star_version` | string of at most 100 characters, or `null` |
| `tags` | optional, at most 30 strings of 1-64 characters |
| `notes` | optional, at most 4000 characters |
| `created` | optional ISO 8601 string; the relay sets it if absent |

A moving submission whose frames differ carries `precision` (the top-level one is then `approximate`)
or `tags` (the top-level list is then their union) on every mask. A mask without them takes the
top-level value. The relay does **not** check these two keys: whoever reads them must.

Other keys are kept as sent. The relay **sets** `id` and `source: "user-upload"`, whatever was sent.

### `PUT /v1/submissions/<id>/files/<index>/parts/<n>` (upload)

The raw bytes `n * part_size` up to `min((n + 1) * part_size, size)` of the file, with `n` from 0.
`Content-Length` is required and must be exactly that length.

`200` `{ "file": 0, "part": 0 }`, with `"already": true` when the relay already had the part (the body is
ignored). Send one part at a time: two uploads of the same part at once can break each other.

Retry after a network error, `409 retry` or `502`; the relay removes what a broken attempt left behind.

### `GET /v1/submissions/<id>/parts` (resume)

```json
{ "id": "...", "state": "open", "part_size": 94371840,
  "files": [ { "index": 0, "path": "frames/image_0001.tiff", "size": 123, "parts": 1, "received": [0] } ] }
```

`state` is `creating`, `open`, `completing` or `complete`. Upload the part numbers missing from `received`.

### `POST /v1/submissions/<id>/complete`

No body. `200` `{ "id": "...", "issue": 12, "url": "https://github.com/.../issues/12" }`. Repeating it
returns the same issue with `"already": true` and opens no second one. `409 incomplete` lists what is
missing as `"missing": [ { "file": 0, "path": "...", "part": 1 } ]`. After a `502` or a lost connection,
call it again (after `409 completing`, wait up to 5 minutes).

### `DELETE /v1/submissions/<id>` (cancel)

Deletes the draft release and frees the sender's concurrent slot. `200` `{ "id": "...", "state": "aborted" }`,
also when already cancelled. Refused (`409 complete`) once complete. After a `502`, call it again.

### `POST /v1/help` (in-app help)

Opens a GitHub issue in star's own repository (`HELP_REPO`, public) with label `user-help`, so a user
can ask for help without a GitHub account. Body (JSON, at most 64 KiB):

```json
{ "protocol": 1, "summary": "...", "description": "...", "system": { "star_version": "1.0.0" }, "client": "gui" }
```

- `summary`: 1-120 characters after trimming; becomes the title `Help: <summary>`.
- `description`: a string of 0-20,000 characters.
- `system`: an object or `null`; at most 64 entries, keys `^[a-z0-9_.]{1,48}$`, string values of at most 500 characters.
- `client`: `gui`, `desktop` or `cli`.

The description and every system value go inside code fences, so they cannot format, link or mention
anyone. `200` `{ "number": 12, "url": "https://github.com/..." }`. Errors: `400 invalid` (`message` says
what), `400 unknown_schema`, `400 bad_json`, `413 body_too_large`, `429 rate_limited` (5 per IP, /64 for
IPv6, in any 24 h; a GitHub failure still counts), `502 github`, `503 help_disabled` (`HELP_REPO` unset).
Limits are Worker variables: `HELP_PER_IP_PER_DAY`, `MAX_HELP_BODY_BYTES`, `MAX_HELP_SUMMARY_CHARS`,
`MAX_HELP_DESCRIPTION_CHARS`. The hourly cron prunes the per-IP counts.

#### Log attachments (opt-in, private)

The body may also hold `"logs": [{ "name": "stard-2026-12-08-10-00-00.txt.gz", "size": 123456 }]`: at most 4 entries
(`MAX_HELP_LOGS`), `name` matching `^[A-Za-z0-9._-]{1,80}\.txt\.gz$` and distinct, `size` a positive integer of at
most 8 MiB (`MAX_HELP_LOG_BYTES`), 16 MiB in all (`MAX_HELP_LOG_TOTAL_BYTES`). A refused list (`400 invalid`,
`413 log_too_large`) opens nothing. The client has trimmed, scrubbed and gzipped the logs before this.

After opening the issue the relay creates the **draft release `help-<issue number>`** in `REPO`, the private
repository (never the `incoming-` prefix, which belongs to horizon submissions), and answers
`{ "number", "url", "upload": { "id": "<16 hex>", "token": "<32 hex>" } }`. If the release cannot be made the issue
stays and the answer carries `"logs_error": "release_failed"` instead of `upload`.

`PUT /v1/help/<id>/logs/<index>` with header `x-help-token: <token>` and the file as the body (`Content-Length`
must equal the declared size) is streamed to the release as asset `<name>`. `200 { "index", "name" }`. Errors:
`403 bad_token`, `404 not_found|no_such_log`, `409 already_uploaded` (each file is accepted once; an upload that
failed frees it), `400 wrong_length` / `413 log_too_large`, `502 github`. Nothing is uploaded for a refused request.
When the last file has arrived the relay comments on the public issue: "N log file(s) attached privately for the
maintainers" with the release's URL, no log content. A file still missing after 1 hour is named in a comment by the
cron. Only people with access to the private repository can open the release.

Retention: the cron deletes each `help-*` release (and its record) after `HELP_LOG_RETENTION_DAYS` (default 90),
within its call budget. It deletes only releases the relay recorded, so `incoming-*` releases are never touched.

## Errors

`{ "error": "<code>", "message"?: "...", ... }`

| status | code | meaning |
|---|---|---|
| 400 | `unknown_schema` | `protocol` is not 1, or `submission.schema` is not 1 or 2 |
| 400 | `invalid` | bad metadata or file list; `message` says what |
| 400 | `bad_json`, `bad_id` | unreadable body; the id is not 16 hex digits |
| 400 | `length_required`, `wrong_length` | no `Content-Length`; part shorter than `expected` |
| 404 | `not_found`, `no_such_part` | no such route or submission (also one the cron deleted); no such file or part |
| 409 | `not_open` | the submission does not take parts or `complete` now (still creating, being cancelled, or complete) |
| 409 | `incomplete`, `completing`, `complete`, `retry` | see the routes |
| 409 | `id_taken` | id collision on create; create again |
| 410 | `expired` | not completed within 24 h; start again |
| 410 | `aborted` | cancelled |
| 413 | `body_too_large`, `file_too_large`, `submission_too_large`, `too_many_parts`, `part_too_large` | over a limit |
| 429 | `daily_limit`, `concurrent_limit` | per-IP limits |
| 502 | `github` | GitHub failed; `status` is its HTTP status, 0 if it did not answer |
| 500 | `internal` | a fault in the relay |

## Limits

| limit | value | Worker variable |
|---|---|---|
| part size | 90 MiB (94,371,840 bytes); use the `part_size` returned | `MAX_PART_BYTES` |
| one file | 2,000,000,000 bytes | `MAX_FILE_BYTES` |
| one submission | 20,000,000,000 bytes | `MAX_SUBMISSION_BYTES` |
| parts per submission | 998 (a release holds 1000 assets) | `MAX_PARTS` |
| submissions per IP in any 24 h, cancelled ones included | 3 | `SUBMISSIONS_PER_IP_PER_DAY` |
| unfinished submissions per IP | 1 | `OPEN_PER_IP` |
| time from create to complete | 24 h | `ABANDON_AFTER_HOURS` |
| create body | 512 KiB | `MAX_BODY_BYTES` |
| thumbnail | 1,000,000 bytes | `MAX_THUMBNAIL_BYTES` |

An IPv6 address counts as its /64. Only a salted hash of the address is stored. A create that fails
because of GitHub is not counted. An hourly cron deletes submissions older than 24 h that were never
completed.

## What the release holds (for the drain)

- `submission.json`: as sent, with `id`, `source`, `created` and `auto_mask` set by the relay.
- `files.json`: `{ protocol, id, part_size, files: [ { index, path, size, sha256, parts, assets } ] }`.
  A file is its `assets` concatenated in order.
- `f<index>.p<part>` assets (3 and 4 digits), and `thumbnail.jpg`.

**The relay checks lengths, not contents.** Hashing would exceed the free plan's CPU time, so whoever
downloads a submission must verify every file's sha256 against `files.json`, and must treat names and
metadata as untrusted input. Extra assets not listed in `files.json` are to be ignored.
