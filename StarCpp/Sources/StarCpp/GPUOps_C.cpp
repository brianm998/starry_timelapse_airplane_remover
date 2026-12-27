// GPUOps_C.cpp — registration point for the optional GPU backend. See GPUOps_C.h.
#include "GPUOps_C.h"

#include <atomic>

// Written once during setup (GPUOps.swift, mirroring ImageCache_C.cpp's loader)
// and read from every warp/merge call site. Atomic for the same reason as
// ImageCache_C.cpp's g_imageLoader: "written once" is a convention, not
// something the type system enforces.
static std::atomic<GPUWarpFunc> g_gpuWarp{nullptr};
static std::atomic<GPUMedianMergeFunc> g_gpuMedianMerge{nullptr};
static std::atomic<GPUAlignedMergeFunc> g_gpuAlignedMerge{nullptr};
static std::atomic<GPUSiftPyramidFunc> g_gpuSiftPyramid{nullptr};
static std::atomic<GPUAkazePyramidFunc> g_gpuAkazePyramid{nullptr};

static std::atomic<bool> g_mergeOff{false};

bool gpu_ops_turn_merge_off(void) {
    return !g_mergeOff.exchange(true);
}

void gpu_ops_turn_merge_on(void) {
    g_mergeOff.store(false);
}

bool gpu_ops_merge_is_off(void) {
    return g_mergeOff.load();
}

void gpu_ops_set_handlers(GPUWarpFunc warp, GPUMedianMergeFunc medianMerge,
                          GPUAlignedMergeFunc alignedMerge) {
    g_gpuWarp.store(warp, std::memory_order_release);
    g_gpuMedianMerge.store(medianMerge, std::memory_order_release);
    g_gpuAlignedMerge.store(alignedMerge, std::memory_order_release);
}

bool gpu_ops_warp_available(void) {
    return g_gpuWarp.load(std::memory_order_acquire) != nullptr;
}

void gpu_ops_set_sift_pyramid_handler(GPUSiftPyramidFunc handler) {
    g_gpuSiftPyramid.store(handler, std::memory_order_release);
}

bool gpu_ops_sift_pyramid_available(void) {
    return g_gpuSiftPyramid.load(std::memory_order_acquire) != nullptr;
}

void gpu_ops_set_akaze_pyramid_handler(GPUAkazePyramidFunc handler) {
    g_gpuAkazePyramid.store(handler, std::memory_order_release);
}

bool gpu_ops_akaze_pyramid_available(void) {
    return g_gpuAkazePyramid.load(std::memory_order_acquire) != nullptr;
}

// Not part of the public C API in GPUOps_C.h — these two hand out the actual
// function pointer rather than just whether one is set, which only
// ImageAligner.cpp needs (to make the call), so they are forward-declared
// there directly instead of adding them to the header Swift sees.
extern "C" GPUWarpFunc gpu_ops_get_warp(void) {
    if (g_mergeOff.load()) return nullptr;
    return g_gpuWarp.load(std::memory_order_acquire);
}
extern "C" GPUMedianMergeFunc gpu_ops_get_median_merge(void) {
    if (g_mergeOff.load()) return nullptr;
    return g_gpuMedianMerge.load(std::memory_order_acquire);
}
extern "C" GPUAlignedMergeFunc gpu_ops_get_aligned_merge(void) {
    if (g_mergeOff.load()) return nullptr;
    return g_gpuAlignedMerge.load(std::memory_order_acquire);
}
extern "C" GPUSiftPyramidFunc gpu_ops_get_sift_pyramid_handler(void) {
    return g_gpuSiftPyramid.load(std::memory_order_acquire);
}
extern "C" GPUAkazePyramidFunc gpu_ops_get_akaze_pyramid_handler(void) {
    return g_gpuAkazePyramid.load(std::memory_order_acquire);
}
