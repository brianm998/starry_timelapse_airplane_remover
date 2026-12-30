# The horizon corpus's camera and notes live in their own catalogue

- One file per id in `<corpus>/catalog/`, not in `submission.json` or the manifest: the manifest is public and its
  bytes are tied to `baseline.json`, and accepting moves and rewrites a submission.
- The camera is read only from a shoot name's tokens. An unknown name is null, never a guess from the resolution.
  The shoot name itself is not stored.
- A record is made once. Only `review.py catalog-set` changes it, so the owner's values are never overwritten. A new
  entry in the camera table therefore does not update existing records.
- `camera_source` is `owner` only when the owner changed the camera; saving notes alone leaves it as it was.
