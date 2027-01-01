# sequence_check: does a horizon line still win on a whole sequence?

What ran checks 1 and 3 of `plans/HORIZON_NETWORK_INTEGRATION_PLAN.md`. It replays star's horizon steps without full star runs: a line for every
frame, from star's detector or the network, goes through `HorizonConsensus` with the stored ground alignment and no painted horizons, and the
result is scored against the corpus masks. Developer tooling, not part of star.

Run everything from the repository root. Results go to `$CHECK_DIR` (default `.build/horizon-train/check1`, not committed).

1. `build.sh` builds `replay`. It uses this checkout's StarCore; the recorded results came from `develop` at `eaac0e367`.
2. Each sequence needs `<dir>/image_0001.tiff` onwards and `$CHECK_DIR/<name>.records.json`, made by `records.py <homography.db> <out>` from the
   star temp folder. `decode.sh` and `align.sh` did this for `10_17`, from its video; `$CHECK_DIR/seq/` holds links to those frames.
3. `run.sh` (check 1): star's lines, the network's for seeds 11-13, and both combined. It reads the networks from
   `.build/horizon-train/round4-seed*/` and the Places365 weights from `.build/horizon-train/places-download/`.
4. `guide.sh` (check 3): star's guided detector with each network line as the rough position, then combined. Needs step 3's lines.
5. With `tools/horizon_learned/.venv/bin/python`: `score.py <name>:<sample id> ...` scores check 1, `score_guide.py` scores check 3 against its limits,
   `unsure.py` and `offset.py` give the plan's remaining figures.

For other shoots, change the lists at the end of `run.sh` and `guide.sh` and at the top of `score_guide.py`, `unsure.py` and `offset.py`. Frames are
assumed to be 6000 x 4000. **Do not tune on the three shoots listed here**: they are used up for choosing a method. Set the limits before scoring.
