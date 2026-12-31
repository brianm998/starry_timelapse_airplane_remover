// ImageAligner.h — Pure C API for image alignment operations
#pragma once

#include "starcpp_bridge_types.h"

#ifdef __cplusplus
extern "C" {
#endif

// --- Neighbor info for alignment ---
typedef struct {
    const char      *filename;
    const char      *maskFilename;  // nullable
    OCVFeatureSetRef keypoints;     // nullable, NOT owned (caller manages)
    int              frameIndex;
} AlignmentNeighborData;

// --- Median merge ---
//
// The median merges here warp nothing, so every source covers every pixel and every
// value one of them holds is a real observation, a black one included.  That is
// the difference between them and ia_align_and_median_merge below, which has holes
// to describe and carries a coverage plane to describe them with.

// Merge a base image + additional filenames.
//
// Holding every source in memory at once costs (count + 1) x frameBytes, which is
// ~4.3GB for 17 sources at 42MP.  When that would exceed streamingThresholdBytes,
// each filename is instead decoded once into a raw scratch file under scratchDir
// and the merge reads back a band of rows at a time, bounding peak memory to a few
// hundred MB.  The output is bit-identical either way; the streaming path just
// trades disk I/O for RAM.
//
// streamingThresholdBytes <= 0 disables streaming.  scratchDir may be null, in
// which case the system temp directory is used.
//
// loadConcurrency is how many sources may be decoded (and, for the aligned merge,
// warped) at once on the all-resident path — 1 for the old one-at-a-time loop.  It
// cannot change the result: the merge sorts each pixel's samples before using them,
// so source order does not reach the answer, and the sources are collected in file
// order regardless.  The streaming path ignores it and stays serial: holding one
// source at a time is what it is for.
//
// useGPU asks for the Metal-accelerated median-merge kernel when one is
// registered and the machine has hardware for it (see GPUOps_C.h); the CPU
// kernel always runs otherwise, unchanged. GPU output uses exact integer
// arithmetic rather than the CPU kernel's double-precision Welford recurrence
// — a small, deliberate difference, not a bug — see GPU_IMPLEMENTATION_GUIDE.md.
// This applies only to the all-resident
// path — the streaming path (medianImageStreaming) stays
// CPU-only, since it exists for source counts too large to hold on the GPU
// (or in RAM) at once anyway.
//
// rowStart / rowEnd (both -1 for the whole frame) ask for only the rows [rowStart, rowEnd) of the
// merge, for a caller that will read no others (the final composite takes the static earth
// merge from the horizon down): each row inside is exactly the row the whole merge gives and the
// rest of the frame is the base's own.  Honoured on the all-resident CPU path when every source
// matches the base's geometry; anywhere else the whole frame is merged.
//
// frameOffsets (nullable) turns exposure matching on (see ExposureMatch.hpp): it holds each
// file's frame index less the base's, and every source is scaled, one gain per channel, to
// the level the base frame should have on the ramp of the window.  Levels that do not move
// leave every source as it is.  levelMask (nullable, white = sky) says where to measure: its
// sky, or its ground when levelFromGround; without one the whole frame is measured, and
// levelFromGround then matches nothing.  Ignored under includeAll.
//
// Returns NULL with errorMsg set when the merge failed, and NULL with errorMsg left
// alone when count > 0 but none of the files is a source that can be merged.
MatWrapperRef ia_median_merge_image_with_filenames(MatWrapperRef baseImage,
                                                    const char **filenames, int count,
                                                    double outlierThreshold, bool includeAll,
                                                    const char *scratchDir,
                                                    int64_t streamingThresholdBytes,
                                                    int loadConcurrency,
                                                    bool useGPU,
                                                    int rowStart, int rowEnd,
                                                    const int *frameOffsets,
                                                    MatWrapperRef levelMask,
                                                    bool levelFromGround,
                                                    const char **errorMsg);

// --- Feature detection ---

// Detect features on a single frame. Returns new OCVFeatureSetRef on success, NULL on failure.
// errorMsg (if non-NULL) will be pointed to a static string on error.
OCVFeatureSetRef ia_find_features(MatWrapperRef baseImage, int frameIndex,
                                  FeatureMatchMethod matchMethod,
                                  MatWrapperRef mask, // nullable
                                  AlignmentType alignmentType,
                                  int maxKeypoints, bool writeDebugImages,
                                  // Earth alignment only: how far past the horizon to
                                  // reach INTO the sky for more keypoints.
                                  int groundHorizonExtension,
                                  // Sky alignment only: how many pixels to pull the sky
                                  // region UP away from the horizon before detecting, so
                                  // that neither the masked horizon's own step edge nor
                                  // terrain left inside a slightly-low mask can be
                                  // detected as stars.  0 disables it.
                                  int skyHorizonExtension,
                                  int baseImageDilateSize,
                                  int baseImageThresholdValue,
                                  // Fraction of full resolution to detect at; 1.0 (or
                                  // any value <= 0) detects at full size.  Keypoint
                                  // coordinates are always returned in full-resolution
                                  // space, but descriptors are computed at this scale,
                                  // so feature sets detected at different scales must
                                  // not be matched against each other.
                                  double detectionScale,
                                  // Sky alignment only, ignored for earth: use the
                                  // from-scratch GPU-accelerated SIFT reimplementation
                                  // (see SIFTDetector.cpp) instead of real cv::SIFT, when
                                  // a GPU pyramid handler is registered and this is true
                                  // (Config.useGPUForSIFT). Falls back to real cv::SIFT
                                  // — not partially, entirely — on any failure.
                                  bool useGPUForSift,
                                  // Earth alignment only, ignored for sky: the same idea
                                  // as useGPUForSift above, for the from-scratch
                                  // GPU-accelerated AKAZE reimplementation (see
                                  // AKAZEDetector.cpp / Config.useGPUForAKAZE). Falls
                                  // back to real cv::AKAZE — entirely, not partially —
                                  // on any failure.
                                  bool useGPUForAKAZE,
                                  const char **errorMsg);

// --- Test-only: the from-scratch SIFT port, without the cv::SIFT fallback ---
//
// Exposes SIFTDetector's two entry points directly so tests can compare them
// against each other and against real cv::SIFT (via ia_find_features with
// useGPUForSift=false) without depending on GPU availability to exercise the
// ported algorithm at all. `img` must be CV_8U grayscale (matching what
// ia_find_features hands cv::SIFT); `mask` may be null. Returns NULL if the
// requested backend (GPU pyramid) is unavailable — `reference` never fails
// this way, since it needs no GPU. Not meant to be a stable part of the C API
// otherwise; see GPUOpsTests.swift / SIFTDetectorTests.swift.
OCVFeatureSetRef ia_debug_sift_reference(MatWrapperRef img, MatWrapperRef mask, int nfeatures);
OCVFeatureSetRef ia_debug_sift_gpu(MatWrapperRef img, MatWrapperRef mask, int nfeatures);

// Real cv::SIFT::create(nfeatures)->detectAndCompute(img, mask, ...), called
// directly with none of ia_find_features's mask/scale preprocessing — the
// same raw-input contract as the two entries above, so all three can be
// compared on identical inputs to isolate "does the ported algorithm match
// real SIFT" from any question about the rest of ia_find_features's pipeline
// (which is unchanged and not what this is testing).
OCVFeatureSetRef ia_debug_sift_opencv(MatWrapperRef img, MatWrapperRef mask, int nfeatures);

// --- Test-only: the from-scratch AKAZE port, without the cv::AKAZE fallback ---
//
// Same shape as the SIFT trio above, for AKAZEDetector's two entry points plus
// real cv::AKAZE::create()->detect()/compute() (capped by `maxKeypoints` via
// cv::KeyPointsFilter::retainBest exactly as ImageAligner.cpp's earth branch
// already does, so all three are comparable). `img` must be CV_8U grayscale;
// `mask` may be null. `threshold` is the detector response cutoff (see
// ia_find_features's earth branch for the value this codebase actually uses).
// Returns NULL if the requested backend (GPU pyramid) is unavailable.
OCVFeatureSetRef ia_debug_akaze_reference(MatWrapperRef img, MatWrapperRef mask,
                                          int maxKeypoints, float threshold);
OCVFeatureSetRef ia_debug_akaze_gpu(MatWrapperRef img, MatWrapperRef mask,
                                    int maxKeypoints, float threshold);
OCVFeatureSetRef ia_debug_akaze_opencv(MatWrapperRef img, MatWrapperRef mask,
                                       int maxKeypoints, float threshold);

// --- Homography computation ---

// Compute homography for each neighbor. Returns count of warp infos written.
// outWarpInfos must point to an array of at least neighborCount elements.
// On error, returns 0 and sets errorMsg.
//
// imageWidth/imageHeight are the full-resolution frame's, which the keypoints are in.  The
// ground is fitted as a camera rotation about the frame's centre, so earth alignment
// needs them and fails without.  The sky uses them to widen its star search on frames above
// 24 MP and to lay out the starMatched/starAvailable grid, and does neither without them.
//
// The ground's focal length is calibrated from the frame's own correspondences.  A positive
// forcedGroundFocalLength skips that and fits at it, for a frame whose ground cannot show the
// lens's focal length while the rest of the sequence can.  outGroundFocalLength (may be null)
// gets the calibrated length in pixels, or 0 when it was not observable, was forced, or the
// alignment is of the sky.
int ia_compute_homography(OCVFeatureSetRef baseKeypoints,
                          int frameIndex,
                          const AlignmentNeighborData *neighbors, int neighborCount,
                          FeatureMatchMethod matchMethod,
                          AlignmentType alignmentType,
                          int maxKeypoints, bool writeDebugImages,
                          int imageWidth, int imageHeight,
                          AlignmentUpdateFunc updateHandler, void *updateContext,
                          AlignmentWarpInfoData *outWarpInfos,
                          double forcedGroundFocalLength,
                          double *outGroundFocalLength,
                          const char **errorMsg);

// --- Alignment with existing homography ---

// Align neighbors with pre-computed homographies and median merge them with
// baseImage, without ever holding all of the warps at once.
//
// Fused on purpose.  Warping into an array and merging that array afterwards computes
// the same thing, but has to keep every warp resident in order to make the second
// call: baseImage + neighborCount warps + the merge output, which is ten whole frames
// for the default eight neighbours (2422MB measured at 42MP).  That is what the
// separate ia_align_with_homography / ia_median_merge pair used to do, and why they
// were deleted rather than kept as an alternative.  Keeping the warps inside one call
// means each can be spilled to a raw scratch file under scratchDir and released as
// soon as warpPerspective returns it, so the peak holds the base, one neighbour, one
// warp and the output regardless of how many neighbours there are.
//
// Same threshold rule as ia_median_merge_image_with_filenames: streaming engages
// only when the all-resident set would exceed streamingThresholdBytes, and <= 0
// disables it.  The two paths produce bit-identical output.
//
// `groundMask` (CV_8UC1, the base frame's size, 255 = sky; NULL for none) makes each warped
// neighbour's ground "no data" wherever the base frame has sky, through the same coverage plane
// as the pixels the warp missed.  The batched GPU merge applies it too.  Ignored under includeAll.
//
// Warped horizon masks are NOT produced here.  The older separate-align path computed
// them and its one caller discarded them.
//
// outWarpCount (nullable) receives how many neighbours made it into the merge.
// Returns NULL if that count is zero, or on error; caller must release the result.
//
// useGPU asks for the Metal-accelerated kernels (see ia_median_merge_image_with_filenames
// above for the semantics), and only on the all-resident
// path; the streaming path (spiller.merge) stays CPU-only. On the resident
// path this reaches for a single batched GPU aligned merge — every neighbour's
// warp plus the final merge on one Metal command buffer (see GPUOps_C.h's
// GPUAlignedMergeFunc and GPU_MERGE_BATCHING_FIX.md) — rather than warping
// each neighbour with its own separate GPU round-trip; on any failure the
// whole frame's neighbours are re-warped on the CPU, no partial fallback.
//
// cloudAware turns on a second stage after the merge above, for clouds that move
// against the stars (see CLOUD_AWARE_MERGE_IMPLEMENTATION.md, and the "Cloud-aware
// merge" section of ImageAligner.cpp).  The star aligned merge takes each pixel of a
// moving cloud from a different one of its nine sources, which bands and repeats the
// cloud.  The stage measures how the cloud moves relative to the stars, merges the
// neighbours a second time aligned to the cloud, and uses that merge wherever it
// explains the base frame better than the star merge does, with the stars put back
// from the star merge.  Trails are still single-frame outliers in the cloud aligned
// stack, so they are still removed.  Wherever there is no moving cloud the result is
// the star merge, byte for byte.
//
// Applies to every path (batched GPU, resident CPU, streaming); on the GPU path the
// stage itself runs on the CPU afterwards.  Ignored under includeAll.  false behaves
// exactly as this function did before the flag existed, and ignores skyMask and
// cloudDebugDir.
//
// skyMask (nullable, CV_8UC1, non-zero = sky) keeps the stage off the ground: the
// star aligned neighbours' ground moves by the star motion, the motion search locks
// onto it, and it would cost time for an effect the composite then discards.  Null
// means the whole frame is sky.  The stage works only where the star merge can be
// trusted, which is less than the mask says: the mask intersected with itself warped
// by each neighbour's homography (the neighbours' lifted ground contaminates the merge
// above the horizon, and the composite replaces it), pulled in by the reach of the
// error filters.
//
// The stage also stops, leaving the star merge as it was, when too few tiles of
// trusted sky show cloud moving against the stars.  That is nearly every clear frame,
// and costs a fraction of a CPU-second.
//
// cloudDebugDir (nullable) is where the stage writes cloud-alpha-<baseFrameIndex>.tif
// (8-bit, the blend weight times 255) and cloud-velocity-<baseFrameIndex>.txt (the
// per-tile cloud velocity in full resolution pixels per frame), for checking what it
// decided.  Nothing is written when it is null.
//
// matchExposure, levelMask and levelFromGround: as frameOffsets and the two of
// ia_median_merge_image_with_filenames above, the offsets coming from the neighbours'
// frameIndex.  Under it the base and every neighbour are scaled before they are warped or
// merged, on every path, the cloud-aware stage included.
//
// rowStart / rowEnd (both -1, or rowStart 0 and rowEnd the height, for the whole frame) ask for
// only the rows [rowStart, rowEnd) of the merge, for a caller that is going to read only those:
// the final composite takes the earth merge from the horizon down and nothing above.  Each
// row inside is exactly the row the whole merge gives; rows outside are the base frame's own.
// Honoured on the CPU exact-warp path, resident, without the cloud-aware stage (the earth
// merge); anywhere else, or when asked and not possible, the whole frame is merged and the
// caller still gets a correct frame with a correct band.
MatWrapperRef ia_align_and_median_merge(MatWrapperRef baseImage, int baseFrameIndex,
                                        const AlignmentNeighborData *neighbors,
                                        int neighborCount,
                                        const int *homographyKeys,
                                        MatWrapperRef *homographyValues,
                                        int homographyCount,
                                        double outlierThreshold, bool includeAll,
                                        const char *scratchDir,
                                        int64_t streamingThresholdBytes,
                                        int loadConcurrency,
                                        bool useGPU,
                                        bool cloudAware,
                                        MatWrapperRef skyMask,
                                        const char *cloudDebugDir,
                                        bool matchExposure,
                                        MatWrapperRef levelMask,
                                        bool levelFromGround,
                                        int rowStart, int rowEnd,
                                        MatWrapperRef groundMask,
                                        int *outWarpCount,
                                        const char **errorMsg);

// The first row of an 8-bit single-channel mask that holds a value below `value`, or its height
// if none does.  What a band-limited merge is asked for: the rows of the final composite's mask
// that are not all 255 are the rows that read the earth merge.
int ia_first_row_below(MatWrapperRef mask, int value);

// The sky the star merge has samples for when it was given `mask` as its groundMask: `mask`
// with ground wherever more than `maxGround` of the `count` warps (row-major 3x3, 9 doubles each)
// put ground.  NULL on a bad input; caller must release the result.
MatWrapperRef ia_star_sky_mask(MatWrapperRef mask, const double *homographies, int count,
                               int maxGround);

// --- Horizon mask accumulation ---

// Add a single in-memory horizon mask to a running CV_32S pixel-count accumulator.
// Pass NULL for `accum` on the first call; pass the previous result on subsequent calls.
// `accum` is updated IN PLACE (no copy of the running total) and the returned ref shares its
// buffer, so the caller must not use `accum` concurrently with this call. If the call fails
// (NULL result, e.g. a size mismatch) `accum` is unchanged. Caller must release the returned
// ref (and the old accum if replacing it).
MatWrapperRef ia_accumulate_one_horizon_mask(MatWrapperRef accum, MatWrapperRef mask);

// Load horizon masks from files and add them to an existing CV_32S accumulator.
// Pass NULL for `accum` to start a fresh accumulation from files only.
// `accum` is updated IN PLACE and the returned ref shares its buffer, as in
// ia_accumulate_one_horizon_mask: the caller must not use `accum` concurrently with this call.
// A missing, wrong-sized or unreadable mask is left out and adds nothing to it.
// Caller must release the returned ref.
// `outLoaded`, if non-NULL, is `count` bytes: 1 for each file that actually loaded and was added,
// 0 for each that was missing or of another size (logged). The vote has to be against the masks
// that are really in the total. The size is `accum`'s, or without one the size most files have.
MatWrapperRef ia_accumulate_from_files(MatWrapperRef accum, const char **filenames, int count,
                                       uint8_t *outLoaded);

// Apply majority-vote threshold to a CV_32S accumulator and return a binary mask.
// Pixels seen in more than half of `total_count` frames become white (255), rest black (0).
// Caller must release the returned ref.
MatWrapperRef ia_finalize_horizon_accumulation(MatWrapperRef accum, int32_t total_count);

// --- Gradient masks ---
MatWrapperRef ia_gradient_mask_into_sky(MatWrapperRef binaryMask, int gradientDistance);

// --- Contrast stretch ---

// The single-channel 8-bit image feature detection actually runs on: `image`
// converted to gray, with the intensity range that `mask` selects stretched across
// 0-255 and everything outside the mask zeroed.  Exposed because the range that
// stretch picks decides how much of a dark foreground survives quantisation, which is
// the difference between a ground full of keypoints and one holding none.
// Caller must release the returned ref.  `mask` may be null.
MatWrapperRef ia_masked_stretch_to_gray8(MatWrapperRef image, MatWrapperRef mask);

// --- Test-only: the raw warp, without a merge around it ---

// Exposes warpInto directly — every other entry point folds it into a merge
// (ia_align_and_median_merge), which picks a value from a small sorted set and
// so cannot be used to measure the warp's own accuracy in isolation: it and
// whatever it is merged against fight for which one the merge picks, which
// dominates any actual difference in the warp itself. This exists for exactly
// that measurement (see GPUOpsTests.swift) and is not meant to be a stable
// part of the C API otherwise.
//
// `homography` must be a 3x3 CV_64F MatWrapper. Returns NULL on a bad input;
// caller must release the result.
MatWrapperRef ia_debug_warp(MatWrapperRef src, MatWrapperRef homography, bool useGPU);

// --- Test-only: the raw merge, given sources and a coverage plane directly ---

// Exposes medianImageFromMats directly, coverage plane included — every other
// entry point either derives `misses` itself (ia_align_and_median_merge) or has
// none to give (the static merges). This exists so a test can build a merge out
// of separately warped sources and hold the GPU's fused aligned merge to it
// exactly (see GPUOpsTests.swift), and is not meant to be a stable part of the
// C API otherwise.
//
// `sources[0]` is the base. `misses` may be NULL (no holes); otherwise it is a
// CV_8UC1 plane the size of one source, with the CoverageMisses contract
// medianImageFromMats documents. Returns NULL on a bad input; caller must
// release the result.
MatWrapperRef ia_debug_median_merge(MatWrapperRef *sources, int count, MatWrapperRef misses,
                                    double outlierThreshold, bool includeAll, bool useGPU);

// --- Test-only: whether the cloud-aware stage works on a region or the whole frame ---

// The cloud-aware stage (see ia_align_and_median_merge) computes only inside the region
// its blend weight can reach, which is what makes it nearly free on a clear frame.  The
// region is derived from an upper bound on the weight and the stage is built so that
// restricting it changes nothing; this switches the restriction off so a test can hold
// the one to the other.  Process-wide, and on by default: restore it when done.  Not
// meant to be a stable part of the C API otherwise.
void ia_debug_set_cloud_region_restriction(bool restrictToRegion);

// --- Test-only: the CPU warp ---

// The CPU warp the merge uses for 16-bit frames is a reimplementation of cv::warpPerspective
// that returns OpenCV's bytes (x86-64 only; see ExactWarp.hpp), and the merge's coverage plane
// is derived from its coordinates instead of from a second warp of a solid probe.  This turns
// both off so a test can hold them to OpenCV's own in one process; `..._is_available` says
// whether there is anything to compare on this machine.  Process-wide, on by default.
void ia_debug_set_exact_warp(bool enabled);
bool ia_debug_exact_warp_is_available(void);

// --- Test-only: descriptor matching ---

// The alignment's descriptor matching (`knnMatch` of a neighbour's descriptors against the base's)
// computes the match of the pair the other way round in the same pass and hands it to the
// partner frame's op, which finds it waiting (see PairMatch.hpp).  This turns that off so a test
// can hold it to OpenCV's BFMatcher; process-wide, on by default.  The self-test runs random
// descriptor sets through it and BFMatcher in both directions and returns how many results
// differ: 0 is a pass.
void ia_debug_set_pair_match(bool enabled);
int ia_debug_pair_match_selftest(int trials, unsigned int seed);
// How many pair matches are waiting for their partner's op (emptying them first, if asked).
int ia_debug_pair_match_waiting(bool clear);

// --- Test-only: which median kernel runs ---

// The CPU merge has two kernels that must return the same bytes: the Welford reference and,
// on x86-64 with AVX2, an exact-integer-statistics one that falls back to the reference on
// any pixel it cannot decide with certainty (see MedianMerge.hpp).  This forces the
// reference so a test can hold the one to the other in one process; `ia_debug_median_kernel_is_exact`
// says whether there is another kernel on this machine to compare it with at all.
// Process-wide, off by default: restore it when done.
void ia_debug_set_median_kernel(bool forceReference);
bool ia_debug_median_kernel_is_exact(void);

#ifdef __cplusplus
}
#endif
