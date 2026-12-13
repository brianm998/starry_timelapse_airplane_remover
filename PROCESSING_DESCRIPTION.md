# How `star` Processes an Image Sequence

`star` (the Nighttime Timelapse Airplane Remover) takes a sequence of long-exposure
night-sky frames and produces a corresponding sequence with airplane and satellite
trails (and most other transient bright streaks) removed. This document describes
how it does that, working from a high-level overview down to the specific
algorithms used.

---

## 1. High-Level Description

A timelapse of the night sky shot from a tripod is, frame to frame, *almost* the
same picture: the stars rotate slowly, the foreground is fixed, and any
short-lived bright thing — an airplane, a satellite, a meteor — appears in only
one or two frames before moving on. `star` exploits exactly this redundancy.

For each frame it builds a **clean reference image** by stacking several
neighboring frames and taking a per-pixel median that throws out the brightest
outliers. This is done twice — once with the neighbors aligned on the stars,
once aligned on the ground — and the two are joined along the horizon into an
**auto-processed composite**. Anything that moved between frames is gone from
it.

The top-level modes differ in what they do with that composite:

- **Automatic** — the composite *is* the output. No blobs are found or
  classified and there is nothing to review per frame; every transient,
  meteors included, is removed. This is the default.
- **Automatic with Selective Auto Clean** (`automatic:true`) — the composite
  is the base, and the blob pipeline runs *in reverse*: the original frame is
  compared against the composite, the differences are clustered into
  **blobs** and classified, and the ones worth keeping (meteors, bright
  bolides, fireworks) are copied back from the original.
- **Selective** — the original frame is the base. The same blob pipeline
  runs, and the blobs classified as airplanes or satellites are painted over
  with pixels from the composite. The rest of the frame, clouds included, is
  left as shot. The user can review each frame in a graphical client and flip
  the decision tree's verdict on any blob. This mode is meant for cloudy
  nights, ambiguous events, or anything where you want fine-grained control.
- **Dirty** — the opposite of cleaning: the output is the original minus the
  composite, so everything static goes black and only what moved keeps its
  colour. No blobs.

The blob pipeline (outlier subtraction, blob finding, the decision tree) is
therefore used only by Selective and by Automatic with Selective Auto Clean.

`star` adapts to two very different shooting situations:

- **Static timelapse** — camera doesn't move. One horizon is found for the
  whole sequence, one smoothed sky homography is applied throughout, and the
  ground, which does not move, is median-merged without any warp. Any
  transient bright thing anywhere in the frame is removed, including car
  headlights and low-flying objects near the horizon.
- **Moving timelapse** — panned, tracked, or motion-controlled. Sky and ground
  are aligned separately, each with its own per-neighbor homography; the
  ground is fitted as a camera rotation (§3.2), and every frame's horizon is
  reconciled against the whole sequence along that ground alignment. Ground
  transients are removed here too. The remaining limit is a foreground with
  nothing to track — black or featureless ground, often from shadows clipped
  before export — where the neighbors drop out of the ground merge and ground
  transients pass through.

---

## 2. Technical Pipeline Breakdown

The pipeline is built as a dependency graph of `OperationQueue` operations
constructed in
[`FrameGraphBuilder.build()`](StarCore/Sources/StarCore/FrameGraphBuilder.swift).
Each frame becomes a chain of operations, and the chains are stitched together
where neighboring frames share work (notably horizon merging and homography
validation). The graph is roughly:

```
  per frame:
    ┌────────────────────┐
    │ Horizon Detection  │   ← detects the skyline (moving: per
    └─────────┬──────────┘     frame; static: once, see §3.1)
              ▼
    ┌────────────────────┐
    │ Horizon Merge      │   ← combines neighbor horizons
    └─────────┬──────────┘     into one robust estimate
              ▼
    ┌────────────────────┐
    │ Keypoint Extract   │   ← finds matchable features in
    └─────────┬──────────┘     the sky and (if moving) the earth
              ▼
    ┌────────────────────┐
    │ Homography Compute │   ← warps neighbor frames into
    └─────────┬──────────┘     this frame's coordinate system
              ▼
    ┌────────────────────┐
    │ Alignment Validate │   ← rejects bad warps, smooths
    └─────────┬──────────┘     the homography over time
              ▼
    ┌────────────────────┐
    │ Horizon Consensus  │   ← moving + earth alignment only:
    └─────────┬──────────┘     reconciles every frame's horizon
              ▼
    ┌────────────────────┐
    │ Outlier Detection  │   ← selective modes only: composite
    └─────────┬──────────┘     subtraction and blob finding
              ▼
    ┌────────────────────┐
    │ Final Merge        │   ← median-merge sky and earth into the
    └────────────────────┘     composite; selective modes classify
                               blobs and replace pixels; write frame
```

The orchestrator is
[`ImageSequenceProcessor`](StarCore/Sources/StarCore/ImageSequenceProcessor.swift)
which iterates the input sequence and feeds the graph. The per-frame work
runs inside
[`FrameAirplaneRemover`](StarCore/Sources/StarCore/FrameAirplaneRemover.swift),
which is the largest single file in the project and the central place to look
when tracing what happens to one frame.

### 2.1. Static vs Moving — How the Graph Differs

The graph builder branches on whether the user has declared the timelapse to
be moving (`--moving-camera` on the CLI):

- **Static**: a single horizon-merge operation produces one global horizon
  mask, from the per-pixel median of frames sampled across the whole sequence
  (see §3.1) — there is no per-frame horizon detection at all. Homography validation then finds the
  median homography across the whole sequence and applies it uniformly
  (`validateStaticStarAlignment` in
  [`AlignmentValidationOp.swift`](StarCore/Sources/StarCore/AlignmentValidationOp.swift)).
  The ground needs no warp, so no earth keypoints or earth homographies are
  computed; the ground half of the clean reference is the median of the
  neighbors' unwarped ground.
- **Moving**: each frame's horizon merge depends only on its local neighbors,
  and after alignment a single consensus step re-derives every frame's horizon
  from the whole sequence's detections (§3.2).
  Sky and earth each get per-frame homographies, validated for consistency
  across neighbors (`validateMovingStarAlignment`,
  `validateMovingEarthAlignment`) rather than replaced by one global one.
  Earth alignment is on by default (`allowEarthAlignment`), so the ground
  portion of the clean reference is built from neighbor frames as well —
  except where the ground cannot be tracked confidently, in which case that
  neighbor drops out, and with none left the ground falls back to the
  original frame (a `StarWarning` says so) and ground-level transients pass
  through untouched.

### 2.2. Automatic vs Selective in Code

The clean mode is a single enum
([`CleanMethod.swift`](StarCore/Sources/StarCore/CleanMethod.swift)):

```swift
public enum CleanMethod {
    case automatic(Bool)   // Bool = "Selective Auto Clean": restore kept blobs
    case selective
    case dirty             // original − composite; the old dirtySky/dirtyEarth decode as this
}
```

`CleanMethod.usesOutliers` decides whether the blob pipeline runs at all: it
is false for `.automatic(false)` and `.dirty`, which then have no outlier
step in the graph and no subtraction image. In
[`MergeOp`](StarCore/Sources/StarCore/MergeOp.swift):

- `.automatic(false)`: `finishAuto(useOutliers: false)` writes the
  auto-processed composite (`createAutoProcessedImage`) as the frame.
- `.automatic(true)`: the decision tree classifies every blob, then
  `finishAuto(useOutliers: true)` starts from the composite and copies the
  blobs classified as worth keeping back from the original.
- `.selective`: the decision tree classifies every blob, then
  `finishSelective()` starts from the original and replaces the blobs
  classified as airplanes with pixels from the composite. The user can then
  flip any verdict in a graphical client and re-finish the frame; the review
  starts from the tree's choices, not from scratch.
- `.dirty`: `finishDirty()` writes original − composite per channel.

The CLI runs every mode end-to-end, selective included (it writes the
frames with the tree's verdicts); changing individual verdicts needs a
graphical client.

---

## 3. Low-Level Technical Detail

This section describes how each stage actually works.

### 3.1. Horizon Detection

Horizon detection produces a binary mask the same size as the input image,
where white = sky and black = ground. (The convention is enforced everywhere
in the codebase; see e.g.
[`HorizonAccumulator.swift`](StarCore/Sources/StarCore/HorizonAccumulator.swift).)

`star` runs several methods in parallel and then ranks the results.

- **Otsu thresholding + Canny edges**
  ([`CombinedHorizonDetector.swift`](StarCore/Sources/StarCore/CombinedHorizonDetector.swift)).
  Otsu's method finds the histogram split between dark (ground) and bright
  (sky) pixels by maximizing inter-class variance.<sup>[Otsu 1979]</sup>
  Canny edge detection<sup>[Canny 1986]</sup> is run with several
  parameter combinations, including with and without the L2 gradient norm.
- **Dynamic-programming horizon**
  ([`CombinedHorizonDetector.swift`](StarCore/Sources/StarCore/CombinedHorizonDetector.swift)).
  The horizon is modelled as the lowest-cost path across the image, where
  per-column cost combines a Sobel-gradient term, a Canny-edge term, and a
  smoothness penalty (`smoothnessLambda`) that punishes large vertical jumps
  between adjacent columns. A grid search over the parameter space picks
  the best result, which is upscaled back to full resolution.
- **SIOX-style band segmentation** is the third base method. The three
  base results are median-combined (with outliers dropped) and the
  combination is then refined by a **Random Walker** solver
  ([`StarCpp/.../RandomWalkerHorizon.cpp`](StarCpp/Sources/StarCpp/RandomWalkerHorizon.cpp)),
  trying several brush radii and keeping the best-scoring result.

Each candidate horizon is scored by
[`AdaptiveHorizonDetector`](StarCore/Sources/StarCore/AdaptiveHorizonDetector.swift):

- `smoothnessScore` — penalizes high derivative variance (real horizons
  change gradually).
- `edgeAlignmentScore` — rewards alignment with the Canny edge map.
- `coverageScore` — rejects degenerate "all sky" or "all ground" masks.
- `localConsistencyScore` — penalizes single-pixel spikes.
- `cropBoundaryScore` — multiplier that suppresses flat lines pinned to a
  crop edge (a common failure mode).

For moving timelapses with no painted reference, detection runs on a copy
of the frame shrunk to 1600 px wide and the answer is scaled back up: the
Random Walker's brush radii are fixed pixel counts, which are a sliver of a
6000 px frame and a useful search at 1600. Those per-frame horizons mask the
keypoints; once the ground has been aligned they are combined into the
horizon the composite uses (end of §3.2).

For static timelapses the horizon is found once, not per frame
([`TemporalHorizonDetector.swift`](StarCore/Sources/StarCore/TemporalHorizonDetector.swift)).
48 frames spread from first to last are shrunk to 1600 px wide and
median-combined per pixel. Everything that makes a night frame hard to read
moves — stars, clouds, aurora, noise — and the terrain does not, so the
median is a clean, sharp image of the landscape under a starless sky. The
detector above runs on it for a first guess, and
[`HorizonBoundaryRefiner`](StarCore/Sources/StarCore/HorizonBoundaryRefiner.swift)
then picks the best sky-above/ground-below line in each column within a
corridor around that guess (a dynamic programme over column-local brightness
levels and bright-to-dark edges), which follows tree tips and distant
mountains the detector's smoothing removes. Against the user's painted
horizons this took the worst sequence measured from 15.6% of the frame
height off to 0.06%. Setting `useTemporalStaticHorizon` to false in
config.json restores the older path: every frame detected, accumulated as a
per-pixel vote count
([`HorizonAccumulator.swift`](StarCore/Sources/StarCore/HorizonAccumulator.swift))
and finalized by majority vote.

### 3.2. Frame-to-Frame Alignment

Alignment is the step that makes a per-pixel median possible. `star`
delegates it to OpenCV via the `StarCpp` C++ bridge in
[`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp).

The process per neighbor pair is:

1. Detect keypoints and descriptors with **AKAZE**<sup>[Alcantarilla
   2013]</sup>
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp))
   and **SIFT**<sup>[Lowe 2004]</sup>
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp)),
   capped by `maxKeypoints`. Two detectors are used because they have
   different failure modes — AKAZE handles low-contrast sky better, SIFT is
   more robust to scale changes.
2. Match descriptors. Brute-force `cv::BFMatcher` with `NORM_L2`
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp))
   for SIFT, falling back to `cv::FlannBasedMatcher`
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp))
   for the AKAZE pass. Lowe's ratio test filters out ambiguous matches.
3. Compute a homography with `cv::findHomography(..., cv::RANSAC, 10)`
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp))
   — RANSAC<sup>[Fischler & Bolles 1981]</sup> with a 10-pixel
   reprojection threshold rejects mismatched keypoints (which matters a
   lot when your scene is mostly noise and stars).
4. Apply the homography with `cv::warpPerspective`
   ([`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp)).

Sky keypoints use the horizon mask to reject ground keypoints, which would
otherwise pollute the sky alignment with un-rotated foreground. On a moving
sequence with earth alignment on, keypoint extraction is done a **second**
time on the ground region, and the two homographies are stored separately;
the clean reference uses the sky homography above the horizon and the earth
homography below it. A static sequence skips the earth pass entirely: its
ground does not move, so it is merged unwarped.

The ground of a moving sequence is not fitted as a general homography. A
panning head turns the camera about its own centre, so the ground moves as
`K R K⁻¹` — a 3-D rotation `R` seen through the lens intrinsics `K`. On a
wide lens that moves the edges of the frame noticeably further than the
middle, which a shift-and-rotate fit gets wrong and smears in the merge.
Exported frames rarely carry the focal length, so it is estimated per frame
from how the ground moves across the width of the frame; where the ground is
too dark, or moves too little, to show that, the frame is aligned without
the edge correction. Each earth homography's RANSAC consensus is checked,
and one without enough agreement is thrown out, so an untrackable neighbor
drops out of the ground merge instead of smearing it.

`AlignmentValidationOp`
([`AlignmentValidationOp.swift`](StarCore/Sources/StarCore/AlignmentValidationOp.swift))
then sanity-checks the result. For static sequences it computes the
median homography across the whole sequence and applies it to every
frame. For moving sequences there is no single answer to converge on, so it
checks each frame's homographies for consistency against its neighbors' —
sky and earth separately — and replaces the ones that disagree with a
retargeted homography from the nearest good frame.

For moving sequences the ground alignment then feeds back into the horizon
([`HorizonConsensus.swift`](StarCore/Sources/StarCore/HorizonConsensus.swift)).
Every fourth frame's detected horizon within ±400 frames is carried into each
frame along the ground, and each column takes the densest cluster of those
lines, favouring the frames nearest in time. A detection that is wrong for a
while — a dark cloud bank on the ridge, read as ground for two hundred frames —
is outvoted by the frames before and after it, where the ridge was clear; where
the long span and a ±64-frame one disagree by less than 2% of the height, the
shorter, more precise one is kept. The chains are built from camera rotations,
with one focal length for the sequence — the one that makes carried lines agree
best, found from the sequence itself, since exported frames carry no lens data.
The ground is now fitted as a rotation in the first place; sequences aligned
before that stored 4-DOF similarities, which cannot represent a pan's
perspective and drift when chained over hundreds of frames, and they are
re-expressed as rotations the same way. The
result is the horizon the outlier subtraction and the final composite use; the
per-frame masks still mask the keypoints. Against painted horizons on four
moving sequences it took a cloudy stretch from 1.9% of the frame height off to
0.1%, halved the error on a clean sequence, and made none measurably worse.
Setting `useHorizonConsensus` to false in config.json turns it off.

Painted reference horizons anchor it rather than replace it. A painted frame's
line is its painting; every other frame's line is corrected by the painted
frames either side of it, by as much as the consensus is wrong at them (both
carried along the same chain, so chain error largely cancels), and the
correction fades with the distance to the nearest painted frame. So a user can
paint where the consensus goes wrong — a mistake every frame shares, such as
moonlit snow read as sky — and keep the consensus everywhere else. Tested by
leaving each painted frame out in turn, it took the snow sequence from 0.41% to
0.34% of the height and was never worse than the consensus alone. Repainting a
reference rebuilds the consensus lines of the frames it affects before they are
merged again.

Last, each frame's line is averaged with its neighbours' within ±16 frames,
carried into it along the ground. The vote changes its members every fourth
frame, and a column sitting between two clusters (trees against the slope behind
them) flips between them as it does; played as a video, those were short lines
dancing along the horizon. The average removed nearly all of them (frames with a
jump of more than 0.4% of the height: 65-100% → 0-11% on four sequences) without
costing any accuracy against the painted horizons.

It runs as a processing step of its own, with its own row in the progress
display, and draws each frame's line as a mask beside the detected and merged
ones, so the "horizon consensus" view mode shows it. The horizon line overlay
draws every kind of line a frame has (detected, merged, consensus and painted),
each in its own colour and each switched on or off separately.

### 3.3. The Clean Reference: Sigma-Clipped Median Stack

This is the single most important step. For each frame `F`, `star`
gathers `N` neighboring frames warped into `F`'s coordinate system and
builds a per-pixel "what *should* this pixel look like" image via a
**sigma-clipped median** in
[`ImageAligner.cpp`](StarCpp/Sources/StarCpp/ImageAligner.cpp):

```
for each pixel (x,y), each channel:
    collect values v_0 … v_{N-1} from the N aligned frames
    sort them
    compute mean μ and standard deviation σ of the sorted values
    threshold T = μ + k·σ
    discard any value above T (these are the airplane/satellite hits)
    output = median of the remaining values
```

This is the standard "kappa-sigma clipping" used in astrophotographic
stacking.<sup>[Howell 2006, *Handbook of CCD Astronomy*]</sup> The
intuition: airplane and satellite trails appear in only one frame at a
given (x,y) and they make that frame *brighter* than the others, so they
sit at the top of the sorted list and are rejected. A pure plain median
would also reject them, but the sigma clip handles the case where two
neighboring frames happen to catch the same trail (sigma-clip rejects
both; a plain median would split them and bias the result upward).

With a horizon, two such stacks are built — one from sky-aligned warps, one
from the ground (earth-aligned warps on a moving sequence, the unwarped
neighbors on a static one) — and combined using the horizon mask via
`PixelatedImage.apply()` in `createAutoProcessedImage`
([`FrameAirplaneRemover.swift`](StarCore/Sources/StarCore/FrameAirplaneRemover.swift)).
The result is the auto-processed composite: the output of Automatic mode,
and the reference the other modes compare against. When earth alignment is
*not* available on a moving sequence — switched off, or every ground
homography rejected for want of RANSAC consensus — the ground portion is
just the original frame's ground, so nothing on the ground is removed.

`--cloud-aware-merge` (`cloudAwareMerge`, off by default) adds a second sky
merge aligned to the clouds' own motion and blends it in wherever it
explains the frame better, with the stars put back, so fast clouds keep
their shape instead of coming out as banded repeats of their edges.

### 3.4. Outlier Subtraction

§3.4–§3.6 are the blob pipeline, which runs only in Selective and in
Automatic with Selective Auto Clean (`CleanMethod.usesOutliers`). Plain
Automatic and Dirty never reach it.

The original frame minus the composite (`loadOrCreateAlignedReference`,
shared with the dirty method so both subtract the same thing) is computed in
[`PixelatedImageBridge.cpp`](StarCpp/Sources/StarCpp/PixelatedImageBridge.cpp):

```cpp
cv::subtract(originalGray, referenceGray, diff);
cv::max(diff, 0, diffClipped);   // clip negatives to zero
```

Both inputs are converted to the same depth and made grayscale first.
Negative differences (the original is *darker* than the reference) are
clipped to zero. The resulting "subtraction image" is bright wherever
the original frame has something the median composite did not — by
definition, transient bright objects.

### 3.5. Blob Finding

The subtraction image is fed into `BlobFinder`
([`BlobFinder.swift`](StarCore/Sources/StarCore/BlobFinder.swift)),
which does flood-fill connected-component analysis with adaptive
brightness thresholds (`minPixelIntensity`, `startMinContrast`,
`endMinContrast`). Each connected region becomes a `Blob`
([`Blob.swift`](StarCore/Sources/StarCore/Blob.swift)) holding
its pixel set, bounding box, and per-pixel brightness deltas relative
to the reference.

The detection level — `mild`, `strong`, `stronger`, `excessive`
([`DetectionType.swift`](StarCore/Sources/StarCore/DetectionType.swift))
— controls how aggressive the thresholds are. `mild` is 2-4× faster but
will miss the dimmest trails; `excessive` finds far more candidates at
the cost of much longer runtime and many more false positives that the
classifier then has to throw out.

After the initial blob set is found, the preset's step list runs these
refinement passes, in this order
([`AbstractBlobProcessor.swift`](StarCore/Sources/StarCore/AbstractBlobProcessor.swift),
one `*BlobProcessor.swift` per detection level):

- **Matrix Hough connector** (`HoughLineMatrixBlobConnector`,
  `.houghLineMatrixBlobConnector`) is in every preset, but it gets zero
  tiles in every one of them (the presets pass `overlapPercent: 20` and
  `mat_wrapper_split` reads a fraction; see
  [`docs/decisions/1921-gherkin-removal-red-tiling-reverted.md`](docs/decisions/1921-gherkin-removal-red-tiling-reverted.md)),
  so today it does nothing.
- **Linear blob connector** (`LinearBlobConnector`, `.linearBlobConnector`)
  runs in every preset and uses the **Kernel Hough
  Transform**<sup>[Fernandes & Oliveira 2008]</sup>, the `kht` C++ target of
  [`StarCpp/`](StarCpp/), through
  [`HoughLineFinder.swift`](StarCore/Sources/StarCore/HoughLineFinder.swift)
  ([`LinearBlobConnector.swift`](StarCore/Sources/StarCore/LinearBlobConnector.swift))
  to find collinear blob fragments and merge them into a single trail.
  Airplane trails are usually broken into pieces by the brightness
  threshold; KHT is what reassembles them. A `LinearBlobExtender` step
  exists for custom step lists, but no preset uses it.
- **Blob line trim** (`BlobLineTrim`, `.blobLineTrim`) runs in every preset.
- **Small-blob removal** (`.smallBlobRemover`) discards specks too small to
  be plausible trails. The mild, strong and stronger presets run it;
  excessive does not.

### 3.6. Decision Tree Classification

Each blob is wrapped in an `OutlierGroup`
([`OutlierGroup.swift`](StarCore/Sources/StarCore/OutlierGroup.swift))
and fed to a decision tree classifier
([`SwiftDecisionTree.swift`](StarCore/Sources/StarCore/SwiftDecisionTree.swift),
[`OutlierGroupClassifier.swift`](StarCore/Sources/StarCore/OutlierGroupClassifier.swift)).
Features used include:

- Size (pixel count) and bounding-box aspect ratio.
- Mean and peak brightness above the local reference.
- Linearity score from the KHT line fit (`lineIntensityScore`,
  `linePixelScore`).
- Position relative to the horizon.
- Brightness along the image border (`borderBrightness`,
  [`OutlierGroupFeature.swift`](StarCore/Sources/StarCore/OutlierGroupFeature.swift)),
  which flags blobs hugging the image edge such as vignetting.
- Whether a similar blob exists in neighboring frames (truly stationary
  objects like stars are filtered out earlier; airplane trails are
  short-lived but a meteor lasts only one frame, which is part of how
  meteors get distinguished from satellites).

The trees themselves live in `StarDecisionTrees/` as a separately
compiled static library — this is generated source code produced by
[`decision_tree_generator/`](decision_tree_generator/) from a
hand-validated training set. Generating new trees is a separate offline
process and ships as part of `star` as compiled `.a` libraries (one
per platform).

In **selective** mode a "this is a plane" verdict marks the blob for
replacement with the composite; in **Automatic with Selective Auto
Clean** a "keep this" verdict marks it for restoring from the original.
Either way the verdicts are applied when the frame is finished, and a
graphical client lets the user flip any of them and finish the frame
again.

### 3.7. Pixel Replacement

Pixels are copied from one image onto the other — composite onto the
original in Selective, original onto the composite in Automatic with
Selective Auto Clean — with a soft alpha falloff at the blob's edge so
the seam isn't visible. The mask is built in
[`RemoveMask.swift`](StarCore/Sources/StarCore/RemoveMask.swift)
as a circular gradient — fully opaque inside, fading linearly to
transparent across a configurable distance — and applied in
`replaceAirplanes()` / `removeAirplanes()` in
[`FrameAirplaneRemover.swift`](StarCore/Sources/StarCore/FrameAirplaneRemover.swift).
Near the horizon the blend is biased toward the earth-aligned
reference (within ~60 pixels of the horizon line) so trails that
straddle the skyline don't pull foreground colors into the sky or
vice versa.

### 3.8. Output

Cleaned frames are written by `FrameSaveQueue` and then optionally
muxed back into a video (from a graphical client, or `star --render-video`)
using `ffmpeg` via
[`FFmpegCodec.swift`](StarCore/Sources/StarCore/FFmpegCodec.swift) /
[`FFmpegMuxer.swift`](StarCore/Sources/StarCore/FFmpegMuxer.swift).

---

## 4. CLI vs GUI

### CLI (`star`)

Located in [`cli/Sources/star/`](cli/Sources/star/). Defined as an
`AsyncParsableCommand`. Notable options
([`StarCli.swift`](cli/Sources/star/StarCli.swift)):

| Flag | Purpose |
|---|---|
| `-c` / `--clean-method` | `automatic` (default), `automatic:true`, `automatic:false`, `selective`, or `dirty` |
| `--moving-camera` | The camera moved: per-frame horizons and homographies, earth alignment, horizon consensus |
| `--no-horizon` | Skip horizon detection entirely (the sky alignment covers the whole frame) |
| `-d` / `--detection-type` | Blob detection level, selective modes only: `mild`, `strong`, `stronger`, `excessive` |
| `--cloud-aware-merge` | Keep fast clouds intact in the sky merge (§3.3) |
| `-o` / `--output-path` | Where to write the cleaned frames |
| `--render-video` / `--video-path` | Render the output frames to a video after the run |
| `-w` / `--write-outlier-group-files` | Persist blob data for later GUI review (selective modes) |
| `-W` / `--write-outlier-classification-values` | Persist classifier feature data for tree training (selective modes) |
| `-L` / `--last-frame` | Stop early at frame N |

The CLI can run any mode end-to-end, including selective, where it writes
frames with the decision tree's verdicts applied. What it *cannot* do is
change those verdicts: to keep or remove individual blobs, open the
project in a graphical client and re-finish the frames there.

### Graphical clients

There are two, kept in step with each other: `Star.app`, a SwiftUI app
for macOS in [`gui/star/`](gui/star/), and Star Desktop, a Kotlin/Compose
app for Windows and Linux in [`star-desktop/`](star-desktop/) that drives
the same core through the `stard` daemon. They can:

- Drive the full pipeline, with live progress per frame.
- Render any frame at any stage of the pipeline (original, subtraction
  image, blob overlay, classifier verdict, final).
- Show the per-blob classifier output and let the user toggle individual
  blobs on/off — this is the validation step that selective mode needs.
- Let the user adjust horizon, alignment, and detection parameters and
  re-run individual stages without re-running the whole sequence.
- Mux the result back into a video.

Reviewing selective-mode blobs needs one of these. Automatic mode works
anywhere and behaves identically.

---

## 5. What `star` Is Good and Not Good At

**Good at:**

- Static timelapses, clear skies, normal exposure times. Plain
  `--clean-method automatic` removes every airplane and satellite with
  no per-frame decisions at all.
- Moving timelapses whose foreground has visible detail: sky and ground
  are both aligned and cleaned.
- Long sequences (hundreds to thousands of frames). The sigma-clipped
  median gets dramatically more reliable as `N` grows.
- Sequences with mild camera drift. The RANSAC homography handles
  small, slow tripod settling.
- Preserving stars: even though stars are bright points, they appear
  in *every* frame at the same place after sky alignment, so they are
  by definition *not* outliers and survive the median.

**Not good at:**

- **Moving timelapses with untrackable ground.** A foreground that is
  black or featureless — often shadows clipped before export — gives
  the earth alignment nothing to fit. Those neighbors are rejected, the
  ground below the horizon falls back to the original frame, and ground
  transients (headlights, low aircraft near the horizon) pass through.
  `star` raises a warning when this happens.
- **Fast-moving clouds.** Clouds change fast enough that a "clean
  reference" of a cloud isn't really clean — the median will smear.
  Try `--cloud-aware-merge`, or use selective mode so cloudy frames
  keep their original pixels outside the removed blobs.
- **Dawn / dusk.** Rapid global brightness changes make alignment
  harder, and in the selective modes confuse the subtraction step (the
  reference is dimmer than the original everywhere, not just at
  airplane trails), generating many false positives.
- **Very short sequences (< ~5 frames).** Too few samples for the
  sigma-clipped median to reject outliers reliably.
- **Meteors and bolides** — these *will* be removed in pure
  automatic mode, which removes everything that moved; and the
  classifier can mistake them for airplane trails (single-frame bright
  streaks). Use
  `--clean-method automatic:true` to run the selective preservation
  pass that puts them back, or use `--clean-method selective` and
  approve them in the GUI.

---

## 6. Build & Distribution

`star` is Swift Package Manager based. The package layout:

- [`StarCore/`](StarCore/) — pure Swift core library, depends on
  `StarCpp`, `logging`, `Semaphore`. Contains all of `FrameAirplaneRemover`,
  the operation graph, blob/horizon code.
- [`StarCpp/`](StarCpp/) — pure C++/Swift bridge to OpenCV. Internally
  three targets: `kht` (C++ Kernel Hough Transform), `StarCppBridge` (the
  OpenCV wrapper) and `StarCpp` (a thin Swift façade).
- [`StarDecisionTrees/`](StarDecisionTrees/) — generated C++/Swift
  code containing the trained classifiers, compiled to a static
  library per platform.
- [`opencv/`](opencv/) — OpenCV is built locally as a static archive
  (`libopencv2.a`) for each target platform. Built in tree, not via
  a system package, so the binary is fully self-contained.
- [`ffmpeg/`](ffmpeg/) — `ffmpeg` and `ffprobe` are built from source, static, with GPU
  support (VideoToolbox, NVENC, AMF, ...), universal (arm64+x86_64) on macOS, and bundled
  next to the executable in the app for video import/export. See
  [`ffmpeg/README.md`](ffmpeg/README.md).

### Per-platform release scripts

All three follow the same shape: build OpenCV statically, build the
decision-tree library, build the CLI, then package.

- [`release_darwin.sh`](release_darwin.sh): builds OpenCV → builds
  StarDecisionTrees → builds CLI → builds GUI → packages both as
  `.pkg` installers via `pkgbuild`/`productbuild`. Universal binaries
  for arm64+x86_64. Code-signed and notarized via `release_install.sh`
  inside the GUI directory.
- [`release_linux.sh`](release_linux.sh): builds OpenCV → builds
  StarDecisionTrees → builds the CLI → packages as a `.deb` via
  `dpkg-deb`. CLI only; Star Desktop is packaged separately from
  [`star-desktop/`](star-desktop/). Requires Swift toolchain
  from swift.org plus the system dev packages
  (`cmake make pkg-config libeigen3-dev zlib1g-dev libpng-dev
  libtiff-dev libjpeg-dev`).
- [`release_windows.sh`](release_windows.sh): the same for Windows,
  packaged as a `.zip` and an NSIS installer. CLI only.

### What's bundled in a release

- The `star` CLI binary (statically linked against OpenCV and
  StarDecisionTrees).
- In the GUI app and the desktop app's bundle, a bundled `ffmpeg` and `ffprobe`
  for video I/O. The CLI works on image sequences and does not use them.
- The compiled decision-tree static library, baked into the binary.

The result is a single drop-in installer per platform with no
external runtime dependencies beyond the OS itself.

---

## References

- Otsu, N. (1979). *A Threshold Selection Method from Gray-Level
  Histograms.* IEEE Trans. Systems, Man, and Cybernetics, 9(1).
- Canny, J. (1986). *A Computational Approach to Edge Detection.*
  IEEE PAMI, 8(6).
- Lowe, D. G. (2004). *Distinctive Image Features from Scale-Invariant
  Keypoints.* IJCV, 60(2).
- Alcantarilla, P. F., Nuevo, J., Bartoli, A. (2013). *Fast Explicit
  Diffusion for Accelerated Features in Nonlinear Scale Spaces*
  (AKAZE). BMVC.
- Fischler, M. A., Bolles, R. C. (1981). *Random Sample Consensus*
  (RANSAC). Comm. ACM, 24(6).
- Fernandes, L. A. F., Oliveira, M. M. (2008). *Real-time line
  detection through an improved Hough transform voting scheme*
  (Kernel Hough Transform). Pattern Recognition, 41(1).
- Howell, S. B. (2006). *Handbook of CCD Astronomy* (2nd ed.) —
  kappa-sigma clipping for astrophotographic stacking.
