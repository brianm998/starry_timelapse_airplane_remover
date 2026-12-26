# 3733 — the slope check is judged against measured warps only

A warp with no matrix carries deviation 0. Counted in the median of `deviation/frameDistance`, three or more failed neighbors of
eight pulled it down, and five made it 0, so good warps were marked suspect.

- The median is over entries with a matrix, at a distance above 0. An entry with no matrix is always suspect, as before.
- A median below 0.1 per frame means the slope check does not apply (the ±8% band would be under 0.008, below fit noise, and
  identity fits would all fail it). The magnitude and translation checks still apply.
- An entry for the frame itself is in neither `good` nor `suspect`, and is not counted in `compositeDeviation`.
- `compositeDeviation` is still NaN for a set with no matrix: `MappingTests` asserts it, and the task said to leave it.

## Output

Static sequences: the model set is picked from sets with no suspect (or, failing that, sets with every matrix), so failed warps
never reached it; only a median below 0.1 changes anything. Moving sequences in which some alignments failed: the surviving
warps are judged against a different median, so a frame may now keep its measured set where it was sent to repair, and its
output changes. The removal baselines (`gherkin/measure-removal.sh`, `removal-measure.yml`) were not run in this task's session;
their datasets are one static tripod sequence.
