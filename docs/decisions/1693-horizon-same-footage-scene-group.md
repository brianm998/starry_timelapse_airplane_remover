# 1693: the same footage uploaded again joins the existing scene group (#1757)

**Problem.** Three submissions of dev sample `p0-09_16_2023-a7sii-1` (same sequence, 4240x2832, 1083 frames) were waiting. The 8-bit JPEG
one was reported `nearDuplicate`; the two 16-bit TIFF ones were reported `ok`. A near duplicate was only a soft finding, and `ingest accept`
neutralized a user upload's scene group from its folder name, so the same footage under another name became a new group (a second scene in
dev, or the same scene in dev and holdout).

**Decision.**
- The hash is now a 256-bit difference hash of a 17x16 grid of mean luminances taken at the frame's own precision
  (`IngestImage.luminanceGrid`, `perceptualHash`), not of an 8-bit grey image that 16-bit frames first stretch. Match = at most 6% of the bits
  differ (`PerceptualHash.maxDifferingFraction`, 15 of 256). A tie margin / percentile stretch was tried and dropped: it turns flat skies into
  all-zero hashes that match each other, and only the order of the cells matters for a tone curve.
- `hashes.json` is `{"version": 2, "hashes": {...}}`; the old flat file or another version is ignored and the frames decoded (never written
  under `corpus/`).
- `CheckReport.duplicateOf` (sample id -> matching frames). `Ingest.accept` takes the group and split of the sample with the most matching
  frames (tie: lowest id), in the manifest and in submission.json; `--separate-group` keeps the neutral group.
- `ingest review` writes `<id>/review/findings.json`; the review page lists the findings (nearDuplicate in the `bad` class).

**Limits.** The threshold sits in a thin gap (see docs/stages/s1703.md): an export of the same frame differs in 13 bits, the closest frames of
two unrelated samples in 18. A frame of the same footage at another time of the night does not match (the sky changes by 30-150 bits across
one sequence); what matches is the frame both uploads share, the `extra` first frame. Different footage from one location is never grouped.
