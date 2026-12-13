// StarCppBridge.cpp — OpenCV cv::HoughLines bridge for the blob line finder
#include "StarCppBridge.h"
#include "MatWrapperImpl.hpp"
#include "logging_impl.hpp"

#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>

#include <cmath>
#include <vector>
#include <cstdlib>

// Lines come back in the convention the Swift side expects (the one the retired KHT used):
// polar about the image centre, theta in degrees, rho >= 0, votes.  OpenCV's HoughLines reports
// x cos t + y sin t = rho about the top-left corner, so the centre is subtracted here.
int hough_lines_translate(MatWrapperRef image, KHTLine **outLines) {
    if (!image || !outLines) return 0;
    *outLines = nullptr;
    try {
        cv::Mat im = image->mat.clone();
        double width = im.cols, height = im.rows;

        cv::Mat eightBit;
        im.convertTo(eightBit, CV_8U);

        std::vector<cv::Vec3f> found;   // rho, theta, votes; highest votes first
        cv::HoughLines(eightBit, found, 1, CV_PI / 180, 8);

        int count = (int)found.size();
        if (count == 0) return 0;

        auto *lines = (KHTLine *)malloc(sizeof(KHTLine) * count);
        for (int i = 0; i < count; i++) {
            double thetaRad = found[i][1];
            double c = std::cos(thetaRad), s = std::sin(thetaRad);
            double rho = found[i][0] - (width * 0.5 * c + height * 0.5 * s);
            double theta = thetaRad * 180.0 / CV_PI;
            if (rho < 0) {
                rho = -rho;
                theta = fmod(theta + 180, 360);
            }
            lines[i].theta = theta;
            lines[i].rho = rho;
            lines[i].votes = (int)found[i][2];
        }

        *outLines = lines;
        return count;
    } KHT_CATCH_LOG("hough_lines_translate")
    return 0;
}

void kht_free_lines(KHTLine *lines) {
    free(lines);
}
