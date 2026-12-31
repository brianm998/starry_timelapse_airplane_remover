# horizon_corpus

Tooling around star's horizon corpus (`/mammoth/star_horizon_test_data`, or `STAR_HORIZON_CORPUS`; see the
`README.md` there). Only the owner's Mac reads the corpus, so a missing root is a failure, never a skip.

| File | What it does |
|---|---|
| `gate.sh` | MASON suite `test-horizon-corpus`: evaluates every split, judged against `baseline.json` (docs/stages/s1425.md); prints the path and two inline records, `HORIZON-CORPUS-RESULTS-JSON` and `HORIZON-CORPUS-BASELINE-JSON`, so the parser reads no node-local file (docs/stages/s2058.md) |
| `update_baseline.sh` | rewrites `baseline.json` |
| `run_eval.sh <out> [split]` | builds `horizon_test_bench` (in a persistent tree under `${STAR_BUILD_CACHE:-$HOME/.cache/star-build}/horizon-corpus/<KEY>`, so unchanged local packages are not recompiled; falls back to the worktree on any cache problem; a stale precompiled module, "has been modified since the module file", triggers one clean rebuild) and runs `corpus-eval` (default split `all`) |
| `nightly.py eval\|file` | the nightly run below (docs/stages/s1458.md, docs/stages/s2167.md) |
| `drain.py` | moves user submissions from GitHub to the corpus, below (docs/stages/s1455.md) |
| `review.py` | a local page to accept or reject the drained submissions, below |
| `catalog.py` | each submission's and sample's camera and the owner's notes, below |
| `tests/` | `python3 -m unittest discover horizon_corpus/tests`, MASON suite `t0-horizon-corpus-tools` |

## The nightly run

Two modes of `horizon_corpus/nightly.py`, two schedules (docs/stages/s2167.md): the coordinator only coordinates, so
the eval runs on a node and the task filing on the coordinator, which never builds.

`python3 horizon_corpus/nightly.py eval` (on a node; no `mason` call, no main checkout):

1. Checks that it can write `<corpus>/reports/` (a probe file) and stops at once with `HORIZON-NIGHTLY-ERROR` if not.
2. Skips when there is no new corpus folder and nothing that selects the gate (the manifest, the bench,
   `horizon_corpus/`, star's horizon code) changed since the last filed eval.
3. Otherwise runs `.mason/scripts/link-artifacts.sh`, seeds SwiftPM, builds and runs `corpus-eval --split dev` at the
   tip, and writes `results.json`, `summary.md` and `overlays/` into `<corpus>/reports/<YYYY-MM-DD>/`. A second run
   on one day replaces them.
4. Writes `eval.complete.json` there last (star commit, corpus ids, date, `completed_at`). A report folder without a
   valid marker is half written and is ignored.

`python3 horizon_corpus/nightly.py file` (on the coordinator; never builds):

1. Files one task, "Land horizon corpus additions: <ids>", for folders under `corpus/{stationary,moving}/` that
   the checkout's `horizon_test_bench/corpus/manifest.json` does not list. It is queued, not proposed.
2. Takes the newest report folder with a valid marker, `results.json` and `summary.md`. If `state.json` already
   records that eval (date and `completed_at`) it does nothing more; each completed eval is processed once.
3. Writes `report.md` and clusters the dev samples that miss their target by precision, failure mode and tag:

   | Precision | Misses when | Failure mode |
   |---|---|---|
   | exact | mean column error > 1% of the height, or p95 > 3% | `line-too-high` / `line-too-low` by the sign of the mean error; `local-spikes` when only p95 is over |
   | approximate | `sky_miss` > 2% | `sky-miss` |
   | approximate | `ground_leak` > 2% | `ground-leak` |

   Unreviewed samples are in the summary but form no cluster. Holdout samples are never evaluated.
4. Proposes (`--proposed`) tasks for the two largest clusters that have no open task: most samples first, then
   the larger error. Nothing runs until `mason task approve <id>`.

State, in `<corpus>/reports/`:

- `filed.json`: cluster key (and `landing`) to MASON task number. A task is open until it is landed or canceled.
- `filed_history.json`: per cluster signature (precision, mode, sample ids), the tasks filed for it and the error
  at each filing. A signature with a canceled task, or two landed tasks, that still misses is not proposed again:
  `report.md` names the cluster, its tasks and the error over time for the owner to decide. A changed sample set is a
  new signature. To keep a cluster quiet otherwise, leave its task proposed or deferred.
- `state.json`: the commit and corpus folders of the last filed eval, and which eval that was. Delete it to force
  an eval and a new filing.

A failure prints `HORIZON-NIGHTLY-ERROR <why>` and exits non-zero. In `eval`: no corpus root, an unwritable
`reports/`, a failing build or eval. In `file`: no corpus root, an unreadable state file or a failing `mason` call,
leaving `state.json` as it was.

`MASON_BIN` (default `~/.config/mason/bin/mason`) and `MASON_PROJECT` (default `star`) choose where tasks go
(`file` only). MASON sets `MASON_BASE_SHA` and `MASON_LAST_SUCCESS_SHA`. Running `file` by hand files real tasks.

## Scheduling it

The owner adds these to `~/.config/mason/projects/star.toml`:

```toml
[schedule.horizon-nightly-eval]
kind = "command"
command = "python3 horizon_corpus/nightly.py eval"
at = "02:00"
when_quiet = "30m"
needs = ["exclusive"]
timeout = "4h" # a fresh release build, then the eval; the default is 1h
# runs on a node, not the coordinator (the coordinator does not build)

[schedule.horizon-nightly-file]
kind = "command"
command = "python3 horizon_corpus/nightly.py file"
at = "06:00" # after the eval is done
runs_here = true # on the coordinator: it holds the mason daemon and the main checkout; light, no needs
```

The node's user must be able to write `/mammoth/star_horizon_test_data/reports` (the eval checks this first and
says so). Then run `mason project reload --project star`.

## The result cache

`corpus-eval` keeps one result per sample in `~/Library/Caches/star-horizon-eval` (`--cache-dir` moves it,
`--no-cache` skips it), keyed by the sample's manifest entry and file sizes/mtimes, the input mode, and a
fingerprint of the detector code (git trees plus uncommitted changes). A new sample therefore costs only itself;
any change under `StarCore/Sources`, `StarCpp`, `StarDecisionTrees` or `horizon_test_bench/Sources` reruns
everything. Safe to delete at any time.

## Tuning on the corpus

```
horizon_test_bench corpus-tune --out tune-out [--param rwBeta=45,90,180] [--param brushRadii=40;80;160,80;160] [--rounds 2] [-j 4]
```

tunes `CombinedHorizonDetector.Params` (the per-frame detector star ships) on the **dev** split only; `--split
holdout|all` is refused. `--param name=v1,v2,...` is repeatable over a fixed allow-list of `Params` fields (array
fields use `;` inside a value; the default value is always a candidate); with none given it searches `rwBeta`,
`outlierThreshold` and `brushRadii`. An unknown name or unreadable value fails before anything runs. The search is
coordinate descent from the defaults, at most `--rounds` rounds, minimizing the mean over samples of
`mean_error_pct + 0.25 * p95_error_pct` (a sample with approximate masks only counts `sky_miss_pct +
ground_leak_pct`). It never uses the result cache. Stationary samples' per-frame rows count; their temporal path is
not tuned.

Each dev scene group G is held out in turn: the values are tuned on the other groups, then G is scored with the tuned
and with the default values. `tune.md` and `tune.json` list per fold the chosen values and G's default and tuned
metrics, then the mean held-out improvement (positive = tuned is better) and how many folds got worse. A tuned value
is only worth proposing as a new default when it improves the held-out mean and makes no fold more than 10% worse.
The command changes no default.

## Precision and tags per mask

One submission can hold exact and approximate frames. A mask entry of a moving `submission.json` may then carry
`precision` (`exact` or `approximate`; on every mask when the frames differ, with `approximate` at the top level, on
none when they agree) and `tags` (at most 30 strings of 1-64 characters). The relay checks neither, so `ingest`
refuses any other value, also with `--force`. `ingest accept` copies them to the mask's manifest entry, left out when
absent. `--precision` (the `precision:*` label) sets the sample's value and that of masks without their own; a mask's
own value is kept, and one approximate mask makes the sample's value `approximate`. The sample's tags include the
masks' tags.

**Deciding per frame.** For a moving submission the reviewer may set each frame's precision and tags (labels cannot
carry them). `Reviewer.decide` (and `POST /api/decide`) takes `frames: [{applies_to, precision, tags}]` for that; a
mask it does not name keeps its own values, else the sample's. An unknown frame, a bad precision or a bad tag refuses
the whole decision. Before any label the server writes every mask's values to `<corpus>/reports/decisions/<id>.json`
(`{"frames": [...]}`), then labels `precision:approximate` if any frame is, else `precision:exact`, and the union of
the tags. The drain passes that file as `ingest accept --mask-details <file>` and deletes it once the sample is
accepted or rejected. The file is the final word: it replaces the submitted per-mask values, `--precision` and
`--tags`, and the sample's tags become the union of the frames'. It must name every mask's frame, under the submitted
names (they are matched before a user upload's are replaced), or nothing is moved. Accepting by labels on GitHub
writes no file and works as above; a newer decision without `frames` removes an older one's file. The page itself
chooses only for the whole sample.

corpus-eval scores each frame by its mask's precision, else its sample's. A sample with both gives one row per
precision on the `per-frame`, `band-guided` and `first-fit` paths: the sample's precision keeps the path, the other
gets a suffix (`per-frame/exact`). The category is built from the plain path (`moving/per-frame/exact`), so both rows
join the usual categories and overlay folders. Exact and approximate metrics have different keys, so they are never
one row. corpus-tune counts such a sample once, at the frame-weighted mean of its two costs.

## The band-guided path

Samples whose `submission.json` carries a `combined-band` interaction record also get a `band-guided` row
(category `<kind>/band-guided/<precision>`). corpus-eval hands the recorded `band.tif` to the painter's band fit
(`BandFit.currentBandFit`, a reproduction of `computeCombinedHorizonInBand`) and scores the line against the frame's
corrected mask. Samples without such a record (older ones, or `automatic` records only) get no row. Refine-stroke
floors and ceilings are not recorded, so only the band-driven fit is scored. The gate and baseline treat the rows like
any other category; nightly clusters their failures as `band-*` modes. The first `update_baseline.sh` run after this
lands adds the category to `baseline.json`; until then it shows as `new` and passes.

## The first-fit row

Samples whose `submission.json` carries interaction records of any method also get a `first-fit` row (category
`<kind>/first-fit/<precision>`): the stored `first_mask`, the automatic horizon star showed the submitter, scored
against the corrected mask. No detector runs. The row carries `star_versions` (the versions of the records). It is
a pure function of the manifest, so it never changes for a sample; it stays in `baseline.json` like the other
categories, and the first `update_baseline.sh` run after this lands adds the category (until then it shows as `new`
and passes). Nightly gives it no failure modes (code cannot change what an old version showed) and its report has a
"User correction (first fit)" table of the dev rows by star version. Next to `band-guided` on the same frames it
shows how much the code has improved since.

## The drain

`drain.py` moves user submissions from GitHub to the corpus. The corpus layout and `submission.json` are described
in the README at the corpus root; the upload side is `horizon_test_bench/relay/PROTOCOL.md`; accept and reject are
`horizon_test_bench ingest`. Its tests use no network, Keychain or swift.

### Reviewing a submission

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

**Correcting a mask.** A waiting submission's mask is listed with a sha256 that `accept` checks, so do not
overwrite the file. Use:

```
horizon_test_bench ingest revise-mask <id> --mask masks/<name> --from <image>
horizon_test_bench ingest revise-mask <id> --mask masks/<name> --revert
```

`--from` takes an image of the present mask's size, thresholds it at half range and writes it (8-bit, one channel,
0 and 255) under the mask's name, which must be a tif, tiff or png. An all-sky or all-ground result is refused. The
first revision copies the submitted mask to `incoming/<id>/masks-submitted/<name>`; later ones leave that copy
alone, and `--revert` puts it back byte for byte. The mask's sha256 in submission.json is updated with it, and the
submission is reviewed again. It refuses a submission the drain has not finished with (no
`review/findings.json`). `accept` keeps `masks-submitted/` with the sample, renamed like the masks for a user
upload.

**Commit the manifest.** `accept` adds the sample to `horizon_test_bench/corpus/manifest.json` in the main
checkout. The drain does not commit it: the nightly run files a task that lands it.

**Names of user uploads.** The manifest is public, so for a `source: "user-upload"` submission `accept` first
replaces every user-chosen name (`Ingest.neutralize`): the scene group becomes `upload-<12 hex of sha256(group)>`
(one sequence keeps one group and one split), frames become `frames/frame-NNNN.<ext>`, masks and automatic masks
follow their frame, interaction files become `interaction/frame-NNNN-band|first.<ext>`. The files are renamed on
disk and submission.json is rewritten to match; bytes and sha256s do not change. A failed accept restores the names.
Other sources keep theirs.

**The same footage twice.** `ingest review` and `accept` compare every frame with the frames of each corpus
sample by a perceptual hash (`IngestImage.perceptualHash`): the mean luminance of a 17x16 grid of cells, taken at the
frame's own precision, one bit per pair of neighbouring cells (256 bits), set when the left cell is brighter. Only the order of the
cells counts, so it is the same for a 16-bit TIFF and an 8-bit JPEG export of the same frame, whatever the tone
curve. Frames whose hashes differ in at most 6% of the bits (15 of 256) match. Measured on the corpus: the same
frame from another export (ProRes TIFF against the original JPEG) differs in 13 bits, the closest unrelated frames
of two samples in 18. Each corpus
sample keeps its hashes in `hashes.json` as `{"version": N, "hashes": {...}}`; a file in the old flat format or of
another version is ignored and the frames are decoded instead (nothing is written under `corpus/`).

A match is the soft `nearDuplicate` finding, and the review page lists every finding of a submission (from
`incoming/<id>/review/findings.json`, which also carries `duplicate_of`: sample id to matching frame count).
`accept` then files the submission under the **scene group and split of the sample with the most matching frames**
(a tie goes to the lowest id) instead of a new group, so one scene is never counted twice or split between dev
and holdout; it logs `same footage as <id>: scene group <g> (<split>)`. `ingest accept --separate-group` keeps the
submission's own group.

### Reviewing in a browser

The draft release holds the only copy of the thumbnail, and the drain deletes the release, so the issue shows no
pictures once a submission is drained. Review it locally instead:

```
python3 horizon_corpus/review.py [--port 8765]
```

and open the printed `http://127.0.0.1:8765/`. Every drained `incoming/<id>/` appears with its overlay pictures
(click one for full size), metadata, precision and tags (the submitter's choices are preselected), and a link to its
issue. **Accept** needs a precision. Accept and **Reject** do what the labels do: they add `precision:*`, `tag:*` and
then `accepted` (or `rejected`) to the issue with the drain's Keychain token, then run one drain pass, which ingests
or rejects the sample, comments and closes the issue. Labelling on GitHub still works and does the same.

It listens on 127.0.0.1 only, refuses other `Host` names, needs the page's token for a decision, and never opens a
browser by itself when you run it. `review.py --open` starts it if needed (it stops after 30 idle minutes) and opens the
browser: that is what the notification runs.

**Accepting leaves the main checkout alone.** The page's Accept runs `ingest accept` against a scratch copy of
origin/develop's manifest. The new entry is kept in `<corpus>/reports/landing/<id>.entry.json`, and one queued MASON
task, "Land horizon corpus additions: <ids>", adds it to the manifest, runs `update_baseline.sh` and commits both (the
gate wants the baseline made from exactly that manifest, so they land together). It is filed with `nightly.py`'s code
and state, so the nightly run does not file a second one. If MASON is down, the entry stays where it is and the
nightly run files the task later.

### Reviewing from another program

The same list and decisions as JSON, for GitHub uploads and for the owner's drafts (the Horizon Review app). Only the
answer goes to standard output; everything else goes to standard error.

```
python3 horizon_corpus/review.py list --json
python3 horizon_corpus/review.py decide --json < request.json
```

A **local** draft is a folder in `incoming/` with a plain name that is not 16 hex digits and whose `submission.json`
says `"source": "owner-import-p0"`. Every other submission here is an upload (`"origin": "github"`).

`list` prints `{"schema": 1, "github_error": null, "submissions": [...]}`, oldest first, and exits 1 only when the
corpus cannot be read. When GitHub (or the Keychain token) fails, `github_error` says why, the list still comes and
uploads cannot be decided. Each submission:

| key | value |
|---|---|
| `id`, `origin`, `folder`, `created` | `origin` is `github` or `local`; `folder` is absolute |
| `kind`, `sequence`, `width`, `height`, `bit_depth`, `format`, `frame_count` | from `sequence`; null when absent. `frame_count` is the whole sequence's |
| `precision`, `tags`, `notes`, `import_problems` | the submitted values; `precision` is null when unreviewed |
| `findings` | `{lines, duplicate_of, first_fit}`; each `first_fit` record also has `text` and `bad` (over the nightly's thresholds) |
| `frames[]` | `{name, file, index, role}` |
| `masks[]` | `{file, applies_to, picture, precision, tags}`: the values it would be accepted with (`precision` `""` when none); `picture` is a name in `review/`, or `""`. `revised: true` when `masks-submitted/` has a copy of the mask as submitted |
| `interaction[]` | `{frame, method, star_version, band, first_mask}`; `band` may be null |
| `issue`, `issue_url`, `state` | null for a local draft |
| `camera`, `camera_source`, `owner_notes` | from the catalogue, below |
| `can_decide`, `why_not` | false with the reason when `review/findings.json` is missing, an upload has no open issue or GitHub failed, the folder is already in the corpus, or `submission.json` is unreadable or unsafe |

File paths are relative to `folder`. A submission with a path the drain would refuse, or a link leading out of the
folder, is listed with `why_not` and empty `frames`, `masks` and `interaction`.

`decide` reads `{"id", "decision": "accept"|"reject", "precision", "tags", "frames"}` (`frames` as in "Deciding per
frame") and prints `{"ok", "message", "output"}`; it exits 1 when not `ok`. A submission that `list` gives
`can_decide: false` is refused and nothing changes. An upload is decided as the page decides it. A local draft never
touches GitHub: accept runs `ingest accept` against a scratch manifest and files the landing task as above, reject
runs `ingest reject <id> --reason "rejected in review"`. Both hold the drain's lock, waiting up to 30 minutes for a
pass that has it; so does the pass after an upload's decision (`drain.py --wait 1800`).

### Correcting a mask from another program

```
python3 horizon_corpus/review.py revise --json < request.json
```

`revise` reads `{"id", "mask": "masks/<name>", "from": "<absolute path of an image>"}` or `{"id", "mask", "revert":
true}` and runs `ingest revise-mask` under the drain's lock. It prints `{"ok", "message", "output"}` and, when `ok`,
`submission`, the fresh `list` entry; it exits 1 when not `ok`. An upload is refused while its draft release is still
on GitHub (every drain pass would then find the folder different from the release) and when GitHub cannot be reached.
A local draft never asks GitHub.

### The corpus as JSON

```
python3 horizon_corpus/review.py corpus --json
```

prints `{"schema": 1, "manifest_error": null, "samples": [...]}`, oldest first: every folder in `corpus/stationary`
and `corpus/moving`. It asks GitHub nothing and reads no token. The manifest is `origin/develop`'s as last fetched
(it does not fetch); when it cannot be read, `manifest_error` says why and every sample is `in_manifest: false`.
Each sample:

| key | value |
|---|---|
| `id`, `folder`, `kind`, `created`, `source` | `folder` is absolute; `kind` is the folder it is in |
| `width`, `height`, `bit_depth`, `format`, `frame_count` | from `sequence`; null when absent |
| `precision`, `tags`, `scene_group` | the manifest's, else `submission.json`'s |
| `split`, `in_manifest` | `split` is null when not in the manifest |
| `notes` | the submitter's |
| `frames[]`, `masks[]`, `interaction[]` | as `list` gives them (`picture` is `""`) |
| `reduced_frames[]` | the files in `frames-reduced/`, relative to `folder` |
| `camera`, `camera_source`, `owner_notes` | from the catalogue, below |
| `error` | null, or why this sample could not be read (what is unreadable is null or empty) |

### The catalogue: camera and notes

`<corpus>/catalog/<id>.json`, one per submission or sample:

```json
{"schema": 1, "id": "0123456789abcdef", "camera": "Sony a7R IIIA", "camera_source": "name", "notes": ""}
```

`camera` is text or null; `camera_source` is `name`, `owner` or null. Its own folder, so accepting does not move it,
and none of it goes into the public manifest. The camera is recorded nowhere else: it is read from the shoot name
(`10_17_2026-a7riiia-1`), which accepting a user upload replaces, so the drain makes the record right after the
download, and `list` and `corpus` make any that is missing. A record is made once and only `catalog-set` changes it.
The known names are in `catalog.py` (`CAMERAS`); an unknown one gives null. Rejecting a submission deletes its record.

```
echo '{"id": "0123456789abcdef", "camera": "Sony a9", "notes": "tripod moved"}' \
  | python3 horizon_corpus/review.py catalog-set --json
```

All three keys are required. `camera` is null or at most 100 characters, `notes` at most 4000, with no control
characters except line breaks in `notes`. The id must be a folder in `incoming/` or `corpus/`. A camera that differs
from the record's becomes the owner's, as does an unchanged one sent with the optional key `"confirm_camera": true`
(the owner saying a camera read from the shoot name is right). It prints `{"ok", "message", "output"}` and exits 1 when refused.

### The desktop notification

When a pass downloads submissions, the drain runs `terminal-notifier` ("N new submissions downloaded. Click to
review."); clicking it runs `review.py --open` from the main checkout. It needs `/usr/local/bin/terminal-notifier` and
`horizon_corpus/review.py` in the main checkout (merge develop there), and it never fails the pass. To see it without a
submission:

```
/usr/local/bin/terminal-notifier -title "Horizon submissions to review" -message test \
  -execute "/usr/bin/python3 $PWD/horizon_corpus/review.py --open"
```

#### In MASON

The `horizon-corpus` extension would also provide `notice:horizon-review` (MASON's notification bar showing "N horizon
submission(s) to review", with a **Review** button that runs `review.py --open`), but that notice is off until MASON
supports `notice:` extensions (MASON task #1763). The code (`notice_check`, `notice_act`) is still in `parser.py`.
To turn it on, add `notice:horizon-review` back to both `provides` lists (`manifest.toml` and `PROVIDES` in
`parser.py`) and bump the version. The count is the `incoming/<id>/` folders with a `submission.json` that are not yet
in the corpus. A missing corpus root (NAS unmounted) hides the row. After any change, run
`mason extension approve horizon-corpus --project star`.

| environment variable | effect |
|---|---|
| `STAR_HORIZON_NOTIFY=0` | no notification |
| `STAR_HORIZON_NOTIFIER` | another notifier program |
| `STAR_HORIZON_REVIEW_SCRIPT` | the script a click runs (default: `review.py` in the main checkout) |

### Failures

A failure leaves the release where it is, is commented once on the issue, and does not stop the other
submissions. The pass that first reports it exits 1.

- A bad submission (checksum mismatch, unsafe path, bad metadata) is not downloaded again. To retry, delete the
  drain's comment.
- Anything else (network, NAS, a tool) is retried on every pass.
- An `incoming/<id>` that differs from its release is never overwritten: move it away to download again.
- A missing corpus root, manifest or token fails the whole pass.

### The status file

Every pass replaces `<corpus>/reports/drain-status.json` (a temporary file, then a rename):

```json
{"schema": 1, "finished_at": "2026-12-28T20:00:00Z", "ok": false, "drained": [],
 "errors": [{"id": "0123456789abcdef", "what": "download and check `0123456789abcdef`",
             "message": "ingest review failed with exit status 1:"}]}
```

`errors` lists every failure of that pass, including those already commented on their issue (the exit code does not
change for those). A bad submission that a later pass skips is not a failure of that pass. `message` is the first
line, without the token, at most 300 characters. A pass that stops early (no token, no manifest, GitHub down) has an
entry with an empty `id`. Nothing is written when the corpus root is missing or another drain is running. A status file
that cannot be written is logged and does not fail the pass.

### Setting up the drain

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
`StarCore`, `StarCpp` or `logging` changed. Outside a schedule (no `MASON_BASE_SHA`, as when `review.py` runs a pass)
the build is queued with `mason run --needs compile` (`MASON_BIN`, default `~/.config/mason/bin/mason`).

| environment variable | default |
|---|---|
| `STAR_HORIZON_CORPUS` | `/mammoth/star_horizon_test_data` |
| `STAR_HORIZON_REPO` | `brianm998/star-horizon-test-data` |
| `STAR_HORIZON_MANIFEST` | `horizon_test_bench/corpus/manifest.json` in the main checkout |
| `STAR_HORIZON_BENCH` | a `horizon_test_bench` binary to use instead of building one; if it is missing or not executable, one is built |
