// StarCppBridge.h — Pure C API for the Hough line transform (OpenCV) + umbrella header
#pragma once

// Include all starcpp_bridge headers
#include "starcpp_bridge_logging.h"
#include "starcpp_bridge_types.h"
#include "MatWrapper.h"
#include "BufferHolder.h"
#include "PixelatedImageBridge.h"
#include "ImageAligner.h"
#include "HomographyLie.h"
#include "OCVFeatureSet.h"
#include "ImageCache_C.h"
#include "QoSProbe.h"

#ifdef __cplusplus
extern "C" {
#endif

// --- Hough line transform (OpenCV cv::HoughLines on the 8-bit mask) ---
// Returns count of lines found. Caller must free outLines with kht_free_lines.
int hough_lines_translate(MatWrapperRef image, KHTLine **outLines);
void kht_free_lines(KHTLine *lines);

#ifdef __cplusplus
}
#endif
