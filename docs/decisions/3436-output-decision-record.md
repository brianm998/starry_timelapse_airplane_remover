# 3436: A finished image records the outlier decisions it was made from

Decision: each render that uses outliers writes `output_decisions.json` in the frame's outlier directory:
per processed type, the ids it treated specially and the sizes of `outliers.bin` and `dust.bin`. On open,
after an invalidation and in the sequence survey, a frame whose stored groups or decisions differ is
`.userModified`, so the usual save paths render it again.

- Not inside `artifact_inputs.json`: that is one file per sequence, and frames render concurrently.
- Sizes, not hashes: the blobs are written in no fixed order.
- Only a stored decision that disagrees counts. A group with none does not: a render can use classifier
  decisions that are never saved (`writeOutlierGroupFiles` off), and a client may later write an empty set.
- An output with no record (older star) stays complete.
- A finish now saves decisions when the decision file already exists, even with `writeOutlierGroupFiles`
  off, so the image and the file agree. It still never creates the file (#458).

Limits: an edit that leaves both file sizes and every stored decision as they were is not seen (for
example one group deleted and another of the same pixel count found). Nothing was reproduced in a running
client; the evidence is `FrameHarnessTests`.
