# 2257: remember frames a partial run rebuilt under other settings

`artifact_inputs.json` is one record per sequence, so a partial-range run cannot write it.
That left a hole: change a setting, process a few frames, change it back, and the next
run found the record matching and kept those frames' artifacts for good.

Decision: a partial run that rebuilt frames under settings differing from the record (or
with no record) writes `artifact_inputs_partial.json` (`PartialBuilds`): one entry per
distinct settings set, with the frames it covers per stage range (horizon, keypoint,
output). Later runs compare their settings with each entry via `staleStages(comparedTo:)`
and delete the stale stages' artifacts for the entry's frames within the run's ranges. A
whole-range run writes the record and removes the marker. With
`reprocessOnSettingsChange` off a partial run leaves the marker alone.

Rejected: a full per-frame record (thousands of copies, and the comparison and deletion
code would go frame by frame), and a marker without the settings (it would rebuild frames
for nothing when the next run uses exactly the settings they were built with).
