// SkyTrackingHorizon.cpp — band-limited "sky tracking" horizon detector.
//
// Per column, walks down from just above the user's band keeping a running estimate of the
// sky colour (Lab), and returns the first row where the image stops looking like that sky.
// Unlike the random walker it never samples ground colour, so a low-contrast pale-sky /
// white-hill edge is found before a stronger edge further down.

#include "PixelatedImageBridge.h"
#include "MatWrapper.h"
#include "MatWrapperImpl.hpp"
#include "logging_impl.hpp"

#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>

#include <vector>
#include <algorithm>
#include <cmath>

// Any depth / 1, 3 or 4 channels -> 8-bit BGR. 16-bit is scaled by a fixed 1/257 (not by the
// data's maximum) so the same scene gives the same answer whatever its content.
static cv::Mat skyToBGR8(const cv::Mat& in) {
    cv::Mat c8;
    switch (in.depth()) {
        case CV_8U:  c8 = in; break;
        case CV_16U: in.convertTo(c8, CV_MAKETYPE(CV_8U, in.channels()), 1.0 / 257.0); break;
        default: {
            double mn, mx;
            cv::minMaxLoc(in.reshape(1), &mn, &mx);
            in.convertTo(c8, CV_MAKETYPE(CV_8U, in.channels()), mx > 255.0 ? 255.0 / mx : 1.0);
        }
    }
    cv::Mat bgr;
    if (c8.channels() == 4) cv::cvtColor(c8, bgr, cv::COLOR_BGRA2BGR);
    else if (c8.channels() == 3) bgr = c8;
    else cv::cvtColor(c8, bgr, cv::COLOR_GRAY2BGR);
    return bgr;
}

SkyTrackingParams pib_sky_tracking_default_params(void) {
    SkyTrackingParams p;
    p.threshold = 3.0;
    p.alpha = 0.2;
    p.streak = 3;
    p.boxWidth = 9;
    p.boxHeight = 3;
    p.medianWindow = 5;
    p.spikeMinHeight = 20;
    p.spikeMaxWidth = 40;
    p.extendBelow = -1;
    return p;
}

void pib_sky_tracking_horizon(MatWrapperRef img,
                              const int *bandTopY,
                              const int *bandBottomY,
                              int width,
                              const SkyTrackingParams *params,
                              int *outHorizonY,
                              int *outFound) {
    if (!outHorizonY || width <= 0) {
        Log_e("pib_sky_tracking_horizon: invalid arguments");
        return;
    }
    for (int c = 0; c < width; c++) outHorizonY[c] = -1;
    if (outFound) for (int c = 0; c < width; c++) outFound[c] = 0;
    if (!img || !bandTopY || !bandBottomY) {
        Log_e("pib_sky_tracking_horizon: invalid arguments");
        return;
    }

    try {
        SkyTrackingParams p = params ? *params : pib_sky_tracking_default_params();
        const cv::Mat& input = img->mat;
        const int imgH = input.rows, imgW = input.cols;
        if (imgW != width || input.empty()) {
            Log_e("pib_sky_tracking_horizon: width mismatch (%d vs %d)", width, imgW);
            return;
        }
        const int streakLen = std::max(1, p.streak);

        // Rows searched below the band bottom in column c.
        auto extFor = [&](int c) {
            const int bb = std::min(bandBottomY[c], imgH - 1);
            const int ext = p.extendBelow < 0 ? (bb - bandTopY[c] + 1) : p.extendBelow;
            return std::max(0, std::min(ext, imgH - 1 - bb));
        };

        int first = imgW, last = -1, top = imgH, bot = -1;
        for (int c = 0; c < width; c++) {
            if (bandTopY[c] < 0 || bandBottomY[c] < 0) continue;
            if (bandBottomY[c] < bandTopY[c] || bandTopY[c] >= imgH) continue;
            first = std::min(first, c);
            last = std::max(last, c);
            top = std::min(top, bandTopY[c]);
            bot = std::max(bot, std::min(bandBottomY[c], imgH - 1) + extFor(c));
        }
        if (last < first) {
            Log_w("pib_sky_tracking_horizon: no valid band columns");
            return;
        }
        const int roiTop = std::max(0, top - 30);
        const int roiBot = bot;

        // Column/row ROI: no copy of the full image.
        cv::Mat roi = input(cv::Range(roiTop, roiBot + 1), cv::Range(first, last + 1));
        cv::Mat bgr = skyToBGR8(roi);
        cv::Mat med;
        cv::medianBlur(bgr, med, 5);
        cv::Mat bgrF, lab;
        med.convertTo(bgrF, CV_32FC3, 1.0 / 255.0);
        cv::cvtColor(bgrF, lab, cv::COLOR_BGR2Lab);
        cv::blur(lab, lab, cv::Size(std::max(1, p.boxWidth), std::max(1, p.boxHeight)));

        const double thr2 = p.threshold * p.threshold;
        const double a = p.alpha;
        std::vector<int> res(last - first + 1, -1);
        std::vector<char> hit(last - first + 1, 0);
        for (int c = first; c <= last; c++) {
            if (bandTopY[c] < 0 || bandBottomY[c] < 0) continue;
            if (bandBottomY[c] < bandTopY[c] || bandTopY[c] >= imgH) continue;
            const int lc = c - first;
            const int bt = bandTopY[c];
            const int bb = std::min(bandBottomY[c], imgH - 1);
            const int seedRow = std::max(0, bt - 5) - roiTop;
            cv::Vec3f seed = lab.at<cv::Vec3f>(seedRow, lc);
            double e0 = seed[0], e1 = seed[1], e2 = seed[2];
            const int rEnd = bb + extFor(c);
            int streak = 0, streakStart = -1, found = bb;
            bool didFind = false;
            for (int r = bt; r <= rEnd; r++) {
                cv::Vec3f v = lab.at<cv::Vec3f>(r - roiTop, lc);
                double d0 = v[0] - e0, d1 = v[1] - e1, d2 = v[2] - e2;
                if (d0 * d0 + d1 * d1 + d2 * d2 > thr2) {
                    if (streak == 0) streakStart = r;
                    if (++streak >= streakLen) { found = streakStart; didFind = true; break; }
                } else {
                    streak = 0;
                    e0 = (1 - a) * e0 + a * v[0];
                    e1 = (1 - a) * e1 + a * v[1];
                    e2 = (1 - a) * e2 + a * v[2];
                }
            }
            res[lc] = found;
            hit[lc] = didFind ? 1 : 0;
        }

        // Spike filter: short runs of columns far from the median of their surroundings are
        // sky noise, not terrain; replace them by interpolation between the run's neighbours.
        if (p.spikeMaxWidth > 0 && p.spikeMinHeight > 0) {
            const int n = (int)res.size(), W = p.spikeMaxWidth, reach = 2 * W;
            std::vector<char> dev(n, 0);
            std::vector<int> win;
            for (int i = 0; i < n; i++) {
                if (!hit[i]) continue;
                win.clear();
                for (int k = std::max(0, i - reach); k <= std::min(n - 1, i + reach); k++)
                    if (hit[k] && !(k == i)) win.push_back(res[k]);
                if (win.empty()) continue;
                std::nth_element(win.begin(), win.begin() + win.size() / 2, win.end());
                if (std::abs(res[i] - win[win.size() / 2]) > p.spikeMinHeight) dev[i] = 1;
            }
            std::vector<int> out = res;
            for (int i = 0; i < n;) {
                if (!dev[i]) { i++; continue; }
                int e = i;
                while (e + 1 < n && dev[e + 1]) e++;
                // A spike's flanks are smeared by the blur and often fall through without an
                // edge; they belong to the run, not to its neighbours.
                int s0 = i;
                while (s0 > 0 && !hit[s0 - 1]) s0--;
                while (e + 1 < n && !hit[e + 1]) e++;
                i = s0;
                const int width = e - i + 1;
                if (width <= W) {
                    const bool hasL = i > 0 && hit[i - 1], hasR = e + 1 < n && hit[e + 1];
                    if (hasL || hasR) {
                        const double l = hasL ? res[i - 1] : res[e + 1];
                        const double r = hasR ? res[e + 1] : res[i - 1];
                        for (int k = i; k <= e; k++) {
                            const double t = (double)(k - (i - 1)) / (double)(width + 1);
                            out[k] = (int)std::lround(l + (r - l) * t);
                        }
                    }
                }
                i = e + 1;
            }
            res = out;
        }

        // Median across columns (window skips unsolved columns).
        const int half = std::max(0, p.medianWindow / 2);
        std::vector<int> win;
        for (int lc = 0; lc < (int)res.size(); lc++) {
            if (res[lc] < 0) continue;
            win.clear();
            for (int k = std::max(0, lc - half); k <= std::min((int)res.size() - 1, lc + half); k++)
                if (res[k] >= 0) win.push_back(res[k]);
            std::nth_element(win.begin(), win.begin() + win.size() / 2, win.end());
            outHorizonY[first + lc] = win[win.size() / 2];
            if (outFound) outFound[first + lc] = hit[lc];
        }
    } KHT_CATCH_LOG("pib_sky_tracking_horizon")
}
