# 1491 — The horizon interaction record

Task #1517.

## Decision

1. A record holds what happened, not truth: the painted band, the first mask star computed from it (or the horizon the
   painter was opened with), the method (`combined-band` or `automatic`) and the star version. Its masks may be all
   one value, and none is ever scored as the answer.
2. It is taken when refinement starts, because refinement strokes widen the band.
3. A save with a band replaces the frame's record. A save without one (a seeded painter) writes an `automatic` record
   only while nothing was painted yet; after that the seed is the user's own horizon, and the first record stays.
4. It lives in `horizonReference/.interaction/`. The leading dot matters: any other entry beside `reference.tiff` marks
   a stationary sequence as painted.
5. A submission carries the masks as files under `interaction/`, not as per-column arrays, which keeps
   `submission.json` under the relay's 512 KiB create body.
6. Schema 2 requires `interaction` (null or a non-empty list). Schema 1 stays valid everywhere it is read: older
   clients and the samples already in the corpus have no record. The schema 1 file is kept.
7. A record that cannot be used is left out of a submission with a log line; a missing record never blocks one. A
   malformed `interaction` in a received submission is refused by the relay, the drain and ingest.
