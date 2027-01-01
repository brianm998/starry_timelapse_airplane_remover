# Putting the horizon network into star

Plan, written 2026-12-31 against `develop` at `298543829`. Nothing here is filed or built into star yet.

**Status, 2027-01-01: on hold.** Check 2 passed, check 1 did not, and check 3 (the network as a guide for star's own search) narrowly missed one of
its four limits. None of the tickets below is to be filed. The results are under "Before any ticket".

## Summary

* **The network is worth shipping for moving cameras, if two checks pass first** (see "Before any ticket").
  * **Whole sequences.** Every score so far compares single frames. star then combines the lines of neighbouring frames, which
    already repairs many single-frame mistakes, so the gain in the finished result may be smaller than the scores suggest.
  * **Licence.** The network started from weights trained on ImageNet, whose terms are unclear for a shipped
    program. Retraining from the Places365 weights, published under CC BY, is the recommended way out.
* **OpenCV can run it on every platform.** star already links OpenCV 4.12; its network module is only switched off in the build.
  No new runtime is needed, and the Mac app, the cli and the desktop client all run the same code.
* **The Neural Engine is not needed for this.** It works, and is faster, but would be a second implementation for Macs only.
* **Cost:** about 25 MB in each installer, about 0.2 s per frame on pronghorn, and 2.9 GB of memory while it runs.
* **Four tickets**, drafted below, once the two checks pass.

## What was measured

The network passed its one-time holdout check on moving cameras. Error is % of image height.

| | frames | star | network (average of 3 runs) |
|---|---|---|---|
| holdout, 2 shoots, average error | 22 | 0.48 | 0.14 |
| holdout, 2 shoots, p95 error | 22 | 2.35 | 0.56 |
| development, 4 shoots, average error | 38 | 0.47 | 0.19 |
| development, 4 shoots, p95 error | 38 | 2.07 | 0.70 |

* Development shoots were scored by networks that never saw that place. The holdout shoots all show one valley, so they count as
  one new place.
* On one development shoot, `10_17_2026-a9-1`, the network is worse: 0.28 against 0.08 in the worst run. It misses faint
  distant hills.
* On stationary cameras star's whole-sequence detector stays far better. The network is not for them.

**Exported and run outside PyTorch** (final network, seed 8). Lines are compared with PyTorch's, at 1024 rows. The first row
used all 38 moving development frames, the others 8 of them.

| how it is run | largest difference | columns that differ |
|---|---|---|
| ONNX in OpenCV 5.1 or ONNX Runtime | none | 0% |
| ONNX in OpenCV 4.12, the version star ships, 50 MB | none | 0% |
| the same, weights stored as 16-bit, 25 MB | 1 row | 0.02% |
| Core ML, Neural Engine | 1 row | 0.65% |
| Core ML, GPU | 1 row | 0.07% |

**Speed on pronghorn**, median ms per frame, with other jobs running (load 30 to 70), so treat these as rough:

| OpenCV 4.12, 1 thread | OpenCV 4.12, several threads | Core ML, Neural Engine | Core ML, GPU |
|---|---|---|---|
| 1350-1440 | 170-390 | 24 | 8 |

* star's own detector takes about 0.8 s of CPU per frame, measured over 10 reduced frames including reading and scoring them. The network takes
  about 1.4 s. Either is small beside the rest of a frame's processing.
* **Not measured:** an Intel processor, Windows, Linux, or a Mac with little memory.

## The four questions

### 1. Licence

This is a reading of published terms, not legal advice.

* **What we have now.** The encoder started from torchvision's ResNet-18. The code is BSD-3-Clause, but
  [torchvision's README](https://github.com/pytorch/vision) says pretrained models may carry terms from the dataset they were
  trained on, and leaves checking to the user. That dataset is ImageNet. Its terms page could not be reached on 2026-12-31, so
  they are unread.
* **The Apache-2.0 ResNet-18s do not settle it.** Those from [Microsoft](https://huggingface.co/microsoft/resnet-18) and
  [timm](https://huggingface.co/timm/resnet18.a1_in1k) were also trained on ImageNet.
* **Recommended: start from [Places365](https://github.com/CSAILVision/places365) instead.** It is the same ResNet-18,
  trained on photographs of places, and its authors publish the weights under CC BY. star would credit them in its notices. The
  photographs themselves belong to their owners, as with any such dataset; the Places site's own terms could not be read either.
* **If Places365 scores worse,** the choice is yours: accept the ImageNet uncertainty, or stop.

**Two related points about training images**

* **Submitted horizons.** One training shoot, `79a13e978e91cd05`, came in through star's horizon submission. Submitters agree that
  their images may be used "to test and improve star" and can have them deleted later. A trained network cannot forget one shoot. Recommended:
  leave submitted shoots out of any network that ships. Then neither the privacy policy nor the submission text has to change.
* **GPL.** star is GPL-3, and there is no settled view on whether weights need their training images published. No statement
  from the FSF was found. Recommended: publish the weights and the training code, and say that the images are private.

### 2. Size and speed

* **25 MB, down from 50 MB,** by storing the weights as 16-bit numbers. OpenCV turns them back into 32-bit when it loads the file. An
  installer grows by about 22 MB for the weights, plus a few MB of OpenCV code.
* **The weights must be tidied before they are halved.** Folding each batch normalisation into its convolution and scaling the layers
  keeps the lines the same. Halving without it moved 5.9% of columns, by up to 8 rows.
* **Memory is the real cost.** A single run peaked at 2.9 GB. star reserves about 0.9 GB for a horizon step and runs several at once.
  So only one network run may be active at a time, and its memory has to be reserved.
* **Thread limits do not work on Macs.** OpenCV used all 36 cores whatever number it was given. One run at a time keeps that in
  check.

### 3. Windows and Linux

Ways to run it:

| | new dependency | platforms | verdict |
|---|---|---|---|
| **OpenCV's network module** | none, a build option | all | **recommended** |
| ONNX Runtime | one native library per platform | all | no gain: same lines, similar speed |
| Core ML | none | Macs | faster, but a second implementation to keep in step |

Three traps, all met while testing:

* **OpenCV 4.12 rejects the network as trained.** It cannot run the step that swaps the colour channels. Moving the swap into the first layer's
  weights fixes that and changes nothing else. OpenCV 5.1, which the Python tools use, does not show the problem, so test on 4.12.
* **Homebrew's headers break the build.** The module needs OpenCV's bundled protobuf 3.19, but the compiler picked up newer protobuf
  and Abseil headers from `/usr/local/include`. Putting the bundled headers first fixes it. In the test build, the system Eigen also had to be off.
* **Core ML at 16 bits gave nonsense at first.** Values inside the network reached 20 million, and 16-bit numbers stop at
  65,504. The same scaling fixes it, so the Neural Engine stays open as a later option.

### 4. Fallback

star uses its own detector, as today, whenever any of these holds:

| situation | why |
|---|---|
| the camera is stationary | star's whole-sequence detector is better |
| you painted horizons that guide this frame | the network has not been tested there |
| the network file is missing or will not load | the run must not fail |
| the line is all sky or all ground | no horizon was found |
| the network is unsure | see below |

* **The network knows when it is unsure.** The measure is how many rows per column are neither clearly sky nor clearly ground
  (probability between 0.1 and 0.9). On moving development shoots it tracks the true error well: rank correlation 0.82 over 114 scores
  (38 frames, 3 runs).
* **No limit worked in check 1.** star was worse than the network on the frames it was unsure about, so falling back there would lose accuracy.
* **It will not catch `10_17`.** There the network was fairly sure (0.5% of the height) and still wrong.
* **No new setting.** The network is used where it applies and nothing changes on screen. An environment variable,
  `STAR_HORIZON_NETWORK=0`, turns it off for tests and support. So there is nothing to translate and no difference between the two
  clients.

## What changes for users

* Moving sequences get a better automatic horizon. Stationary ones are untouched.
* **Unfinished or reopened moving sequences are processed again from the start, once.** Horizons are the first step, so everything after
  them is rebuilt. star already does this when its detector changes (`movingHorizonDetectionAlgorithmVersion`).
* Results may differ slightly between an Intel PC and a Mac, as they can today.

## Before any ticket

These two need the trained networks and the corpus on pronghorn, so they are done here, not in MASON. Either can stop the plan.

**Check 1: does it still win on whole sequences?**

1. Run star normally on full development sequences with a moving camera. Run it again with the network's lines in place of star's per-frame ones.
   For each shoot, use a network that never saw that place.
2. Score the finished lines, after neighbouring frames are combined (`HorizonConsensus`), against the painted frames.
3. On the same data, choose the "unsure" limit and compare star with the network on the frames it selects.

*Go* if the network's average and p95 error are clearly lower than star's, and no shoot is more than twice as bad. `10_17` counts. Comments in
`HorizonConsensus.swift` record star at 0.05% there after combining, and 0.41% on a snowy shoot, so the room differs a lot by shoot.

**Result (2027-01-01): no go.** Places365 networks, seeds 11-13, each leaving the scored place out. Errors are % of frame height after neighbouring
frames are combined, average / p95; the network's column is the mean of its three runs.

| | painted frames | star | network | each run, average |
|---|---|---|---|---|
| `03_01_2025-a9-1`, 1,865 frames | 12 | 0.18 / 1.11 | 0.18 / 0.67 | 0.19, 0.18, 0.18 |
| `05_16_2026-a9-3`, 1,407 frames | 10 | 0.46 / 1.97 | 0.25 / 0.85 | 0.26, 0.22, 0.27 |
| `10_17_2026-a9-1`, first 640 frames of the video | 3 | 0.08 / 0.55 | 0.24 / 0.90 | 0.19, 0.25, 0.27 |
| average of the three | 25 | 0.24 / 1.21 | 0.22 / 0.81 | 0.22, 0.22, 0.24 |
| for comparison: before combining | 25 | 0.45 / 1.97 | 0.27 / 0.96 | |

- **Missed: no shoot more than twice as bad.** `10_17` is 3.0 times as bad, and at least 2.4 times in every run.
- **Missed: average clearly lower.** 0.22 against 0.24 is not clear. Combining halves star's average error but takes only about a sixth off the
  network's.
- **Met: p95 clearly lower**, by about a third. Nearly all of the gain is on `05_16`.
- **The "unsure" fallback does not help.** Where the network is unsure star is worse still: 0.60 against 0.32 on the 19 of 75 scores above 1.3% unsure. No limit tried
  selects frames where star is better, and the network is sure, and wrong, on `10_17`.
- **The network sits low everywhere**: a median of 3 to 7 pixels below the painted line in all three shoots and runs, where star is 1 pixel above. One row
  of the network's input is about 4 pixels of a 4,000-row frame. It also cuts off faint distant hills.
- **The `10_17` masks are not the reason.** They do float above the skyline near the edges, in all three frames. But over the middle 80% of the width, where
  they look right, star is at 0.03 and the network at 0.16.

How it was done: star was not run twice. Its per-frame detector (`develop` at `eaac0e367`) and the network each gave a line for every frame, and both went
through `HorizonConsensus` with the same stored ground alignment and no painted horizons. On the video the replay gave star's own per-frame lines exactly,
and its combined lines to within 1 pixel (16 frames compared). So this does not test what the network's lines would do to the alignment itself. The video's frames
line up with the 199 originals to 0.1 pixel; the originals alone give the same picture (star 0.09, network 0.26).

**Check 3: the network as a guide for star's own search**

Method and limits written 2027-01-01, before any such line was computed.

*Method.* One, with nothing to tune. The network's smoothed line goes into star's guided detector, `CombinedHorizonDetector.detect(image:prior:)`, at full size and
with the search radius star uses around painted horizons (50 pixels either side, `FrameHorizonProcessor.detectionPrior`). Same networks (seeds 11-13, each leaving the
scored place out), same three shoots and 25 painted frames, same combining step and stored alignment as check 1. star's figures are check 1's.

*Go* if all of these hold for the finished lines, after combining:

1. The three-run average error is at most 0.19 (star 0.24), a fifth lower.
2. The three-run average p95 is at most 0.91 (star 1.21), a quarter lower.
3. No shoot is more than twice as bad as star in the three-run average. `10_17` counts, so it may be at most 0.16.
4. Every one of the three runs has a lower average than star.

It is scored once. If it misses, neither the radius nor the method is adjusted to these shoots afterwards. A pass means "worth a fair test on moving shoots from new
places", not "ready to ship", because the idea came from looking at these same shoots.

**Result (2027-01-01): no go, on one limit of the four, by 0.002.** Errors are % of frame height after combining, average / p95; the last two columns are
means of three runs.

| | star | network alone | network as guide |
|---|---|---|---|
| `03_01_2025-a9-1` | 0.18 / 1.11 | 0.18 / 0.67 | 0.19 / 1.21 |
| `05_16_2026-a9-3` | 0.46 / 1.97 | 0.25 / 0.85 | 0.26 / 1.19 |
| `10_17_2026-a9-1` | 0.08 / 0.55 | 0.24 / 0.90 | 0.05 / 0.34 |
| average of the three | 0.242 / 1.208 | 0.223 / 0.807 | 0.165 / 0.912 |
| for comparison: before combining | 0.45 / 1.97 | 0.27 / 0.96 | 0.21 / 1.12 |

1. Met: average 0.165 (limit 0.19).
2. **Missed: p95 0.9119 (limit 0.91).** The limit is not rounded to fit.
3. Met: the worst shoot is 1.04 times star (`03_01`).
4. Met: the runs are 0.160, 0.164 and 0.170.

- **The low offset is gone**: the median is 0 pixels in every run, from 4 to 7 for the network alone.
- **Most of the gain is again on one shoot**, `05_16`. `03_01` does not improve on star, and its p95 is slightly worse.
- **The guided line keeps more large mistakes than the network alone** (p95 0.91 against 0.81), while its average is lower.
- As set beforehand, the radius and method are not adjusted to these shoots. A fresh test needs moving shoots from new places, with its own limits set first.

**Check 2: does it work from the Places365 weights?**

1. Download `resnet18_places365.pth.tar` (45.5 MB, from `places2.csail.mit.edu`). This needs your OK. Its pickle format can run code when opened, so load it
   with `weights_only=True`.
2. Repeat round 3: three runs, each leaving one place out, without submitted shoots.

*Go* if, on the moving development shoots, the three-run average error is at most 0.24 and p95 at most 1.0 (round 3 had 0.19 and 0.70), and every
shoot except `10_17` beats star. These limits are set now, before any result. The holdout is not read again: it is used up for
choosing between versions of this network.

**Result (2026-12-31): go.** Three runs (seeds 11-13) from the Places365 weights, without the submitted shoot, with the line smoothed as in round 3.
Errors are % of frame height; the per-shoot rows are averages of the three runs.

| moving development shoots | star | Places365, average | each run | round 3 (ImageNet) | limit |
|---|---|---|---|---|---|
| average error | 0.47 | 0.215 | 0.267, 0.172, 0.207 | 0.193 | 0.24 |
| p95 | 2.07 | 0.77 | 0.98, 0.58, 0.75 | 0.70 | 1.0 |
| `03_01_2025-a9-1` | 0.31 | 0.12 | 0.12, 0.12, 0.13 | 0.13 | beat star |
| `05_16_2026-a9-3` | 1.17 | 0.41 | 0.64, 0.26, 0.34 | 0.32 | beat star |
| `11_30_2024-a9-1` | 0.33 | 0.06 | 0.11, 0.04, 0.04 | 0.05 | beat star |
| `10_17_2026-a9-1` | 0.08 | 0.26 | 0.20, 0.27, 0.32 | 0.28 | exempt |

- One run of the three (seed 11, 0.267) was above 0.24 by itself. The limit was set on the average, but the network that ships is a single run.
- Without smoothing the average would be 0.26 and p95 1.15, over both limits, so the smoothing step in ticket B is not optional.
- The holdout was not read, so its result (0.14 against star's 0.48) belongs to the ImageNet version only.

**Then, still here:** train the final network on all the allowed shoots, rewrite `export_onnx.py` to produce the 25 MB file (colour swap moved, layers
folded and scaled, 16-bit weights), check it on OpenCV 4.12, and land the file, its credit text and the tool on `develop`. Commit the file to git rather than
fetching it at build time: every build then has it, at 25 MB of history per new version.

## Draft tickets

Not filed. They go to MASON after you approve them and both checks pass. Line numbers are from `298543829` and must be checked again at
filing.

| | ticket | waits for |
|---|---|---|
| A | Build OpenCV with its network module | nothing |
| B | Run the horizon network in StarCpp | A, and the network file |
| C | Ship the network file and its licence in every package | B |
| D | Use it for moving cameras, with the fallback | C |

A is worth nothing alone, so it also waits for both checks.

### A. Build OpenCV with its network module

**Goal.** star's OpenCV library contains `cv::dnn` on macOS, Linux and Windows, in both macOS architectures.

**Approach**
- `opencv/build.sh:187`: drop `--without dnn`. Keep `dnn_tf` and the rest out.
- `opencv/build.sh:251` and `:367`: add `dnn` to `BUILD_LIST`.
- All three: use OpenCV's bundled protobuf with its headers ahead of the system's, and turn off the OpenCL and TFLite parts
  of the module. The linked archives on Linux and Windows must include protobuf exactly once.
- The cache key follows `build.sh` by itself (`opencv/cache_key.sh`). Publish the new prebuilt libraries and update
  `opencv/prebuilt-sha256.txt` the way `opencv.yml` does now.
- `scripts/third-party-notices.py:38`: add `dnn` to OpenCV's entry, and a new entry for protobuf (BSD-3-Clause, text in
  `third_party/licenses/opencv-protobuf.txt` (new)). Regenerate with `--write-all`.

**Acceptance criteria**
- A1: a StarCpp test reads a tiny ONNX network and gets the expected numbers. check: `HorizonNetworkOpenCVTests` (new)
- A2: every build links on macOS arm64 and x86_64, Linux and Windows. check: CI
- A3: `stard` still links with swift-protobuf and no duplicate symbols. check: the daemon build on all three
- A4: notices are current. check: `scripts/test_third_party_notices.py`
- A5: the growth of each release binary is written in the submission. check: review

**Out of scope:** using the network.

### B. Run the horizon network in StarCpp

**Goal.** One call turns a frame into a horizon line plus how unsure the network is, the same on every platform.

**Approach**
- `StarCpp/Sources/StarCpp/HorizonNetwork.cpp` (new), its header in `include/` (new), and a Swift wrapper in `StarCppBridge` (new).
- Port `load_frame` and `smooth_split` from `tools/horizon_learned/common.py` exactly: shrink to 1536x1024 by area, stretch between the 1st and
  99.5th percentile of brightness, square root, blue-green-red order; then the line with its jump cost.
- Return the first ground row of each column and the average number of unsure rows, as a share of the height.
- Load the network once. One run at a time, behind a lock, because `cv::dnn::Net` is not safe to share. Catch every OpenCV exception and
  return a failure: none may reach Swift.

**Acceptance criteria**
- B1: on small committed test images the line is within 1 row of the Python tool's in every column, and identical in at least 98%.
  check: `HorizonNetworkTests` (new), on all platforms
- B2: a missing, cut-off or wrong file gives a failure, not a crash. check: same file
- B3: two callers at once get the same answers as one. check: same file
- B4: time per frame and peak memory on a CI Linux runner and an Intel Mac or Windows runner are written in the submission. check: review.
  Over 15 s a frame goes back to the owner.

**Out of scope:** changing what star does.

### C. Ship the network file and its licence in every package

**Goal.** Every installed copy of star finds the network, and credits its authors.

**Approach**
- `StarCore/Package.swift:77`: copy `Resources/Models` beside `Resources/Classifiers`. Find it through `StarResources`, never `Bundle.module`.
- `cli/packaging/self-test.sh:67`: fail if the file is missing, as for `Classifiers`. Do the same where `star-desktop/build.gradle.kts` stages
  the resources (line 262 on) and for the Mac app.
- `scripts/third-party-notices.py`: an entry for the starting weights and their licence, for all targets.

**Acceptance criteria**
- C1: the packaged cli, desktop client and Mac app each contain the file and can load it. check: the package self-tests in CI
- C2: notices are current and name the weights' authors. check: `scripts/test_third_party_notices.py`
- C3: each installer's growth is written in the submission. check: review

**Out of scope:** downloading the network separately.

### D. Use it for moving cameras, with the fallback

**Goal.** A moving sequence gets its per-frame horizon from the network, and star's own detector wherever the table under "Fallback" says so.

**Approach**
- `StarCore/Sources/StarCore/NetworkHorizonDetector.swift` (new): make the 1600-wide working copy as `detectAtWorkingSize` does, run the network, decide whether to
  fall back, and scale the line up. Log which detector was used and why.
- `StarCore/Sources/StarCore/FrameHorizonProcessor.swift:2476`: call it in the unguided branch only. The guided branch above stays. Check
  `tripodHeadWasMoving`, because a stationary camera can reach this code too when the whole-sequence detector is off.
- `StarCore/Sources/StarCore/ArtifactInputs.swift:266`: raise `movingHorizonDetectionAlgorithmVersion` to 3 and say why in its list.
- Reserve the network's memory on top of the horizon step's while it runs (`Config.horizonReservationFloorMB`, line 842, is 900 MB today). On a
  machine where it does not fit, use star's detector.
- `STAR_HORIZON_NETWORK=0` (also `false`, `no`, `off`) turns it off, read the same way as `STAR_USE_GPU_FOR_MERGE`.
- `horizon_test_bench/Sources/CorpusEval.swift:45`: score moving shoots through the new code and stationary ones as now. Then update
  `horizon_corpus/baseline.json`, for moving rows only. The final network trained on the development shoots, so those rows then guard against
  changes; they no longer measure accuracy.

**Acceptance criteria**
- D1: each row of the fallback table gives star's own line, unchanged. check: `NetworkHorizonDetectorTests` (new), one test per row
- D2: `corpus-eval` gives the same moving scores as the Python tool, to 0.02. check: `test-horizon-corpus`
- D3: stationary scores do not change at all. check: `test-horizon-corpus`
- D4: with two or more horizon steps at once, only one network run is active and the memory ledger holds it. check: a new test
- D5: an old moving sequence is rebuilt once, a stationary one is not. check: `ArtifactInputsTests`
- D6: both clients process a moving sequence. check: the moving-camera Gherkin scenarios

**Both clients:** the change is in StarCore, so the Mac app, the cli and the desktop client get it together. No text changes, so nothing to translate.

**Out of scope:** stationary cameras, painted guidance, and the painter's band tool.

## Risks

* **Little gain after combining frames.** Check 1 finds out before anything is built.
* **New kinds of places.** Training covers 8 places, and only 4 shoots in it move. Cities, trees close to the camera and portrait or very wide
  frames are untested. Every frame is squeezed to 3:2, so those last two deserve a look in check 1 if you have any.
* **Slow or small computers.** Unmeasured until ticket B. The memory rule in D is what protects them.
* **No fresh test left.** The next version of this network needs moving shoots from new places to be judged fairly. New moving shoots help both training and
  testing more than anything else.

## Later, if wanted

* **The Neural Engine.** Worth it only if horizon time starts to matter. The scaled network already runs there, in 24 ms instead of about 200.
* **Stationary cameras.** The network is much better than star's single-frame detector on some of them, but not than the whole-sequence one.
