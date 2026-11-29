# Horizon corpus tools

`drain.py` moves user submissions from GitHub to the horizon corpus on the owner's NAS. The corpus layout and
`submission.json` are described in the README at the corpus root; the upload side is
`horizon_test_bench/relay/PROTOCOL.md`; accept and reject are `horizon_test_bench ingest`.

Tests (no network, Keychain or swift): `python3 -m unittest discover -s horizon_corpus/tests -v`.

## Reviewing a submission

Each complete submission has an issue (label `horizon-submission`) in `star-horizon-test-data`. The drain
downloads it to `incoming/<id>/`, verifies every sha256, comments the check results and the overlay paths
(`incoming/<id>/review/`) on the issue and deletes the draft release. Then label the issue:

| labels | the next pass |
|---|---|
| `accepted` and exactly one of `precision:exact`, `precision:approximate`; any `tag:<name>` | `ingest accept` (never `--force`), comment, close |
| `accepted` without exactly one precision | asks for it once |
| `rejected` | `ingest reject`, deletes a release still there, comment, close |
| `accepted` and `rejected` | asks once to remove one |

Add the other labels before `accepted`, so that a pass cannot run between them.

**Commit the manifest.** `accept` adds the sample to `horizon_test_bench/corpus/manifest.json` in the main
checkout. The drain does not commit it: you do.

## Failures

A failure leaves the release where it is, is commented once on the issue, and does not stop the other
submissions. The pass that first reports it exits 1.

- A bad submission (checksum mismatch, unsafe path, bad metadata) is not downloaded again. To retry, delete the
  drain's comment.
- Anything else (network, NAS, a tool) is retried on every pass.
- An `incoming/<id>` that differs from its release is never overwritten: move it away to download again.
- A missing corpus root, manifest or token fails the whole pass.

## Setup

1. Create a GitHub fine-grained token for the `star-horizon-test-data` repository only, with **Contents** and
   **Issues** read and write (draft releases need Contents write).
2. Store it in the Keychain; the command prompts for it, so it stays out of the shell history:

   ```
   security add-generic-password -a "$USER" -s star-horizon-drain -T /usr/bin/security -w
   ```

3. Add the schedule to your MASON project file for star (`~/.config/mason/projects/star.toml`):

   ```toml
   [schedule.horizon-drain]
   kind = "command"
   command = "/usr/bin/python3 horizon_corpus/drain.py"
   every = "1h"
   timeout = "3h"
   needs = ["compile"]
   ```

The schedule runs in a temporary checkout. When there is work, the drain links the build artifacts there and
builds `horizon_test_bench` into `~/Library/Caches/star-horizon-drain/`, again only after `horizon_test_bench`,
`StarCore`, `StarCpp` or `logging` changed.

| environment variable | default |
|---|---|
| `STAR_HORIZON_CORPUS` | `/mammoth/star_horizon_test_data` |
| `STAR_HORIZON_REPO` | `brianm998/star-horizon-test-data` |
| `STAR_HORIZON_MANIFEST` | `horizon_test_bench/corpus/manifest.json` in the main checkout |
| `STAR_HORIZON_BENCH` | a `horizon_test_bench` binary to use instead of building one |
