# 3531: The timestamp table is read while the sweep runs

## Context

The table a jump seeks by takes a read of the whole video file. Waiting for it delayed frame 0 by minutes on a large file.

## Decision

- With an exact header count and nothing to resume, the sweep starts at once and the table is read in the background.
  Without an exact count, or when resuming, it is still read first.
- A table whose count differs from the count the sweep is working to is dropped: the video is extracted in order, without
  jumps. The sweep is never restarted, as it decodes from the first frame and needs no table.
- `isIntraOnly` reads 48 packets, not 300.
