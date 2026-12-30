# 4354 — Precision is per mask, and a mixed sample has two rows

- A mask's own precision wins over the sample's. `--precision` fills only masks without their own.
- One approximate mask makes the sample's precision `approximate`, whatever was passed.
- Exact and approximate metrics have different keys, so a mixed sample is never one row. The sample's precision keeps
  the path; the other row's path is `<path>/<precision>`, because the gate's parser refuses two rows of one sample with
  the same path, and changing the extension needs the owner's approval. The category is built from the plain path.
