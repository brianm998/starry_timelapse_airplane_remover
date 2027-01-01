# 4605 — sky persistence: telling a star uncovered by cloud from a trail

Written before the refit with these features was run or scored (#4863).

## Why

The refit of #4554 failed its held-out condition (decision 4513). Most of its false positives on LRT_12_22_2022-a9-2
were stars seen through moving cloud: visible in one frame and hidden in a neighbouring one, so they looked like
something that appeared once. Detection only compares with the immediate neighbours.

## Decision

A feature, not a detection filter. The models learn what to do with it, no blob is dropped by a hand rule, and the
shipped forests never read it, so their output does not change.

Two features, for both tree types (81% of those false positives had been trashed by the isolated model):

- `skyPersistence`: the best match, over the frames ±2, ±5, ±10 and ±20 away, between the blob's brightness above
  the ring around its box and the brightest within max(2, 2·frame scale) pixels of the same sky position in that
  frame, above the ring carried there. 0 to 1.
- `skyPersistenceFraction`: the share of the usable offsets whose match is at least 0.5.

Both are -1 when no offset can be looked at (no star homography chain, no frame, outside the image, or a blob no
brighter than its surroundings). Tables and value files written before them read -1 too.

The same sky position comes from composing the stored star homographies, as the ground chain composes the earth ones.
A blob of more than 1000 pixels is sampled at 1000 of them. A frame's original is decoded once for all its groups.

## Rules for the refit, fixed now

- **Pass condition**, unchanged: higher precision and higher recall than the forests, both pooled and as the mean over
  sequences; then the removal gate (all pins, pixels changed outside trails within the current limit).
- **Decision threshold**, as decision 4513: for each held-out sequence, the F1 maximum over the other three sequences'
  held-out scores; the shipped threshold is the same function on all four.
- Models ship only on PASS. No second rule, offset set or feature definition is tried after seeing the scores.

## Known limits

- A star that stays hidden in all eight frames, or one near the sequence's ends with few frames to look in, is not
  helped.
- A spot of the sky where a different star or a second trail happens to be counts as a match for the pixels it covers.

## Result: not passed (scored once)

Pooled precision 0.148 against the forests' 0.689, and mean precision 0.745 against 0.761; recall was higher in both.
No model ships, and no other rule, offset set or feature definition was tried. Numbers: docs/stages/s4852.md.
