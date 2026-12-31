#!/usr/bin/env python3
"""Separate the cost of reading a TIFF from the cost of decompressing it (min of K, one process).

    python3 scripts/profile/decode_bench.py <opencv dir> <scratch dir> <frame.tif> [frame.tif ...]

<opencv dir> is the repository's opencv/ (lib/macos/libopencv2.a).  For each frame it writes
uncompressed, PackBits and LZW copies and prints, in milliseconds: a cold read (F_NOCACHE, the
file written without caching), a warm read, decoding from memory (cv::imdecode: no disk), a warm
cv::imread, and for the uncompressed copy star's direct path (read plus RGB->BGR swap).
"""
import os, subprocess, sys

SOURCE = r'''
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <chrono>
#include <cstdio>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

static double now() {
    return std::chrono::duration<double, std::milli>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}
template <typename F> static double best(int k, F f) {
    double m = 1e18;
    for (int i = 0; i < k; ++i) { double t = now(); f(); t = now() - t; if (t < m) m = t; }
    return m;
}
static std::vector<uchar> slurp(const std::string &p, bool uncached) {
    int fd = open(p.c_str(), O_RDONLY);
    if (uncached) fcntl(fd, F_NOCACHE, 1);
    struct stat s; fstat(fd, &s);
    std::vector<uchar> out((size_t)s.st_size);
    size_t got = 0;
    while (got < out.size()) {
        ssize_t n = pread(fd, out.data() + got, out.size() - got, (off_t)got);
        if (n <= 0) break;
        got += (size_t)n;
    }
    close(fd);
    return out;
}
static void store(const std::string &p, const std::vector<uchar> &d) {
    int fd = open(p.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    fcntl(fd, F_NOCACHE, 1);
    size_t put = 0;
    while (put < d.size()) {
        ssize_t n = write(fd, d.data() + put, d.size() - put);
        if (n <= 0) break;
        put += (size_t)n;
    }
    fsync(fd); close(fd);
}
int main(int argc, char **argv) {
    const std::string scratch = argv[1];
    const int k = 5;
    printf("| frame | stored as | MB | cold read | warm read | decode from memory | warm imread | direct (read+swap) |\n");
    printf("|---|---|---|---|---|---|---|---|\n");
    for (int f = 2; f < argc; ++f) {
        cv::Mat image = cv::imread(argv[f], cv::IMREAD_UNCHANGED);
        if (image.empty()) { fprintf(stderr, "cannot read %s\n", argv[f]); return 1; }
        const struct { const char *name; int code; } kinds[] = {
          {"uncompressed", 1}, {"PackBits", 32773}, {"LZW", 5}};
        for (const auto &kind : kinds) {
            std::vector<uchar> encoded;
            cv::imencode(".tiff", image, encoded, {cv::IMWRITE_TIFF_COMPRESSION, kind.code});
            const std::string path = scratch + "/bench.tif";
            unlink(path.c_str());
            store(path, encoded);
            const double cold = best(k, [&] { slurp(path, true); });
            slurp(path, false);
            const double warm = best(k, [&] { slurp(path, false); });
            const double decode = best(k, [&] { cv::imdecode(encoded, cv::IMREAD_UNCHANGED); });
            const double imread = best(k, [&] { cv::imread(path, cv::IMREAD_UNCHANGED); });
            char direct[32] = "-";
            if (kind.code == 1) {
                const size_t pixels = image.total() * image.elemSize();
                snprintf(direct, sizeof direct, "%.0f", best(k, [&] {
                    cv::Mat m(image.rows, image.cols, image.type());
                    int fd = open(path.c_str(), O_RDONLY);
                    size_t got = 0;
                    while (got < pixels) {
                        ssize_t n = pread(fd, m.data + got, pixels - got, (off_t)(8 + got));
                        if (n <= 0) break;
                        got += (size_t)n;
                    }
                    close(fd);
                    if (m.channels() == 3) cv::cvtColor(m, m, cv::COLOR_RGB2BGR);
                }));
            }
            printf("| %d | %s | %.0f | %.0f | %.0f | %.0f | %.0f | %s |\n", f - 1, kind.name,
                   encoded.size() / 1e6, cold, warm, decode, imread, direct);
            unlink(path.c_str());
        }
    }
}
'''


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    opencv, scratch = sys.argv[1], sys.argv[2]
    os.makedirs(scratch, exist_ok=True)
    source, binary = os.path.join(scratch, "bench.cpp"), os.path.join(scratch, "bench")
    with open(source, "w") as f:
        f.write(SOURCE)
    subprocess.run(["/usr/bin/clang++", "-std=c++17", "-O2", "-I", os.path.join(opencv, "include"),
                    source, os.path.join(opencv, "lib/macos/libopencv2.a"), "-framework", "Accelerate",
                    "-framework", "OpenCL", "-lz", "-o", binary], check=True)
    subprocess.run([binary, scratch] + sys.argv[3:], check=True)


if __name__ == "__main__":
    main()
