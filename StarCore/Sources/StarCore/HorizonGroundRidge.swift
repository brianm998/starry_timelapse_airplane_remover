/*
 HorizonGroundRidge.swift — the horizon found from the ground up, over black ground.

 The base methods look for the strongest sky/ground edge, and over black ground under a glow
 strip with dark clouds above it the clouds win: their edges are far stronger than the dim
 ridge.  Scanning each column from the bottom edge upward, the first sustained rise above the
 ground's level is the ridge, whatever is above it.  That holds only where the ground really is
 dark and even, so the estimate declines everywhere else.  Decision 4726.
*/

import Foundation

enum HorizonGroundRidge {

    /// The bottom strip that gives the ground's level and noise, as a fraction of the height.
    static let bottomStripFraction = 0.02

    /// The brightest a ground may be, as a fraction of full scale, in any of `bottomSegments`
    /// slices of the bottom strip.  Lit ground, snow and water reflections are above it.
    static let maxGroundLevel: Float = 0.03
    static let bottomSegments = 16

    /// A pixel has risen above the ground when it is over its level by `noiseMultiple` noise
    /// deviations, and by at least `minRise` of full scale.
    static let noiseMultiple: Float = 6
    static let minRise: Float = 0.002

    /// The horizontal box smoothing, and the rows a rise must last, as divisors of the width
    /// and height (9px and 5px at working size): wider than a star, shorter than a ridge.
    static let smoothingDivisor = 180
    static let runDivisor = 180

    /// The column median over the ridge, as a divisor of the width: wider than a lamp on the ground.
    static let medianDivisor = 32

    /// The share of columns that must have a ridge.
    static let minFoundShare = 0.8

    /// The share of columns that may sit `roughTolerance` of the height off the median line, and
    /// the largest step of that line between neighbouring columns.
    static let maxRoughShare = 0.05
    static let roughTolerance = 0.02
    static let maxStep = 0.04

    /// The median ridge must be at least this far down the frame.
    static let minRidgeDepth = 0.6

    /// The share of columns whose seed must be a seed band or more above the ridge before any
    /// seed is moved.
    static let minLoweredShare = 0.1

    /// The first ground row of each column of `image`, or nil when the frame has no black ground
    /// with a continuous ridge to trust.
    static func estimate(image: PixelatedImage) -> [Int]? {
        let w = image.width, h = image.height
        let channels = image.componentsPerPixel
        let used = min(3, channels)
        func plane<T: FixedWidthInteger & UnsignedInteger>(_ buffer: UnsafeBufferPointer<T>) -> [Float] {
            let stride = image.bytesPerRow / MemoryLayout<T>.size
            let scale = 1 / (Float(T.max) * Float(used))
            var out = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    var sum: Float = 0
                    for c in 0..<used { sum += Float(buffer[y * stride + x * channels + c]) }
                    out[y * w + x] = sum * scale
                }
            }
            return out
        }
        switch image.imageData {
        case .eightBit(let buffer): return estimate(luminance: plane(buffer), width: w, height: h)
        case .sixteenBit(let buffer): return estimate(luminance: plane(buffer), width: w, height: h)
        case .thirtyTwoBit: return nil
        }
    }

    /// `estimate(image:)` on a row-major luminance plane in `0...1`.
    static func estimate(luminance: [Float], width w: Int, height h: Int) -> [Int]? {
        guard w >= bottomSegments * 2, h >= 100, luminance.count == w * h else { return nil }

        let stripRows = max(4, Int(Double(h) * bottomStripFraction))
        let stripTop = h - stripRows
        for segment in 0..<bottomSegments {
            let columns = (segment * w / bottomSegments)..<((segment + 1) * w / bottomSegments)
            var values: [Float] = []
            values.reserveCapacity(columns.count * stripRows)
            for y in stripTop..<h { values.append(contentsOf: luminance[(y * w + columns.lowerBound)..<(y * w + columns.upperBound)]) }
            if median(values) > maxGroundLevel { return nil }
        }
        let strip = Array(luminance[(stripTop * w)...])
        let level = median(strip)
        let noise = 1.4826 * median(strip.map { abs($0 - level) })
        let threshold = level + max(noiseMultiple * noise, minRise)

        // Per row from the bottom up, count how long each column has stayed above the threshold:
        // the first run long enough ends the column's scan.
        let half = max(1, w / smoothingDivisor / 2)
        let run = max(3, h / runDivisor)
        var ridge = [Int?](repeating: nil, count: w)
        var lengths = [Int](repeating: 0, count: w)
        var remaining = w
        var y = h - 1
        while y >= 0 && remaining > 0 {
            let row = y * w
            var sum: Float = 0
            var count = 0
            for x in 0...half where x < w { sum += luminance[row + x]; count += 1 }
            for x in 0..<w {
                if ridge[x] == nil {
                    lengths[x] = sum / Float(count) > threshold ? lengths[x] + 1 : 0
                    if lengths[x] == run {
                        // `y` is the top of the run; the ground starts under its lowest row.
                        ridge[x] = y + run
                        remaining -= 1
                    }
                }
                if x + half + 1 < w { sum += luminance[row + x + half + 1]; count += 1 }
                if x - half >= 0 { sum -= luminance[row + x - half]; count -= 1 }
            }
            y -= 1
        }

        // A rise that starts inside the bottom strip is no ridge over the ground measured there.
        let found = (0..<w).filter { ridge[$0].map { $0 < stripTop } ?? false }
        guard Double(found.count) >= minFoundShare * Double(w) else { return nil }

        // Fill the other columns from their neighbours, then take the median across columns.
        var filled = [Int](repeating: 0, count: w)
        var next = 0
        for x in 0..<w {
            while next < found.count && found[next] < x { next += 1 }
            let right = found[min(next, found.count - 1)]
            let left = next < found.count && right == x ? x : found[max(0, next - 1)]
            let a = ridge[left] ?? 0, b = ridge[right] ?? 0
            filled[x] = right > left ? a + (b - a) * (x - left) / (right - left) : (x < right ? b : a)
        }
        let window = max(3, w / medianDivisor) / 2
        let line = (0..<w).map { x in
            let values = filled[max(0, x - window)...min(w - 1, x + window)].sorted()
            return values[values.count / 2]
        }

        let rough = (0..<w).filter { Double(abs(filled[$0] - line[$0])) > roughTolerance * Double(h) }.count
        guard Double(rough) <= maxRoughShare * Double(w),
              (1..<w).allSatisfy({ Double(abs(line[$0] - line[$0 - 1])) <= maxStep * Double(h) }),
              Double(line.sorted()[w / 2]) >= minRidgeDepth * Double(h)
        else { return nil }
        return line
    }

    /// `seed` with each column that is nil, or more than a seed band above `ridge`, moved down
    /// onto it; unchanged unless at least `minLoweredShare` of the columns are that far above.
    /// A seed is never moved up.
    static func loweredSeed(_ seed: [Int?], ridge: [Int], imageHeight: Int) -> [Int?] {
        guard seed.count == ridge.count else { return seed }
        let band = max(2, Int(Double(imageHeight) * CombinedHorizonDetector.seedBandFraction))
        func isAbove(_ x: Int) -> Bool { seed[x].map { ridge[x] - $0 > band } ?? false }
        let above = seed.indices.filter(isAbove).count
        guard Double(above) >= minLoweredShare * Double(seed.count) else { return seed }
        return seed.indices.map { x in seed[x] == nil || isAbove(x) ? ridge[x] : seed[x] }
    }

    /// `line` with every column above `ridge` moved down onto it.
    static func held(_ line: [Int?], onOrBelow ridge: [Int]) -> [Int?] {
        guard line.count == ridge.count else { return line }
        return line.enumerated().map { x, y in y.map { max($0, ridge[x]) } }
    }

    private static func median(_ values: [Float]) -> Float {
        values.sorted()[values.count / 2]
    }
}
