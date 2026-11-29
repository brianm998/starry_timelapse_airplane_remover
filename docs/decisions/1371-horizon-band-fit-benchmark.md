# 1371: sky tracking is not adopted over the painter's band fit (benchmark verdict REJECT)

Measured on 63 painted pairs in 10 sequence groups, 5 simulated bands each (plans/horizon-band-fit-benchmark.md, raw CSV beside it).
Sky tracking beat the current fit at follow±250 in 4 of 10 groups only, and was worse than 1.25x in several groups at ±400 or
straight bands (clouds, glow, snow, a second dark edge in the band). The wiring task should not rely on it as a replacement as is;
tuning is a follow-up for the owner to decide. `horizon_test_bench band-fit` reproduces the numbers.
