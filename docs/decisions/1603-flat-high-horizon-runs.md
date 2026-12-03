# 1603 — repair flat high horizon runs after the walker

Decision: add `repairDetachedFlatRuns` to `suppressSpikes` rather than widen `boundedBySeed`'s band.
A real skyline does not hold within 1px over width/40 columns; band-edge and seed-clamp artifacts
do. Only runs above their surroundings are touched, so a flat horizon level with its neighbours,
cliffs and nil columns are unchanged. Known limit: a flat run covering most of the width (a7riii
aurora per-frame) is only partly fixed; a seed-witness repair is a follow-up.
