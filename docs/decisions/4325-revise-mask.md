# 4325 — Revising the mask of a waiting submission

- A mask is never edited in place by hand: the mask and its sha256 in submission.json are replaced together by
  `ingest revise-mask`, which changes no other key.
- The submitted mask is kept at `masks-submitted/<name>`, written on the first revision only. It stays with the
  accepted sample and is renamed with its mask for a user upload, so no user name stays behind.
- `masks-submitted/` is written by ingest, so a submission may not list files there.
- A new mask is 8-bit, one channel, 0 and 255, under the old name, so only tif, tiff and png masks can be revised.
- A submission without `review/findings.json` is refused: the drain has not finished with it.
