# 3569: time the removal loops and the nearby search on a real frame; both were over, both fixed

Audit item S07 named two suspected hot spots. Thresholds: fix the pixel-replacement loops at 100 ms or more per frame at 42 MP,
and `OutlierGroups.groups(nearby:within:)` at 5% or more of a cloudy frame's classification time.

## How it was measured (2026-12-23)

- Machine: the coordinator iMac Pro (Xeon W-2191B, 18 cores), release build, CPU merge, best of 5 in one process.
- Frame: `LRT_00377-severe-noise.tiff` of `LRT_08_12_2023-a7riiia-3-aurora-topaz`, a cloudy night, 7952x5304, 3 channels, 16 bit.
  Its run was `star -c selective` over frames 375-379, so it had both neighbours.
- 118 groups with 129636 pixels, of which the run's forest removed 11757 and kept 117879.
- `HotSpotMeasurement` (opt-in; its comment has the commands). StarCore cannot link the generated forests, so classification there
  computes every `.all` feature of every group, which is what the forest spends its time on. The cli run's own log had 680 ms for
  this frame, with other frames classifying at the same time.

## Numbers, before the change

| what | time |
| --- | --- |
| remove mask, then mask and blend (`removeAirplanes`) | 48 ms, 55 ms |
| keep mask, then mask and blend (`replaceAirplanes`, `.automatic(true)`) | 297 ms, **327 ms** |
| classification of the frame | 233 ms |
| nearby search over every group | 41.6 ms, **17.9%** of classification (6% of the cli's 680 ms) |
| copy of the image buffer (not a loop, not changed) | 84 ms |

The loops' cost is the mask: every selected pixel lays a mask over its surroundings, on the frame's actor. This frame removes few
pixels; one that removes as many as this one keeps is as slow.

## Decision

- Both are over, so both are fixed. Output is unchanged, and tests compare each with the code it replaced.
- The actor snapshots the selected pixel sets; `RemovalKernel` builds the mask and blends by row in `NativeWork`.
- The search takes candidates from a grid over member bounds centres, and confirms each by pixel inside the box its id covers in
  the id image. That box comes from the pass that builds the image, so an image older than the members is still read as before.
  An image supplied from outside is scanned as before.
- No timing was taken after the change: a measurement run on this Mac is allowed once. To get one, rerun `HotSpotMeasurement`,
  which also prints the plain scan's time.
- The line finder is untouched (decision 2480).
