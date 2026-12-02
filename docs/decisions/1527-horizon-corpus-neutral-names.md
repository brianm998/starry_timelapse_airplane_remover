# 1527 — user-upload names are neutralised before the manifest entry is written

Task #1540.

## Problem

`ingest accept` wrote the user's sequence folder name (the scene group) and frame file names into
`horizon_test_bench/corpus/manifest.json`, which the nightly run commits to the public repository. The in-app
licence says what is sent is "not published"; folder and file names can identify a person or a place.

## Decision

Keep user uploads in the manifest (the corpus tests and baseline need them) but replace every user-chosen name
first, for `source == "user-upload"` only (`Ingest.neutralize`, called from `Ingest.accept`):

- scene group and `sequence.name` become `upload-` + the first 12 hex digits of sha256(original group), so
  submissions of one sequence share a group and so a split, and the loader's one-split-per-group check holds;
- frames become `frame-NNNN.<ext>` (position in the file's frame list), under `frames/` or `frames-reduced/`;
- masks and automatic masks take their frame's neutral stem (else `mask-NNNN`), interaction files become
  `frame-NNNN-band` / `frame-NNNN-first`;
- files are renamed on disk, submission.json is rewritten (exact-string replacement), then reloaded; sha256s
  are unchanged because bytes are. A failure later in `accept` renames everything back and restores the JSON.

The hash of the group is not a secret: a guessable folder name could be confirmed by hashing. It is a label, not
anonymisation of the group name against a guess. Tags and the other free text are not renamed; tags are public.
PRIVACY.md now says this. The in-app licence stays true, so no client or catalogue change is needed (ingest is
pipeline tooling, not translated, no Kotlin twin).
