# A static sequence's painted and computed horizons are separate files

Task #1512. The static horizon merge saved its median as `horizonReference/reference.tiff`, the
file the painter saves to, so a merge could overwrite a painting.

- The merge now writes `horizonReference/computed.tiff` and never writes `reference.tiff`.
  Readers take the painted file first, then (stationary sequences only) the computed one.
- Painted means `reference.tiff` with the painter's per-frame marker beside it, or
  `hasStaticReferenceHorizon` set. A lone `reference.tiff` left by an older version is still read
  and reused, and is still deleted when the merged horizon goes stale.
- A painting found on disk without the flag sets the flag before a run takes its settings
  (`StaticReferenceHorizon.repairFlag`). The flag is a recorded artifact input, so a sequence
  processed with the flag off has its merged masks and everything downstream rebuilt once.

Not verified: the owner's sequence, and a real gui or daemon run. The behaviour is covered only by
`StaticPaintedReferenceTests` and the existing suites.
