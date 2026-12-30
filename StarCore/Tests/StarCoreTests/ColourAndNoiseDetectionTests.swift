import XCTest
import StarCppBridge
@testable import StarCore

/// Detection from a subtraction that keeps each light's colour, at a level set from the frame's
/// own noise: `PixelatedImage.subtract`, `SubtractionNoise` and `FullFrameBlobber` together,
/// with the strong processor's blob arguments.
final class ColourAndNoiseDetectionTests: XCTestCase {

    /// A repeatable source of Gaussian noise (SplitMix64 and Box-Muller).
    private struct Gaussian {
        var state: UInt64

        private mutating func uniform() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return (Double((z ^ (z >> 31)) >> 11) + 0.5) / Double(1 << 53)
        }

        mutating func next() -> Double {
            (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform())
        }
    }

    /// A three channel 16 bit frame of flat grey sky with noise, plus whatever `light` adds.
    private func frame(width: Int, height: Int, sigma: Double, seed: UInt64,
                       light: (Int, Int, Int) -> Int = { _, _, _ in 0 }) -> PixelatedImage
    {
        var noise = Gaussian(state: seed)
        let count = width * height * 3
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<3 {
                    let value = 20000 + noise.next() * sigma + Double(light(x, y, c))
                    data[(y * width + x) * 3 + c] = UInt16(max(0, min(65535, value.rounded())))
                }
            }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                       componentsPerPixel: 3),
                             bytesPerRow: width * 3 * 2,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private func subtraction(_ original: PixelatedImage,
                             _ reference: PixelatedImage) throws -> [UInt16]
    {
        let difference = try original.subtract(reference)
        guard case .sixteenBit(let buffer) = difference.imageData else {
            throw "subtraction is not 16 bit"
        }
        return Array(buffer)
    }

    private func strongArgs() throws -> BlobFinder.Args {
        for step in StrongBlobProcessor().steps {
            if case .findBlobs(let args) = step { return args }
        }
        throw "the strong processor finds no blobs"
    }

    private func blobs(in values: [UInt16], width: Int, height: Int,
                       level: UInt16) async throws -> [Blob]
    {
        var config = Config()
        config.useGPUForMerge = false
        let blobber = try await FullFrameBlobber(config: config,
                                                 args: try strongArgs().with(minPixelIntensity: level),
                                                 imageWidth: width,
                                                 imageHeight: height,
                                                 subtractionPixelData: values,
                                                 frameIndex: 0,
                                                 neighborType: .eight)
        blobber.sortPixels()
        await blobber.process()
        return Array(blobber.blobMap.values)
    }

    private func level(for values: [UInt16], width: Int, height: Int) throws -> UInt16 {
        SubtractionNoise.threshold(
          floor: try strongArgs().minPixelIntensity,
          noise: SubtractionNoise.noise(in: values, width: width, height: height))
    }

    // MARK: - colour

    func testRedGreenBlueAndWhiteLightsOfEqualStrengthAreAllFound() async throws {
        let width = 160, height = 40
        // a 5x5 light every 40 pixels: the first three in one channel each, the last in all.
        // In grey the three are 900, 4700 and 2400 of the 8000, all under the level.
        func light(_ x: Int, _ y: Int, _ c: Int) -> Int {
            guard (18..<23).contains(y), (18..<23).contains(x % 40) else { return 0 }
            let which = x / 40
            return which == 3 || which == c ? 8000 : 0
        }
        let values = try subtraction(
          frame(width: width, height: height, sigma: 200, seed: 1, light: light),
          frame(width: width, height: height, sigma: 200, seed: 2))

        let level = try level(for: values, width: width, height: height)
        XCTAssertEqual(level, try strongArgs().minPixelIntensity, "a quiet frame keeps the floor")

        let found = try await blobs(in: values, width: width, height: height, level: level)
        var boxes: [BoundingBox] = []
        for blob in found { boxes.append(await blob.boundingBox()) }
        for which in 0..<4 {
            let x = which * 40 + 20
            XCTAssertTrue(boxes.contains { $0.min.x <= x && $0.max.x >= x
                                             && $0.min.y <= 20 && $0.max.y >= 20 },
                          "light \(which) was not found")
        }
        XCTAssertEqual(found.count, 4)
    }

    // MARK: - noise

    func testFalseBlobsDoNotGrowWithTheNoise() async throws {
        let size = 384
        var adaptive: [Int] = []
        var fixed: [Int] = []
        for sigma in [1000.0, 2000.0] {
            let values = try subtraction(frame(width: size, height: size, sigma: sigma, seed: 3),
                                         frame(width: size, height: size, sigma: sigma, seed: 4))
            let level = try level(for: values, width: size, height: size)
            adaptive.append(try await blobs(in: values, width: size, height: size,
                                            level: level).count)
            fixed.append(try await blobs(in: values, width: size, height: size,
                                         level: try strongArgs().minPixelIntensity).count)
        }

        // ten is added to both so that a handful against none is not an infinite ratio
        let ratio = Double(adaptive[1] + 10) / Double(adaptive[0] + 10)
        XCTAssertTrue((0.5...2).contains(ratio), "false blobs: \(adaptive)")
        // the control: the fixed level lets the noise through
        XCTAssertGreaterThan(fixed[1], 2 * (fixed[0] + 10), "false blobs: \(fixed)")
    }

    func testAStreakIsStillFoundInTheNoisierFrame() async throws {
        let size = 384
        let streak = { (x: Int, y: Int, c: Int) -> Int in
            (100..<200).contains(x) && (190..<193).contains(y) ? 30000 : 0
        }
        let values = try subtraction(
          frame(width: size, height: size, sigma: 2000, seed: 5, light: streak),
          frame(width: size, height: size, sigma: 2000, seed: 6))
        let level = try level(for: values, width: size, height: size)
        XCTAssertGreaterThan(level, try strongArgs().minPixelIntensity)

        let found = try await blobs(in: values, width: size, height: size, level: level)
        var sizes: [Int] = []
        for blob in found {
            let box = await blob.boundingBox()
            if box.min.y <= 191, box.max.y >= 191, box.min.x < 200, box.max.x >= 100 {
                sizes.append(await blob.size())
            }
        }
        XCTAssertGreaterThan(sizes.reduce(0, +), 200, "the streak was not found: \(sizes)")
    }

    // MARK: - the estimate

    func testTheNoiseIsReadFromTheSkyOnly() {
        // two rows of sky, one of ground full of large values, one of sky below the cut
        let values: [UInt16] = [0, 100, 200, 300,   0, 0, 0, 0,
                                9000, 9000, 9000, 9000,   50000, 50000, 50000, 50000]
        var sky = [UInt8](repeating: 255, count: 16)
        for i in 8..<12 { sky[i] = 0 }
        XCTAssertEqual(SubtractionNoise.noise(in: values, width: 4, height: 4,
                                              skyMask: sky, ignoreLowerPixels: 1), 100)
        // without a mask, or with one of another size, every row above the cut counts
        XCTAssertEqual(SubtractionNoise.noise(in: values, width: 4, height: 4,
                                              ignoreLowerPixels: 1), 9000)
        XCTAssertEqual(SubtractionNoise.noise(in: values, width: 4, height: 4,
                                              skyMask: [255], ignoreLowerPixels: 1), 9000)
        // lights on a sky with no noise are not noise
        XCTAssertEqual(SubtractionNoise.noise(in: [0, 0, 0, 30000], width: 4, height: 1), 0)
        XCTAssertNil(SubtractionNoise.noise(in: values, width: 4, height: 4,
                                            skyMask: [UInt8](repeating: 0, count: 16)))
    }

    func testTheLevelNeverGoesBelowTheFloor() {
        XCTAssertEqual(SubtractionNoise.threshold(floor: 6000, noise: nil), 6000)
        XCTAssertEqual(SubtractionNoise.threshold(floor: 6000, noise: 100), 6000)
        XCTAssertEqual(SubtractionNoise.threshold(floor: 6000, noise: 2000), 12000)
        XCTAssertEqual(SubtractionNoise.threshold(floor: 6000, noise: 40000), 65535)
    }
}

/// The level `BlobFinder.process` works at, over a stored subtraction image: raised by the
/// noise of the sky, and by nothing below the horizon or the ignored rows.
final class NoiseLevelInDetectionTests: FrameHarnessTestCase {

    private static let width = 128
    private static let height = 96
    private static let streak = BoundingBox(min: Coord(x: 10, y: 20), max: Coord(x: 100, y: 22))

    /// A sky of `noise`, with lone spikes 4.5 times as strong (above the floor at both noise
    /// levels used here), one strong streak, and from row 48 down a much brighter ground.
    private static func subtraction(noise: UInt16) -> PixelatedImage {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var value = x % 4 == 2 && y % 4 == 2 ? noise / 2 * 9 : noise
                if (streak.min.x...streak.max.x).contains(x),
                   (streak.min.y...streak.max.y).contains(y) { value = 30_000 }
                if y >= height / 2 { value = 40_000 }
                data[y * width + x] = value
            }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                             bytesPerRow: width * 2,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    /// The boxes of the blobs the strong processor's blob step finds above row 48.
    private func skyBlobs(noise: UInt16,
                          configure: @escaping (inout Config, String) -> Void,
                          mask: PixelatedImage? = nil) async throws -> [BoundingBox]
    {
        harness?.cleanUp()
        let h = try await FrameHarness.make(frameCount: 1, named: "noiseLevel", configure: configure)
        harness = h
        try h.plantImage(Self.subtraction(noise: noise), ofType: .subtraction)
        if let mask { try h.plantReferenceMask(mask, perFrame: false) }

        let processor = StrongBlobProcessor()
        processor.steps = processor.steps.filter {
            if case .findBlobs = $0 { true } else { false }
        }
        let blobs = try await processor.process(frame: h.frame)

        var boxes: [BoundingBox] = []
        for blob in blobs.values {
            let box = await blob.boundingBox()
            if box.min.y < Self.height / 2 { boxes.append(box) }
        }
        return boxes
    }

    func testTheSkysNoiseRaisesTheLevelAndTheGroundsDoesNot() async throws {
        for noise: UInt16 in [2000, 4000] {
            let found = try await skyBlobs(
              noise: noise,
              configure: { config, _ in config.useGPUForMerge = false },
              mask: FrameHarness.flatMask(width: Self.width, height: Self.height,
                                          at: Self.height / 2))
            XCTAssertEqual(found, [Self.streak], "noise \(noise)")
        }
    }

    func testTheIgnoredRowsDoNotRaiseTheLevel() async throws {
        let found = try await skyBlobs(noise: 2000, configure: { config, _ in
            config.useGPUForMerge = false
            config.horizonDetectionEnabled = false
            config.ignoreLowerPixels = Self.height / 2
        })
        XCTAssertEqual(found, [Self.streak])
    }
}
