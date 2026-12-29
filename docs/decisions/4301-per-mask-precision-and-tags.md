# 4301: per-frame precision and tags are optional keys on the masks, written only when frames differ

Schema 2 takes optional `precision` and `tags` on a mask. There is no new schema number and no relay deploy: the relay
keeps unknown keys and stores the submission as sent.

- Sent frames all of one precision: it is the top-level `precision`, and no mask has one. Otherwise every mask has one and
  the top level is `approximate`, the safe reading for anything that looks only there.
- Top-level `tags` is the union, in the apps' order. Masks carry `tags` only when the frames' lists differ.

So a uniform set looks as it did before and one reviewer label still covers it.

Trade-off: the relay does not check the mask keys, so whoever reads them must. Ingest ignores them today.
