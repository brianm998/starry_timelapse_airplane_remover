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
    return p;
}

void pib_sky_tracking_horizon(MatWrapperRef img,
                              const int *bandTopY,
                              const int *bandBottomY,
                              int width,
                              const SkyTrackingParams *params,
                              int *outHorizonY) {
    if (!outHorizonY || width <= 0) {
        Log_e("pib_sky_tracking_horizon: invalid arguments");
        return;
    }
    for (int c = 0; c < width; c++) outHorizonY[c] = -1;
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

        int first = imgW, last = -1, top = imgH, bot = -1;
        for (int c = 0; c < width; c++) {
            if (bandTopY[c] < 0 || bandBottomY[c] < 0) continue;
            if (bandBottomY[c] < bandTopY[c] || bandTopY[c] >= imgH) continue;
            first = std::min(first, c);
            last = std::max(last, c);
            top = std::min(top, bandTopY[c]);
            bot = std::max(bot, std::min(bandBottomY[c], imgH - 1));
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
        for (int c = first; c <= last; c++) {
            if (bandTopY[c] < 0 || bandBottomY[c] < 0) continue;
            if (bandBottomY[c] < bandTopY[c] || bandTopY[c] >= imgH) continue;
            const int lc = c - first;
            const int bt = bandTopY[c];
            const int bb = std::min(bandBottomY[c], imgH - 1);
            const int seedRow = std::max(0, bt - 5) - roiTop;
            cv::Vec3f seed = lab.at<cv::Vec3f>(seedRow, lc);
            double e0 = seed[0], e1 = seed[1], e2 = seed[2];
            int streak = 0, streakStart = -1, found = bb;
            for (int r = bt; r <= bb; r++) {
                cv::Vec3f v = lab.at<cv::Vec3f>(r - roiTop, lc);
                double d0 = v[0] - e0, d1 = v[1] - e1, d2 = v[2] - e2;
                if (d0 * d0 + d1 * d1 + d2 * d2 > thr2) {
                    if (streak == 0) streakStart = r;
                    if (++streak >= streakLen) { found = streakStart; break; }
                } else {
                    streak = 0;
                    e0 = (1 - a) * e0 + a * v[0];
                    e1 = (1 - a) * e1 + a * v[1];
                    e2 = (1 - a) * e2 + a * v[2];
                }
            }
            res[lc] = found;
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
        }
    } KHT_CATCH_LOG("pib_sky_tracking_horizon")
}
