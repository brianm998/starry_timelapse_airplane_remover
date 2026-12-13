# 2218: cap blobs at 65,534 per frame, largest kept

## Problem
Outlier-group ids are `UInt16`, but blob ids are `Int32` and are not capped. Promotion built every group with id
`UInt16(clamping: blob.id)`, so every blob past 65,534 became group 65535 and overwrote the others, and which one survived
depended on the parallel chunk order. Re-detecting inside bounds did `maxID += 1` on a `UInt16`, which traps once ids reach
65535 and crashes the gui or the daemon.

## Decision
Keep the 65,534 largest blobs (ties by lower id, so the result is deterministic), renumber them 1…65,534 in old-id order, and
warn the user (`StarWarning.Kind.tooManyBlobs`, a fact about the footage: it stays up, and `RunMarker` does not count it as a
memory warning). On re-detect, allocate the next free id and wrap to 1. New blobs are placed largest first, and those left
over when no id is free are dropped with the same warning.

## Not done
Widening group ids past 16 bits (the binary format, the proto and both clients would change), and the `UInt16` per-blob pixel
count in `BlobBinarySaver`.
