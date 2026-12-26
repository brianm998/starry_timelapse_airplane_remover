# An outlier file that cannot be read is an error, never "not found yet"

A frame's `outliers.bin`, `dust.bin` or `OutlierGroupPaintData.json` that exists and cannot be read or decoded
throws `OutlierFileUnreadable`. Only a missing file means there is nothing saved.

- star never detects outliers again over such a file, in a run, with the shovel or with "Find outliers for this
  frame". Detecting would write over the saved groups. "Re-process this frame from the start" still deletes them
  first, because the user asked for that.
- A short `outliers.bin` or `dust.bin` gives no partial map. Trailing bytes are still accepted: old files trimmed
  from an oversize blob have trailing zeros.
- A frame whose neighbour has an unreadable file is still merged, judged without that neighbour's groups. The
  neighbour fails on its own.
- The file format is unchanged.
