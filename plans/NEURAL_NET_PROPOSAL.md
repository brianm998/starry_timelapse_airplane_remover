# Neural nets in star: what to use pronghorn and marmot for

A high-level proposal, written 2026-12-27 on `develop` at `5e28d82df`, updated 2026-12-31. No star code has changed.

**Where it stands on 2026-12-31**

* **Use 1, the horizon network: trained, and it passed its holdout check** for moving cameras, 0.14 against star's 0.48. Results
  are under "Use 1". What comes next is in `HORIZON_NETWORK_INTEGRATION_PLAN.md`, which replaces "How it joins star" and "Shipping to every platform" here
  for this network.
* **Use 2, the blob network: not started.**

## Summary

* **Speed is no longer the obstacle.** A horizon network at 1536x1024 takes 14 ms per frame on
  pronghorn's Neural Engine, and the Neural Engine runs beside a busy GPU at almost no cost to it.
* **Training data was the obstacle** for both uses. For horizons, starting from a pretrained network got round it.
* **Built first: a horizon network for moving cameras.** Star's own detector is weakest there.
* **Build second: a small network that looks at each blob's pixels** and helps decide airplane, satellite,
  meteor or junk. It waits for the boosted-tree models, which are trained but were never cleared to ship.
* **Neither makes star faster.** Both are about better results.

## What was read

| document | what it says now |
|---|---|
| `APPLE_SILICON_NEURAL_ENGINE_SURVEY.md` (main checkout, untracked, 2026-09-29) | Written before the hardware arrived, nothing measured. Same two uses, same order. |
| `docs/horizon-learned-segmentation.md`, decision 1513 | The survey's first step was tried in task #1519. Verdict: not yet, only 8 scenes to learn from. |
| `plans/OUTLIER_CLASSIFIER_PROPOSAL.md`, decisions 2162, 2216, 2868 | Boosted trees beat the shipped forests by a wide margin, shipped, were reverted, and are still blocked. |
| `ML_horizon_detection.md` (main checkout) | The old tile classifier: 99.9% on tiles, useless as a horizon. Since deleted. |
| `plans/R7_APPLE_SILICON_RESULTS.md` | GPU work measured on an M5 Max with 36 GB. |

No document describes pronghorn's or marmot's Neural Engine, so pronghorn's was measured for this proposal.

## The machines

| | pronghorn | marmot |
|---|---|---|
| chip | M5 Ultra, 36 CPU cores, 80 GPU cores | M5 Max, 18 CPU cores (from earlier notes) |
| memory | 256 GB | 36 GB |
| Neural Engine | two, 16 cores each | not checked: pronghorn's ssh login to marmot is refused |

Milliseconds per call on pronghorn (median, the slower of two runs, other jobs running), using untrained
Core ML models. Training does not change the speed. Every layer ran on the unit named.

| model | CPU | Neural Engine | GPU |
|---|---|---|---|
| spike's U-Net, 384x256 | 5.1 | 1.1 | 1.4 |
| same U-Net, 1536x1024 | 99 | 14 | 9 |
| U-Net with 4x the weights, 1536x1024 | 266 | 30 | 11 |
| patch classifier, 64 patches of 64x64 | 9.7 | 1.9 | 1.5 |

With the larger U-Net, in frames per second:

| | Neural Engine | GPU |
|---|---|---|
| one stream | 33 | 86-91 |
| two streams | 65 | not measured |
| four streams | 70 | 134-135 |
| four streams on both at once | 70 | 127 |

* **The GPU is faster.** The Neural Engine's advantage is that it is otherwise idle: it kept its full
  speed while the GPU lost about 6%. Star's GPU already does star detection and the merge.
* **Both of pronghorn's engines get used**, but only when calls overlap. Marmot should reach about half
  the throughput if it has one engine, which is an estimate.
* **Training does not use the Neural Engine.** It runs on the GPU, so pronghorn is the training machine.

## Use 1: horizon network for moving cameras

**Where star stands** (nightly corpus run, 2026-12-27, mean error as % of frame height):

| | at the experiment | today |
|---|---|---|
| moving camera | 0.77 | 0.53 |
| stationary camera, whole sequence | 1.33 | 0.34 |

The experiment's network scored 0.70 and 2.06. Star has passed it since, so the bar is higher now.
Stationary cameras are largely solved. The room is in moving cameras, where the worst sample is at 1.17.

**Results, 2026-12-31.** Moving cameras, error as % of frame height, average of the runs. Development shoots were scored by networks that never
saw that place.

| | runs | average | p95 | verdict |
|---|---|---|---|---|
| star, 4 development shoots | | 0.47 | 2.07 | |
| small network | 1 | 0.84 | 3.32 | no |
| deeper network, smoothed line | 3 | 0.42 | 2.00 | no: runs differed too much |
| pretrained encoder (ResNet-18) | 3 | 0.19 | 0.70 | much better, but worse than star on `10_17_2026-a9-1` |
| star, 2 holdout shoots | | 0.48 | 2.35 | |
| pretrained encoder, 2 holdout shoots, read once | 3 | 0.14 | 0.56 | **go** |

* A third holdout shoot has approximate masks. The network missed 0.001% of its sky (star 0.10%) and took no ground for sky (star 0.23%).
* The preset rule allowed no shoot more than twice as bad as star. `10_17_2026-a9-1` broke it (0.28 against 0.08 in the worst run), and you
  chose to go on without that shoot. Its cause is still open. On the other three, the network had 0.16 and star 0.60.
* All the holdout shoots show one valley, and holdout scores come as totals only. So this is one new place, and the rule could not be checked shoot by shoot.
* On stationary cameras star stays far better.

**Why a retry could go differently** (written before the trial)

* **Resolution.** The experiment worked at 256 rows, so one row is 0.39% of the height: nearly today's whole
  error. At 1024 rows it is 0.10%, for 14 ms.
* **More scenes.** The corpus has 11 shoots, 9 of them usable for training. Another 17 were found on the
  attached disks and in `ML_DATA`, and 16 are usable (see "The shoots, checked"). That gives up to 25, short of the 30 the
  experiment asked for, and takes moving-camera shoots from 5 to as many as 11.
* **Cheaper labels.** On stationary shoots, star's whole-sequence detector (0.34) is far better than its
  single-frame one (1.71). Its masks can teach the network, with a person checking one per shoot.
  Moving shoots still need painting.
* **What happened:** the corpus grew to 19 shoots, 13 for development (4 moving) and 6 for holdout (3 moving). The pretrained encoder made
  the difference, not the number of shoots.

**How it joins star** (replaced by the integration plan)**.** As one more voter in `CombinedHorizonDetector`, which already weighs several methods, so
a bad prediction can be outvoted. The experiment only averaged masks and never tried this.

**Go or no-go** (the experiment's rule): clearly better than star on mean and p95 error, with no sample more than twice
as bad. Holdout is read once, for the final candidate.

## Use 2: a network that looks at the blobs

**Where star stands**

* The shipped forests removed 9% of labelled objects in the December test. The boosted trees removed 46%, with far
  fewer wrong removals.
* The boosted trees are not shipped. The check that must pass first has not been run since the revert, and the refit on
  1.0 blobs has not been done, although tasks #2479 and #2480 show as landed.

**So the first step here is not neural.** Finish the refit and run the check. That is the largest known gain, and it
sets the baseline a network must beat.

**Then the network.** It sees each blob in the previous, current and next frame plus the blob's mask, and gives a score per
class. The trees take that score as one more feature. At the measured speed, a crowded frame of 790 blobs
costs about 23 ms on the Neural Engine.

**Labels**

* Four hand-labelled sequences, carried over to 1.0 blobs by overlap. Their pixels are on the `branch` share, which
  pronghorn cannot read today ("RPC struct is bad").
* Synthetic trails from `star-trail-inject`, which come with exact classes.
* A vision model for the uncertain blobs, with a person deciding disagreements. Claude agreed with the hand labels on 38 of 40
  in a blind test. Pronghorn's 256 GB could hold a local model instead; that is untested.

**Go or no-go:** better than the boosted trees on sequences held out of training, and `gherkin/measure-classifier.sh` passes.

## Not proposed

* **Speeding up star detection, warping or the merge.** The Neural Engine cannot run them.
* **Learned keypoints for ground alignment.** A large project, and no help where the ground is pure black.
* **Networks that paint pixels** (denoising, filling in trails). They can invent stars; star uses real neighbouring frames.
* **A cloud mask for the cloud-aware merge.** Plausible as a second output of the horizon network. Revisit if that ships.

## Shipping to every platform

* Train once in PyTorch and export twice: Core ML for Macs, ONNX for Windows and Linux.
* StarCore gets one interface with two backends. If a model cannot load, star behaves as it does today.
* Both exports must agree on a fixed set of frames. Blob decisions near a threshold already flip between platforms
  (BUG-004), and Core ML's 16-bit arithmetic adds another source.
* The main cost was thought to be ONNX Runtime in the Windows and Linux installers. It is not needed: OpenCV, which star already ships, runs the
  horizon network with identical lines once its network module is built in.

## Steps

| step | what | where | done when |
|---|---|---|---|
| 0. Set up | arm64 Python with PyTorch and Core ML tools (**done**); restore the `branch` share and ssh to marmot; correct `CLAUDE.md`; make `train_unet.py` use the GPU (**done**) | pronghorn | a training run uses the GPU |
| 1. Horizon data | **done**: 19 shoots in the corpus, 13 of them for training | pronghorn, owner reviews | was 23 to 25 training shoots |
| 2. Horizon network | **done**: trained at 1536x1024 and scored with `corpus-eval` | pronghorn | **go**, for moving cameras |
| 3. Boosted trees | refit on 1.0 blobs, run the check, ship if it passes | marmot | models shipped, or a measured reason why not |
| 4. Blob network | train and score against step 3 | pronghorn | go or no-go |
| 5. Ship | StarCore interface, both exports, both clients | MASON | per network, only after its "go" |

Steps 1 and 3 do not depend on each other. Training is queued through `mason run` like other heavy work, because pronghorn
also runs MASON's jobs.

**Why step 0 matters**

* The default Python and `uv` on pronghorn are Intel builds carried over from the iMac Pro. They cannot train on the GPU.
  `tools/horizon_learned` now has its own arm64 environment. One training step on random data (batch of 4 at
  1536x1024) takes 164 ms on the GPU and 10.3 s on the CPU, and all the network's layers run on the Neural Engine.
* `CLAUDE.md` still says this machine crashes on the GPU merge. That was the iMac Pro. Whether pronghorn is safe should be
  tested before the rule is dropped.

## The shoots, checked

Checked 2026-12-27: six frames of each shoot by eye, camera motion measured, masks drawn over two to four frames at reduced size.

| shoot | camera | masks today | note |
|---|---|---|---|
| 04_18_2026-a7iv-1 | moving | 24 painted | skyline may be the holdout shoot's |
| 11_30_2024-a9-1 | moving | 104 usable | `LRT_00790` is blank, leave it out |
| 07_27_2024-a9-1 | moving | 43, one per frame | only these frames found |
| 06_04_2024-a7sii-1 | stationary | 1 | only 41 frames found |
| 06_27_2022-a7riii-1 | stationary | 1 | lake with reflections |
| 08_12_2023-a7riiia-3 | stationary | 1 | treeline; 08_11_2023-a7riiia-2 is the same view, so one scene |
| 01_18_2026-a9-1 | moving, slowly | none | only 100 frames |
| 03_21_2026-a9-1 | moving | none | same night as the holdout shoot, and its skyline looks the same |
| 05_15_2026-a9-1 | moving | none | lake, daytime |
| 01_18_2026-m1x-1 | stationary | none | fisheye, strongly curved horizon |
| 03_21_2026-m1x-1 | stationary | none | same night as the holdout shoot, different skyline |
| 05_29_2022-a7sii-3 | stationary | none | lake with reflections |
| 09_24_2022-a7riii-2 | stationary | none | 8-bit JPEG |
| 10_17_2026-a7riiia-1 | stationary | none | mostly daylight and dusk in the frames seen |
| 10_18_2025-fx3-1 | stationary | none | ground is pure black at night; full size for 100 frames only |
| 11_30_2024-fx3-1 | stationary | none | snowy ridge |
| 04_04_2026-a7iv-1 | stationary | none | **not usable**: looks up through trees, no horizon |

**Update, same day: masks checked at full size, five shoots packaged** as `p0-*` in the corpus's `incoming` folder (04_18 is held back).

* The `ML_DATA` masks of 06_04, 07_27 and 06_27 move in coarse steps a few pixels above the ridge. They look computed, not painted, and
  suit "approximate". 06_27 uses the test fixture's mask instead, which follows the ridge.
* The dev sample `p0-03_16_2024-a9-2` also shows a skyline like the holdout shoot's, so the leak described below may already exist.

**As first found:**

* **Six already had masks**, three of them moving, which is where star needs help.
* **Seven stationary shoots need one mask each.** Star can draft them.
* **Three moving shoots need painting**, about 10 to 12 frames each going by the corpus.
* **Holdout leak** (settled: the shoots of that valley are all in the holdout now)**.** 03_21_2026-a9-1, and possibly 04_18_2026-a7iv-1, seem to show the place in the holdout shoot
  03_21_2026-fx3-2. Training on them would make the holdout score look better than it is. Keep them out of
  training or change the holdout. Without both, there are 23 training shoots.

## Risks

* **The horizon network may add less than its scores suggest.** They compare single frames, and star combines neighbouring frames afterwards. The
  integration plan tests that first.
* **Masks made by star teach star's mistakes.** Hence the check per shoot, and only hand-painted masks for scoring.
* **Who made the `ML_DATA` masks is unknown.** They follow the skyline in the frames looked at, at reduced size only.
