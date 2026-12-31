import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Whether a blob's light is also at the same spot of sky in frames farther away than the two
/// neighbours detection compares with.
///
/// A star uncovered by a moving cloud looks like something that appeared once when its neighbours
/// are all there is to go by, but some frames further on it shows again, in the same place among the
/// stars.  A plane or a satellite has moved on by then.  "The same place" is found by composing the
/// sky homographies alignment already stored (`starHomographyChain`).
///
/// For each frame offset the blob's brightness above its surroundings is compared, pixel by pixel,
/// with the brightest the other frame holds near the same sky position above *its* surroundings
/// there, so a bright cloud passing over the spot is not taken for the star.  The match is the share
/// of the blob's excess the other frame also has, from 0 to 1.
public struct SkyPersistence: Sendable, Equatable {
    /// The best match over the offsets looked at, -1 when none could be looked at.
    public let persistence: Double
    /// The share of those offsets that matched at least `matchThreshold`, -1 when there were none.
    public let fraction: Double

    public init(persistence: Double, fraction: Double) {
        self.persistence = persistence
        self.fraction = fraction
    }

    public static let unknown = SkyPersistence(persistence: -1, fraction: -1)

    /// Frames away from the blob's own that are looked at.  The immediate neighbours are not:
    /// detection has already compared with those.
    public static let offsets = [-20, -10, -5, -2, 2, 5, 10, 20]

    public static let matchThreshold = 0.5

    /// A larger blob is sampled at this many of its pixels.
    static let maxSamples = 1000

    /// Finds the groups that have no values yet and works them out, decoding each other frame's
    /// original once for all of them and holding only one at a time.
    public static func prepare(_ groups: [OutlierGroup]) async {
        var byFrame: [Int: (frame: FrameAirplaneRemover, groups: [OutlierGroup])] = [:]
        for group in groups {
            guard let frame = await group.frame else { continue }
            byFrame[frame.frameIndex, default: (frame, [])].groups.append(group)
        }
        for (_, entry) in byFrame {
            await entry.frame.computeSkyPersistence(for: entry.groups)
        }
    }
}

/// Brightness of a frame's pixels, for sampling.
protocol LumaSource: Sendable {
    var width: Int { get }
    var height: Int { get }
    /// The brightness at a pixel inside the image.
    func luma(x: Int, y: Int) -> Double
}

extension PixelatedImage: LumaSource {
    /// The mean of the colour channels, leaving out any alpha.
    func luma(x: Int, y: Int) -> Double {
        let channels = min(3, componentsPerPixel)
        let offset = (y * width + x) * componentsPerPixel
        var sum = 0
        switch imageData {
        case .sixteenBit(let buffer):
            for c in 0..<channels { sum += Int(buffer[offset + c]) }
        case .eightBit(let buffer):
            for c in 0..<channels { sum += Int(buffer[offset + c]) }
        case .thirtyTwoBit(let buffer):
            for c in 0..<channels { sum += Int(buffer[offset + c]) }
        }
        return Double(sum) / Double(channels)
    }
}

/// What of a blob is sampled.
struct SkyPersistenceBlob: Sendable {
    let bounds: BoundingBox
    /// In frame coordinates, in row order.
    let pixels: [(x: Int, y: Int)]

    init(bounds: BoundingBox, pixels: [(x: Int, y: Int)]) {
        self.bounds = bounds
        self.pixels = pixels.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    init(of group: OutlierGroup) {
        self.init(bounds: group.bounds, pixels: group.pixelSet.map { (x: $0.x, y: $0.y) })
    }
}

/// The arithmetic of `SkyPersistence`, with the images and homographies handed in.
enum SkyPersistenceCalculator {

    /// A blob as its own frame shows it: the pixels brighter than the ring around the blob's box,
    /// by how much, and that ring.
    private struct Prepared {
        let samples: [(x: Int, y: Int, excess: Double)]
        let ring: [(x: Int, y: Int)]
        let total: Double
    }

    /// - Parameters:
    ///   - transform: the row-major homography from frame `frameIndex` into the given frame, or nil.
    ///   - load: the given frame's image, or nil.
    static func compute<Image: LumaSource>(
      blobs: [SkyPersistenceBlob],
      frameIndex: Int,
      offsets: [Int] = SkyPersistence.offsets,
      transform: (Int) async -> [Double]?,
      load: (Int) async -> Image?
    ) async -> [SkyPersistence]
    {
        let unknown = [SkyPersistence](repeating: .unknown, count: blobs.count)
        if blobs.isEmpty { return unknown }

        // the blob's own frame is read first and let go before any other is loaded
        guard let prepared = await prepare(blobs, image: load(frameIndex)) else { return unknown }
        if prepared.allSatisfy({ $0 == nil }) { return unknown }

        var best = [Double](repeating: -1, count: blobs.count)
        var usable = [Int](repeating: 0, count: blobs.count)
        var matched = [Int](repeating: 0, count: blobs.count)

        for offset in offsets {
            let other = frameIndex + offset
            if other < 0 { continue }
            guard let homography = await transform(other), homography.count == 9,
                  let image = await load(other)
            else { continue }
            let radius = windowRadius(width: image.width, height: image.height)
            for (index, blob) in prepared.enumerated() {
                guard let blob,
                      let match = match(blob, through: homography, in: image, radius: radius)
                else { continue }
                best[index] = max(best[index], match)
                usable[index] += 1
                if match >= SkyPersistence.matchThreshold { matched[index] += 1 }
            }
        }

        return blobs.indices.map { index in
            usable[index] == 0
              ? .unknown
              : SkyPersistence(persistence: best[index],
                               fraction: Double(matched[index]) / Double(usable[index]))
        }
    }

    /// How far around a mapped pixel the other frame is searched, in pixels.
    static func windowRadius(width: Int, height: Int) -> Int {
        max(2, Int((2 * FrameScale(width: Double(width), height: Double(height)).factor).rounded()))
    }

    /// How wide the ring around a blob's box is, in pixels.
    static func ringWidth(width: Int, height: Int) -> Int {
        max(3, Int((4 * FrameScale(width: Double(width), height: Double(height)).factor).rounded()))
    }

    private static func prepare<Image: LumaSource>(_ blobs: [SkyPersistenceBlob],
                                                   image: Image?) -> [Prepared?]?
    {
        guard let image else { return nil }
        let width = image.width, height = image.height
        let margin = ringWidth(width: width, height: height)
        return blobs.map { blob -> Prepared? in
            var ring: [(x: Int, y: Int)] = []
            let box = blob.bounds
            let minX = box.min.x - margin, maxX = box.max.x + margin
            let minY = box.min.y - margin, maxY = box.max.y + margin
            for y in max(0, minY)...max(0, min(height - 1, maxY)) {
                for x in max(0, minX)...max(0, min(width - 1, maxX)) {
                    if x >= box.min.x, x <= box.max.x, y >= box.min.y, y <= box.max.y { continue }
                    ring.append((x, y))
                }
            }
            guard !ring.isEmpty else { return nil }
            let background = median(ring.map { image.luma(x: $0.x, y: $0.y) })

            let step = max(1, (blob.pixels.count + SkyPersistence.maxSamples - 1)
                              / SkyPersistence.maxSamples)
            var samples: [(x: Int, y: Int, excess: Double)] = []
            var total = 0.0
            for i in stride(from: 0, to: blob.pixels.count, by: step) {
                let (x, y) = blob.pixels[i]
                guard x >= 0, x < width, y >= 0, y < height else { continue }
                let excess = image.luma(x: x, y: y) - background
                if excess > 0 {
                    samples.append((x, y, excess))
                    total += excess
                }
            }
            // nothing brighter than its surroundings leaves nothing to look for
            guard total > 0 else { return nil }
            return Prepared(samples: samples, ring: ring, total: total)
        }
    }

    /// The share of the blob's excess found at the same sky position in `image`, or nil when that
    /// position is not inside it.
    private static func match<Image: LumaSource>(_ blob: Prepared,
                                                 through homography: [Double],
                                                 in image: Image,
                                                 radius: Int) -> Double?
    {
        let width = image.width, height = image.height

        var surroundings: [Double] = []
        surroundings.reserveCapacity(blob.ring.count)
        for point in blob.ring {
            guard let q = map(point.x, point.y, homography, width: width, height: height)
            else { continue }
            surroundings.append(image.luma(x: q.x, y: q.y))
        }
        guard !surroundings.isEmpty else { return nil }
        let background = median(surroundings)

        var found = 0.0
        for sample in blob.samples {
            guard let q = map(sample.x, sample.y, homography, width: width, height: height)
            else { return nil }
            var brightest = 0.0
            for y in max(0, q.y - radius)...min(height - 1, q.y + radius) {
                for x in max(0, q.x - radius)...min(width - 1, q.x + radius) {
                    brightest = max(brightest, image.luma(x: x, y: y))
                }
            }
            found += min(sample.excess, max(0, brightest - background))
        }
        return found / blob.total
    }

    /// The nearest pixel to where `h` sends (x, y), nil when that is outside the image.
    private static func map(_ x: Int, _ y: Int, _ h: [Double],
                            width: Int, height: Int) -> (x: Int, y: Int)?
    {
        let dx = Double(x), dy = Double(y)
        let w = h[6] * dx + h[7] * dy + h[8]
        guard abs(w) > 1e-9 else { return nil }
        let qx = ((h[0] * dx + h[1] * dy + h[2]) / w).rounded()
        let qy = ((h[3] * dx + h[4] * dy + h[5]) / w).rounded()
        guard qx >= 0, qy >= 0, qx <= Double(width - 1), qy <= Double(height - 1) else { return nil }
        return (Int(qx), Int(qy))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
    }
}

extension FrameAirplaneRemover {
    /// Gives each of `groups`, which are this frame's, its sky persistence values, unless it has
    /// them already.
    func computeSkyPersistence(for groups: [OutlierGroup]) async {
        var missing: [OutlierGroup] = []
        for group in groups where await group.skyPersistence == nil {
            missing.append(group)
        }
        if missing.isEmpty { return }

        let start = Date().timeIntervalSince1970
        let index = frameIndex
        let accessor = imageAccessor
        let database = configManager.homographyDatabase
        let values = await SkyPersistenceCalculator.compute(
          blobs: missing.map { SkyPersistenceBlob(of: $0) },
          frameIndex: index,
          transform: { other in
              await starHomographyChain.transform(from: index, to: other, database: database)
          },
          load: { other -> PixelatedImage? in
              guard other >= 0, other < accessor.imageSequence.source.frameCount else { return nil }
              return try? await accessor.load(frameIndex: other, type: .original, atSize: .original)
          })
        for (group, value) in zip(missing, values) {
            await group.set(skyPersistence: value)
        }
        Log.i("frame \(index) sky persistence of \(missing.count) groups took " +
              "\(Date().timeIntervalSince1970 - start) seconds")
    }
}
