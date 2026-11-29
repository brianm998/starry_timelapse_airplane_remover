/*
 CorpusScoring.swift — Metrics for `corpus-eval`, on sky/ground bitmaps.

 A mask's horizon is its *first ground row* per column (the image height when a column is all sky).
 Exact and approximate masks are scored by different rules and never share an aggregate.

 Exact (and not-yet-reviewed) masks:
   mean_error_pct    mean |detected - painted| per column, % of image height
   p95_error_pct     95th percentile (nearest rank) of the same
   columns_off_pct   % of columns off by more than 1% of the height
   signed_mean_pct   mean (detected - painted), % of height; positive = detected line too low
                     (ground called sky)
   sky_iou           intersection over union of the sky pixels, 0...1

 Approximate masks (what is painted sky is certainly sky; painted ground may hold sky):
   sky_miss_pct      % of painted-sky pixels detected as ground
   ground_leak_pct   % of painted-ground pixels detected as sky at least 2% of the image height
                     below the painted line of that column (nearer than that is not counted)
*/

import Foundation
import StarCore
import StarCppBridge

/// A sky (true) / ground (false) bitmap, row-major.
struct SkyMask: Sendable, Equatable {
    let width: Int
    let height: Int
    var sky: [Bool]

    init(width: Int, height: Int, sky: [Bool]) {
        precondition(sky.count == width * height)
        self.width = width
        self.height = height
        self.sky = sky
    }

    /// Sky above `rows[x]`, ground from it down.
    init(rows: [Int], height: Int) {
        let width = rows.count
        var sky = [Bool](repeating: false, count: width * height)
        for x in 0..<width {
            for y in 0..<max(0, min(height, rows[x])) { sky[y * width + x] = true }
        }
        self.init(width: width, height: height, sky: sky)
    }

    /// White = sky: the first channel above half of the depth's range.  No stretching, so an
    /// all-white or all-black mask stays what it is.
    init(image: PixelatedImage) throws {
        let w = image.width, h = image.height, channels = image.componentsPerPixel
        guard let raw = image.mat.dataPtr else { throw CorpusError("mask has no pixels") }
        var sky = [Bool](repeating: false, count: w * h)
        try withExtendedLifetime(image) {
            switch image.imageData {
            case .eightBit:
                let p = raw.assumingMemoryBound(to: UInt8.self)
                for y in 0..<h {
                    for x in 0..<w { sky[y * w + x] = p[y * image.bytesPerRow + x * channels] > 127 }
                }
            case .sixteenBit:
                let p = raw.assumingMemoryBound(to: UInt16.self)
                let stride = image.bytesPerRow / 2
                for y in 0..<h {
                    for x in 0..<w { sky[y * w + x] = p[y * stride + x * channels] > 32767 }
                }
            case .thirtyTwoBit:
                throw CorpusError("32-bit masks are not supported")
            }
        }
        self.init(width: w, height: h, sky: sky)
    }

    /// Nearest-neighbour resize.
    func resized(width w: Int, height h: Int) -> SkyMask {
        if w == width && h == height { return self }
        let sourceX = (0..<w).map { min(width - 1, Int((Double($0) + 0.5) * Double(width) / Double(w))) }
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let sy = min(height - 1, Int((Double(y) + 0.5) * Double(height) / Double(h)))
            for x in 0..<w { out[y * w + x] = sky[sy * width + sourceX[x]] }
        }
        return SkyMask(width: w, height: h, sky: out)
    }

    /// First ground row of every column; `height` for a column with no ground.
    func horizonRows() -> [Int] {
        var rows = [Int](repeating: height, count: width)
        for x in 0..<width {
            var y = 0
            while y < height && sky[y * width + x] { y += 1 }
            rows[x] = y
        }
        return rows
    }
}

enum Precision: String, Sendable {
    case exact, approximate
    /// Missing or null in the manifest: scored with the exact metrics, in a category of its own.
    case unreviewed

    init(manifestValue: String?, sample: String) throws {
        guard let value = manifestValue else { self = .unreviewed; return }
        guard let p = Precision(rawValue: value), p != .unreviewed else {
            throw CorpusError("Corpus sample \(sample): precision '\(value)' is not exact or approximate")
        }
        self = p
    }
}

typealias Metrics = [String: Double]

enum CorpusScoring {
    /// Columns off by more than this fraction of the height count in `columns_off_pct`.
    static let columnOffFraction = 0.01
    /// Depth below the painted line, as a fraction of the height, within which sky detected on
    /// approximately painted ground is not counted.
    static let leakBandFraction = 0.02

    static func score(detected: SkyMask, painted: SkyMask, precision: Precision) -> Metrics {
        precondition(detected.width == painted.width && detected.height == painted.height)
        return precision == .approximate
            ? approximate(detected: detected, painted: painted)
            : exact(detected: detected, painted: painted)
    }

    static func exact(detected: SkyMask, painted: SkyMask) -> Metrics {
        let h = Double(painted.height)
        let signed = zip(detected.horizonRows(), painted.horizonRows()).map { Double($0 - $1) }
        let errors = signed.map { abs($0) }.sorted()
        let n = Double(max(1, errors.count))
        let p95 = errors.isEmpty ? 0 : errors[max(0, (errors.count * 95 + 99) / 100 - 1)]
        var intersection = 0, union = 0
        for i in 0..<painted.sky.count {
            if detected.sky[i] || painted.sky[i] { union += 1 }
            if detected.sky[i] && painted.sky[i] { intersection += 1 }
        }
        return [
            "mean_error_pct": errors.reduce(0, +) / n / h * 100,
            "p95_error_pct": p95 / h * 100,
            "columns_off_pct": Double(errors.filter { $0 > columnOffFraction * h }.count) / n * 100,
            "signed_mean_pct": signed.reduce(0, +) / n / h * 100,
            "sky_iou": union == 0 ? 1 : Double(intersection) / Double(union),
        ]
    }

    static func approximate(detected: SkyMask, painted: SkyMask) -> Metrics {
        let w = painted.width, h = painted.height
        let lines = painted.horizonRows()
        let band = leakBandFraction * Double(h)
        var sky = 0, missed = 0, ground = 0, leaked = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if painted.sky[i] {
                    sky += 1
                    if !detected.sky[i] { missed += 1 }
                } else {
                    ground += 1
                    if detected.sky[i] && Double(y - lines[x]) >= band { leaked += 1 }
                }
            }
        }
        return [
            "sky_miss_pct": sky == 0 ? 0 : Double(missed) / Double(sky) * 100,
            "ground_leak_pct": ground == 0 ? 0 : Double(leaked) / Double(ground) * 100,
        ]
    }

    /// Higher is worse; ranks the overlays within one category.
    static func badness(_ m: Metrics) -> Double {
        if let e = m["mean_error_pct"] { return e }
        return (m["sky_miss_pct"] ?? 0) + (m["ground_leak_pct"] ?? 0)
    }

    /// Key-by-key mean of metrics that share their keys.
    static func mean(_ all: [Metrics]) -> Metrics {
        guard let first = all.first else { return [:] }
        var out: Metrics = [:]
        for key in first.keys {
            out[key] = all.reduce(0) { $0 + ($1[key] ?? 0) } / Double(all.count)
        }
        return out
    }
}
