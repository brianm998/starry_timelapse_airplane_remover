# 2207: Selective removal splits sky from ground with the feathered star-aligned horizon mask

Selective removal used `raiseMaskBy(60)` and a hard switch on mask value 255. It now builds one
replacement layer per frame (`removalReplacementLayer`): `starAlignedHorizonMask(from:)`, feathered by
`horizonFeatherPixels`, blended star-over-earth, as the automatic composite and the detection reference do.

## Pins

Not re-measured in this session: it cannot push branches or dispatch workflows. No threshold number was
changed. `removal-measure.yml` and the Gherkin features `selectiveRemovesOnlyTrails`,
`selectiveHorizonTiff16`, `autoPreservationKeepsAirplanesOutJpeg` still have to be dispatched on the task
branch by the owner; until then the 42 pins and thresholds are unverified against the new output.
