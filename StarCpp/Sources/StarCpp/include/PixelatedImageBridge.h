// PixelatedImageBridge.h — Pure C API for image processing operations
#pragma once

#include "starcpp_bridge_types.h"

#ifdef __cplusplus
extern "C" {
#endif

// --- Image processing ---
MatWrapperRef pib_canny_edge_detect(MatWrapperRef img, double minThreshold,
                                    double maxThreshold, bool useL2Gradient);

MatWrapperRef pib_shift_image_up(MatWrapperRef input, int shiftPixels);

MatWrapperRef pib_bitwise_and(MatWrapperRef img, MatWrapperRef img1);
MatWrapperRef pib_bitwise_or(MatWrapperRef img, MatWrapperRef img1);
MatWrapperRef pib_bitwise_not(MatWrapperRef img);

MatWrapperRef pib_detect_horizon(MatWrapperRef img);

MatWrapperRef pib_subtract_image(MatWrapperRef img2, MatWrapperRef img1);

// img1 - img2 per channel, clipped at 0, in img1's depth and channels.  mask may be null; when
// given, pixels on the other side of it (white = > 128) are set to exactly 0.
MatWrapperRef pib_subtract_image_color(MatWrapperRef img2, MatWrapperRef img1,
                                       MatWrapperRef mask, bool keepMaskWhite);

// Non-zero mask pixels get image1, zero mask pixels get image2
MatWrapperRef pib_combine_image(MatWrapperRef image1, MatWrapperRef mask,
                                MatWrapperRef image2);

// Keep N largest connected components, return binary mask
MatWrapperRef pib_filter_connected_components(MatWrapperRef image, int64_t n);

// Remove dark components not touching bottom (ground)
MatWrapperRef pib_ground_only(MatWrapperRef image);

// Remove light components not touching top (sky)
MatWrapperRef pib_sky_only(MatWrapperRef image);

MatWrapperRef pib_shrink_dark_regions(MatWrapperRef img, int radius);
MatWrapperRef pib_grow_dark_regions(MatWrapperRef img, int radius);

// Returns horizon vertical extents. Returns {-1, -1} on failure.
HorizonResultData pib_horizon_extents(MatWrapperRef image);

double pib_max_brightness_scale(MatWrapperRef image, MatWrapperRef mask);

MatWrapperRef pib_brighten_darks(MatWrapperRef image, MatWrapperRef mask,
                                 double amount);
MatWrapperRef pib_darken_darks(MatWrapperRef image, MatWrapperRef mask,
                               double amount);

MatWrapperRef pib_warp_image(MatWrapperRef image, MatWrapperRef homography);

MatWrapperRef pib_abs_diff_grayscale(MatWrapperRef image1, MatWrapperRef image2);

// Compute per-pixel mean of count images. All must be CV_8UC1 same size.
MatWrapperRef pib_mean_of_images(MatWrapperRef *images, int count);

MatWrapperRef pib_warp_horizon_mask(MatWrapperRef mask, MatWrapperRef homography);

// Create binary horizon mask. horizonY has `width` entries.
// Use -1 for "no ground" (all sky) at that column.
MatWrapperRef pib_binary_horizon_mask(int width, int height,
                                      const int *horizonY);

// Blends image1 over image2 by the 8-bit alpha mask: 255 takes image1, 0 takes
// image2, values between mix linearly.  The soft counterpart of
// pib_combine_image, whose hard threshold turns any brightness mismatch between
// the two layers into a visible line along the mask boundary.
MatWrapperRef pib_blend_image(MatWrapperRef image1, MatWrapperRef mask,
                              MatWrapperRef image2);

// Measures how far the high-frequency content of `b` sits from where the same
// content sits in `a`, within the crop (x, y, w, h) of both — sub-pixel, via
// phase correlation after a large-scale high-pass that suppresses smooth
// gradients and clouds so stars decide the answer.  Writes the (dx, dy) of b's
// content relative to a's and the correlation peak response, and returns true;
// false when the crop is out of bounds or the images do not match.
bool pib_sky_shift(MatWrapperRef a, MatWrapperRef b,
                   int x, int y, int w, int h,
                   double *dx, double *dy, double *response);

// Dynamic programming horizon tracing.
//
// `pib_dp_prepare` does everything that does not depend on the DP weights (grey conversion,
// Sobel, Canny) once; `pib_dp_solve` runs the DP for one set of weights against it. A grid
// search over weights should prepare once and solve many times. `pib_dp_horizon_mask` is the
// two together, for a single solve.
typedef struct DPPrepared *DPPreparedRef;
DPPreparedRef pib_dp_prepare(MatWrapperRef img, double cannyMin, double cannyMax,
                             bool useL2Gradient);
void pib_dp_prepared_release(DPPreparedRef prepared);
MatWrapperRef pib_dp_solve(DPPreparedRef prepared,
                           double smoothnessLambda,
                           double sobelWeight, double cannyWeight,
                           double searchTopFraction,
                           double searchBottomFraction);
MatWrapperRef pib_dp_horizon_mask(MatWrapperRef img,
                                  double cannyMin, double cannyMax,
                                  bool useL2Gradient,
                                  double smoothnessLambda,
                                  double sobelWeight, double cannyWeight,
                                  double searchTopFraction,
                                  double searchBottomFraction);

// Random Walker horizon detection within a user-painted band.
// Solves an edge-weighted diffusion on a downsampled ROI, then extracts
// per-column horizon Y by scanning upward from ground seeds.
//
// img:          Full image (BGR/BGRA/gray; converted to grayscale internally).
// bandTopY:     Per-column top Y of the painted band (image pixel coords).
//               -1 = unpainted column.
// bandBottomY:  Per-column bottom Y of the painted band.
// skyFloorY:    Per-column lowest Y known to be sky (locked seed boundary).
// groundCeilY:  Per-column highest Y known to be ground (locked seed boundary).
// width:        Number of columns (length of every per-column array).
// beta:         Edge weight sensitivity.  Higher = sharper edges matter more.
//               Recommended range: 30–200.  Default: 90.
// maxWorkingWidth: Max width of the downsampled working image (e.g. 2048).
// outHorizonY:  Caller-allocated int array of length `width`.
//               Filled with per-column horizon Y in image pixel coords.
//               -1 = unpainted / no result.
// GrabCut horizon detection. Initializes from a rough horizon estimate,
// runs GrabCut, and returns per-column horizon Y.
// initHorizonY: Per-column initial horizon estimate (-1 = unknown).
// width:        Number of columns.
// iterations:   GrabCut iterations (default 3).
// outHorizonY:  Filled with per-column horizon Y. -1 = no result.
void pib_grabcut_horizon(MatWrapperRef img,
                         const int *initHorizonY,
                         int width,
                         int iterations,
                         int maxWorkingWidth,
                         int *outHorizonY);

void pib_random_walker_horizon(MatWrapperRef img,
                               const int *bandTopY,
                               const int *bandBottomY,
                               const int *skyFloorY,
                               const int *groundCeilY,
                               int width,
                               double beta,
                               int maxWorkingWidth,
                               int *outHorizonY);

// Band-limited sky-tracking horizon detector.  Per column, walks down from just above the
// band and returns the first row where the image stops looking like the sky above it.
typedef struct SkyTrackingParams {
    double threshold;   // Lab distance from the sky estimate that counts as "not sky" (3.0)
    double alpha;       // running sky estimate update rate (0.2)
    int streak;         // consecutive off-sky rows needed (3)
    int boxWidth;       // Lab box blur width (9)
    int boxHeight;      // Lab box blur height (3)
    int medianWindow;   // median across columns (5)
    int spikeMinHeight; // a run of columns this many px off its surroundings is a spike (20)
    int spikeMaxWidth;  // spikes at most this many columns wide are removed; 0 = filter off (40)
    int extendBelow;    // rows to keep searching below a band bottom; <0 = the band's own height (-1), 0 = none
} SkyTrackingParams;

SkyTrackingParams pib_sky_tracking_default_params(void);

// bandTopY/bandBottomY: per column, -1 = no band (output -1, column untouched).
// A column that never leaves the sky (even after searching extendBelow rows below the band)
// gets its bandBottomY. outFound (optional, width ints): 1 = an edge was found, 0 = fell
// through (or no band); -1 band columns are 0.
void pib_sky_tracking_horizon(MatWrapperRef img,
                              const int *bandTopY,
                              const int *bandBottomY,
                              int width,
                              const SkyTrackingParams *params,
                              int *outHorizonY,
                              int *outFound);

#ifdef __cplusplus
}
#endif
