# 1396 — Horizon corpus ingest

Ingest is part of `horizon_test_bench`, which already decodes every input format through StarCore.

- Submissions are untrusted uploads: an id is one non-hidden path component naming a real directory under
  `incoming/`, and every listed file must resolve inside it. These failures cannot be forced.
- A mask is thresholded at half its stored range. `asHorizonMask` is not used: it stretches 16-bit values, which
  turns a uniform all-sky mask into all ground and would hide the case the uniform-mask check exists for.
- Reduced copies of JPEG frames are PNG (lossless), so `CorpusLoader` pairs reduced frames with frames by stem.
- A scene group keeps its split. The first group is dev, the second holdout, then a new group is holdout only while
  that keeps holdout at or below 20% of groups.
- `accept` stores `hashes.json` in the accepted folder; `review` computes missing hashes without writing `corpus/`.
- The committed-manifest test checks consistency instead of emptiness, since accepting fills the manifest.
  `scripts/exit/s1391.sh` still asserts an empty manifest: it records the state at task #1404.
