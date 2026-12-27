// MatWrapper.h — Pure C API for OpenCV Mat wrapper
#pragma once

#include "starcpp_bridge_types.h"

#ifdef __cplusplus
extern "C" {
#endif

// --- Create / Destroy ---
MatWrapperRef mat_wrapper_load(const char *filename);

// Whether mat_wrapper_load will read this file's pixels directly instead of
// handing it to cv::imread — true only for an uncompressed, 16-bit, gray or RGB,
// chunky, top-left, untiled, host-byte-order TIFF.  Loading does not depend on
// the answer, which is why this exists: the fast path has to be provably narrow,
// and a test can only pin that if it can ask.
bool mat_wrapper_tiff_is_fast_readable(const char *filename);
MatWrapperRef mat_wrapper_clone(MatWrapperRef ref);

// Returns a NEW ref that SHARES ref's pixel buffer through OpenCV's refcount
// instead of copying it. Use this for pure ownership transfer, where the caller
// is about to drop its own handle and a full copy would be wasted — notably the
// ImageCache trampoline, whose Swift MatWrapper deinits as the closure returns.
//
// Shares whenever the source owns an ordinary packed buffer, even if another wrapper
// already shares it - the refcount is not consulted.
//
// The buffer is shared, so neither handle may be mutated: a write through one
// would be visible through the other. Use mat_wrapper_clone when the result must
// be independent. Falls back to a deep copy when the buffer cannot be shared
// safely (see MatWrapperImpl::canAdopt).
MatWrapperRef mat_wrapper_alias(MatWrapperRef ref);

// A NEW ref to the very same header and pixels, never a copy. It holds a reference on an
// OpenCV-owned buffer, so the pixels outlive the ref it came from; over external memory it
// holds nothing.
MatWrapperRef mat_wrapper_share(MatWrapperRef ref);

void          mat_wrapper_release(MatWrapperRef ref);

// Create from external data buffer
MatWrapperRef mat_wrapper_create(int64_t width, int64_t height, int cvType,
                                 size_t bytesPerRow, void *data,
                                 bool takeOwnership);

// A new owned, continuous Mat of the given size and type, contents UNINITIALISED: the
// caller writes every pixel through mat_wrapper_data_ptr (cast away const). Saves the
// zero-filled staging array and the clone that mat_wrapper_create(takeOwnership) costs.
MatWrapperRef mat_wrapper_new(int64_t width, int64_t height, int cvType);

// A continuous Mat over `data` (tight rows, step = width * elemSize) that owns nothing itself but
// whose buffer's lifetime follows OpenCV's refcount: `release(context)` is called exactly once, on
// whichever thread drops the last copy of the Mat (the detectors copy the Mat out of the wrapper and
// release the wrapper at once, so a wrapper-level callback would fire too early). The release function
// must not block. Returns null (and calls `release` itself) if the Mat cannot be made.
MatWrapperRef mat_wrapper_create_external(int64_t width, int64_t height, int cvType,
                                          void *data, void (*release)(void *context), void *context);

// True when the wrapper's Mat has a refcounted buffer (u != nullptr), i.e. MatWrapperImpl shared it
// rather than cloning it. The thing the zero-copy readback depends on; asserted by tests.
bool mat_wrapper_has_refcounted_buffer(MatWrapperRef ref);

// --- Properties ---
int64_t    mat_wrapper_rows(MatWrapperRef ref);
int64_t    mat_wrapper_cols(MatWrapperRef ref);
int64_t    mat_wrapper_channels(MatWrapperRef ref);
int        mat_wrapper_type(MatWrapperRef ref);
size_t     mat_wrapper_step(MatWrapperRef ref);
size_t     mat_wrapper_data_length(MatWrapperRef ref);
size_t     mat_wrapper_length_in_bytes(MatWrapperRef ref);
bool       mat_wrapper_is_empty(MatWrapperRef ref);
const void *mat_wrapper_data_ptr(MatWrapperRef ref);
int64_t    mat_wrapper_bits_per_pixel(MatWrapperRef ref);
int64_t    mat_wrapper_bits_per_component(MatWrapperRef ref);
bool       mat_wrapper_owns_data(MatWrapperRef ref);

// --- Operations ---

/// Write the mat to `filename`, via a temp file and an atomic rename.
///
/// Returns whether the file is now on disk at `filename`. False covers a null or empty mat,
/// an imwrite that failed or threw (a full disk lands here), and a rename that failed; in
/// every one of those cases the temp file is cleaned up and nothing is left at `filename`.
///
/// The result matters: this used to return void, so a write that failed was logged in C++
/// and the Swift caller had no way to know the frame had not been written. On a full disk a
/// run would report success with output frames missing.
bool          mat_wrapper_write_to(MatWrapperRef ref, const char *filename);
// As above, and a JPEG name is written at `jpegQuality` (1...100) instead of OpenCV's 95.
bool          mat_wrapper_write_to_quality(MatWrapperRef ref, const char *filename, int jpegQuality);
// Uncompressed TIFF, atomic rename, no fsync: for intermediates that are recomputed when
// missing or unreadable.
bool          mat_wrapper_write_cache_to(MatWrapperRef ref, const char *filename);

// For tests: makes the flush of every durable write report `error` (an errno) until called
// again with 0.
void          mat_wrapper_debug_fail_fsync(int error);

/// Write the mat as a JPEG at `quality`. Returns whether it was written.
bool          mat_wrapper_save_jpeg(MatWrapperRef ref, uint32_t quality,
                                    const char *filename, bool stretched);
MatWrapperRef mat_wrapper_bottom_crop(MatWrapperRef ref, int n);
MatWrapperRef mat_wrapper_up_scale(MatWrapperRef ref, uint64_t width, uint64_t height);
MatWrapperRef mat_wrapper_down_scale(MatWrapperRef ref, uint64_t width, uint64_t height);
MatWrapperRef mat_wrapper_ensure_eight_bit(MatWrapperRef ref, bool stretched);
MatWrapperRef mat_wrapper_ensure_gray_8u(MatWrapperRef ref);
MatWrapperRef mat_wrapper_add_white_rows_on_top(MatWrapperRef ref, int rows);
bool          mat_wrapper_is_16_bits(MatWrapperRef ref);
bool          mat_wrapper_is_8_bits(MatWrapperRef ref);
MatWrapperRef mat_wrapper_ensure_16_bits(MatWrapperRef ref);
MatWrapperRef mat_wrapper_ensure_8_bits(MatWrapperRef ref);
double        mat_wrapper_at_double(MatWrapperRef ref, int row, int col);

// --- Homography helpers ---
// Writes 9 doubles (row-major 3x3) to out. Returns false if not 3x3 CV_64F.
bool          mat_wrapper_get_homography_values(MatWrapperRef ref, double *out9);
MatWrapperRef mat_wrapper_from_homography_values(const double *values9);

// --- Matrix split/combine ---
// Returns count of tiles. The caller takes ownership of the images and must free the
// array itself (Swift MatWrapper.split does both).
int  mat_wrapper_split(MatWrapperRef ref, int tileWidth, int tileHeight,
                       double overlapPercent,
                       CImageMatrixElement **outElements);

MatWrapperRef mat_wrapper_combine(const CImageMatrixElement *elements, int count);

// --- CV type helper ---
int mat_wrapper_cv_type_for(int bitsPerComponent, int componentsPerPixel);

// --- Memory tracking ---
uint64_t mat_wrapper_total_bytes(void);
uint64_t mat_wrapper_total_instances(void);

#ifdef __cplusplus
}
#endif
