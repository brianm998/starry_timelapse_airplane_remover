# 3428 — A failed merge fails the frame

Task #3590.

The original frame was written as the finished one both when there was nothing to align and when the merge broke. The airplanes stayed in, the cli exited 0, and a resume skipped the frame.

Decided:

- The C++ merges return null with an error for every failure, and null without one only when no neighbour can be used. The bridge throws on the first and returns nil on the second.
- A neighbour file that is missing is one the merge does not have. A file that is there and will not load is a failure.
- A throwing merge fails the frame: no output, not complete.
- With nothing to align, the original is kept and one warning is posted per run.

Not verified: no real out-of-memory or full-disk run, and no GPU merge path.
