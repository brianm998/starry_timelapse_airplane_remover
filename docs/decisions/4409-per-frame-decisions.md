# 4409: per-frame review decisions travel in a file beside the labels

Issue labels cannot carry a value per frame. The review server writes `<corpus>/reports/decisions/<id>.json`,
`{"frames": [{"applies_to", "precision", "tags"}]}`, before it adds any label, and the drain hands it to
`ingest accept --mask-details`. The labels stay: they still say the sample is accepted and summarize the values.

- The file is the final word: it replaces the submitted per-mask values, `--precision` and `--tags`, and the sample's
  tags are the union of the frames'.
- It names every mask (the server fills in the ones the reviewer did not change); an unknown or missing frame is an
  error and nothing is moved.
- The latest decision counts: one without `frames` removes an earlier file. When labelling fails, what was there
  before the attempt is put back (nothing, for a first decision), since an earlier decision's labels may still be on
  the issue.
- Accepting by labels on GitHub writes no file and behaves as before.
- Submitted tags that are not `[a-z0-9_]{1,40}` are not shown to the reviewer, so a per-frame decision drops them.
