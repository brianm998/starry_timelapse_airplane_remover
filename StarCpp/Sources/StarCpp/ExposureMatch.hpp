// ExposureMatch.hpp — bring the merge sources to the base frame's exposure.
//
// At the ends of a sequence a frame has neighbours on one side only.  While the light is
// ramping (dusk, dawn) every one of them is then darker (or brighter) than the frame itself:
// the kernel drops the frame as an outlier and takes the median of the rest, and the merged
// sky and ground come out a few steps off the frame's own level.
//
// So before the merge, each source is scaled by one gain per channel to the level the base
// frame should have: a line fitted (Theil-Sen, on the log of the level) through the window's
// levels, read at the base frame.  The line rather than the base's own level, so that the
// merge still smooths flicker.  The gains are applied to source pixels on the CPU, before
// any warp or kernel, so every merge path (CPU, Metal, WGSL, resident, streaming) sees the
// same pixels.
//
// Gains are used only where the unmatched median would miss the base's level: where the line,
// read at the window's median offset, is more than kFlatTolerance off its value at the base.
// A night's own colour and level drift by as much per frame as they ever need to, but a window
// with sources on both sides has the base in its middle, so there every gain is exactly 1, the
// sources are used as they are, and the output does not change by a byte.
#pragma once

#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>

#include <algorithm>
#include <cmath>
#include <vector>

namespace exposure {

// A gain per channel; 1 is "leave it".  The fourth channel (alpha) is never scaled.
using Gain = cv::Scalar;

// The furthest a source is ever scaled, either way.
static constexpr double kMinGain = 2.0 / 3.0;
static constexpr double kMaxGain = 1.5;
// A window whose unmatched median sits this close to the base's level needs no matching.
static constexpr double kFlatTolerance = 0.01;
// Below this share of full scale a level is black: a ratio of two of them means nothing.
static constexpr double kBlackShare = 1.0 / 256.0;
// About how many pixels of a frame are read to measure it.
static constexpr double kSamples = 200000.0;
static constexpr size_t kMinSamples = 64;

inline Gain unity() { return Gain(1.0, 1.0, 1.0, 1.0); }

inline bool isUnity(const Gain &g) {
    return g[0] == 1.0 && g[1] == 1.0 && g[2] == 1.0 && g[3] == 1.0;
}

struct Levels {
    int channels = 0;          // 0: not measured
    double v[3] = {0, 0, 0};
};

// `mask` as the single 8-bit plane of the frame's size that `measure` reads; empty stays empty.
inline cv::Mat prepareMask(const cv::Mat &mask, int rows, int cols) {
    if (mask.empty()) return cv::Mat();
    cv::Mat m = mask;
    if (m.channels() > 1) cv::extractChannel(mask, m, 0);
    if (m.depth() != CV_8U) {
        cv::Mat eight;
        m.convertTo(eight, CV_8U, m.depth() == CV_16U ? 1.0 / 257.0 : 1.0);
        m = eight;
    }
    if (m.rows != rows || m.cols != cols) {
        cv::Mat sized;
        cv::resize(m, sized, cv::Size(cols, rows), 0, 0, cv::INTER_NEAREST);
        m = sized;
    }
    return m;
}

// The interquartile mean: stars, trails and lit windows are in the quarters left out.
inline double interquartileMean(std::vector<uint16_t> &v) {
    const size_t n = v.size(), lo = n / 4, hi = n - n / 4;
    std::nth_element(v.begin(), v.begin() + lo, v.end());
    std::nth_element(v.begin() + lo, v.begin() + hi - 1, v.end());
    double sum = 0;
    for (size_t i = lo; i < hi; ++i) sum += v[i];
    return sum / (double)(hi - lo);
}

template <typename T>
inline void gatherSamples(const cv::Mat &img, const cv::Mat &mask, bool fromGround, int stride,
                          std::vector<uint16_t> (&values)[3], int channels) {
    const int step = img.channels();
    for (int y = stride / 2; y < img.rows; y += stride) {
        const T *row = img.ptr<T>(y);
        const uint8_t *m = mask.empty() ? nullptr : mask.ptr<uint8_t>(y);
        for (int x = stride / 2; x < img.cols; x += stride) {
            if (m && (m[x] > 127) == fromGround) continue;    // white is sky
            for (int c = 0; c < channels; ++c) values[c].push_back(row[x * step + c]);
        }
    }
}

// The level of the sky (or, `fromGround`, the ground) of one source.  `mask` is from
// `prepareMask`; without one the sky is the whole frame and there is no ground to measure.
inline Levels measure(const cv::Mat &img, const cv::Mat &mask, bool fromGround) {
    Levels out;
    if (img.empty() || (img.depth() != CV_8U && img.depth() != CV_16U)) return out;
    if (mask.empty() && fromGround) return out;
    if (!mask.empty() && (mask.rows != img.rows || mask.cols != img.cols)) return out;

    const int channels = std::min(img.channels(), 3);
    const int stride = std::max(1, (int)std::floor(std::sqrt((double)img.total() / kSamples)));
    std::vector<uint16_t> values[3];
    if (img.depth() == CV_8U) gatherSamples<uint8_t>(img, mask, fromGround, stride, values, channels);
    else gatherSamples<uint16_t>(img, mask, fromGround, stride, values, channels);
    if (values[0].size() < kMinSamples) return out;

    out.channels = channels;
    for (int c = 0; c < channels; ++c) out.v[c] = interquartileMean(values[c]);
    return out;
}

inline double medianOf(std::vector<double> &v) {
    const size_t n = v.size(), mid = n / 2;
    std::nth_element(v.begin(), v.begin() + mid, v.end());
    const double upper = v[mid];
    if (n % 2) return upper;
    return (upper + *std::max_element(v.begin(), v.begin() + mid)) / 2.0;
}

// The gain for each source, `offsets` being its frame index less the base's (the base is one
// of the sources, at 0).  All exactly 1 when fewer than three sources could be measured or, in
// every channel, the line at the median offset is within kFlatTolerance of the base's level.
// `depth` is the sources', for where black ends.
inline std::vector<Gain> gainsFor(const std::vector<Levels> &levels,
                                  const std::vector<int> &offsets, int depth) {
    std::vector<Gain> gains(levels.size(), unity());
    const double black = (depth == CV_8U ? 255.0 : 65535.0) * kBlackShare;
    double target[3] = {0, 0, 0};
    bool matched[3] = {false, false, false};
    bool moving = false;

    for (int c = 0; c < 3; ++c) {
        std::vector<double> x, y;
        for (size_t i = 0; i < levels.size(); ++i) {
            if (c >= levels[i].channels || levels[i].v[c] <= 0) continue;
            x.push_back(offsets[i]);
            y.push_back(std::log(levels[i].v[c]));
        }
        if (x.size() < 3) continue;

        std::vector<double> slopes;
        for (size_t i = 0; i < x.size(); ++i)
            for (size_t j = i + 1; j < x.size(); ++j)
                if (x[j] != x[i]) slopes.push_back((y[j] - y[i]) / (x[j] - x[i]));
        if (slopes.empty()) continue;
        const double slope = medianOf(slopes);

        std::vector<double> intercepts;
        for (size_t i = 0; i < x.size(); ++i) intercepts.push_back(y[i] - slope * x[i]);
        target[c] = std::exp(medianOf(intercepts));
        if (target[c] < black) continue;

        matched[c] = true;
        // What the unmatched median would sit at, less the base: the line read at the median
        // offset.  Zero for a window with as many sources after the base as before it.
        std::vector<double> places = x;
        if (std::fabs(std::exp(slope * medianOf(places)) - 1.0) > kFlatTolerance) moving = true;
    }
    if (!moving) return gains;

    for (size_t i = 0; i < levels.size(); ++i)
        for (int c = 0; c < levels[i].channels; ++c)
            if (matched[c] && levels[i].v[c] > 0)
                gains[i][c] = std::min(kMaxGain, std::max(kMinGain, target[c] / levels[i].v[c]));
    return gains;
}

// `src` scaled by `gain`, rounded and saturated, in a new Mat; `src` itself (no copy) when the
// gain is 1.  Never writes to `src`, which may be the image cache's.
inline cv::Mat apply(const cv::Mat &src, const Gain &gain) {
    if (isUnity(gain) || src.empty()) return src;
    cv::Mat out;
    cv::multiply(src, gain, out);
    return out;
}

} // namespace exposure
