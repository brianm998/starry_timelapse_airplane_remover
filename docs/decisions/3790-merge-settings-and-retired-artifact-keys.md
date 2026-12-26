# 3790 — merge settings are the merge stage's, and retired record keys are ignored

Task #4024.

- A setting is recorded under the stage whose artifacts it changes. `pixelThreshold` is read by the
  star and earth aligned merges, not by the fit, and not by the horizon mask merge either (it counts
  every source, where the threshold rejects nothing). The static neighbour counts are read by the
  static earth merge, so they are recorded only for a fixed camera with horizon detection on.
- A key a stage stops recording goes in `ArtifactInputs.retiredKeys`: a stored record that still has
  it is not a change. A key that moves to another stage is also carried there by `inCurrentShape`,
  so a value changed since the old record is still seen. Dropping or moving a key without this
  rebuilds every existing sequence once.
- The earth aligned merge is discarded only when a setting both merges read has changed
  (`earthMergeIsStale`), so switching the cloud-aware merge still leaves it alone.
- The GPU switches change pixels slightly and are still not recorded.
