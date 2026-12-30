import XCTest
@testable import StarCppBridge

/// The CPU star merge with a ground mask: a neighbour's ground warped into the base frame's
/// sky is "no data", as the pixels the warp missed are.
///
/// The scene is a flat sky over a bright ridge.  Six neighbours are warped up, so their ridge
/// lands in the base frame's sky, and two down, which leaves ground the majority in the band
/// just above the horizon for a merge that does not know where it is.
final class WarpedGroundMergeTests: XCTestCase {

    private let width = 80
    private let height = 120
    private let horizon = 80
    private let sky: UInt16 = 2000
    private let ground: UInt16 = 40000

    /// How far each neighbour's warp lifts it.
    private let lifts = [12, 18, 25, 33, 12, 18, -12, -18]

    private func mat16(_ value: (Int, Int) -> UInt16) -> MatWrapper {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width { data[y * width + x] = value(x, y) }
        }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                          bytesPerRow: width * 2,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func mask(skyAbove row: Int) -> MatWrapper {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width { data[y * width + x] = y < row ? 255 : 0 }
        }
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                          bytesPerRow: width,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func merge(groundMask: MatWrapper?, streaming: Bool) throws -> [UInt16] {
        let frame = mat16 { _, y in y < self.horizon ? self.sky : self.ground }
        var frames: [String: MatWrapper] = [:]
        var homography: [Int: MatWrapper] = [:]
        var neighbors: [AlignmentNeighborInfo] = []
        for (i, lift) in lifts.enumerated() {
            let offset = i + 1
            frames["n\(offset)"] = frame
            homography[offset] = try XCTUnwrap(
              MatWrapper(homographyValues: [1, 0, 0, 0, 1, Double(-lift), 0, 0, 1]))
            neighbors.append(AlignmentNeighborInfo(filename: "n\(offset)", maskFilename: nil,
                                                   keypoints: nil, frameIndex: Int32(10 + offset)))
        }
        ImageCache.setLoader { frames[$0] }
        defer { ImageCache.setLoader { MatWrapper.load(fromFilename: $0) } }

        let result = try XCTUnwrap(
          ImageAligner.alignAndMedianMerge(
            baseImage: frame, baseFrameIndex: 10, neighbors: neighbors, homography: homography,
            outlierThreshold: 1.2, includeAll: false,
            scratchDir: NSTemporaryDirectory(),
            streamingThresholdBytes: streaming ? 1 : 0, loadConcurrency: 1,
            useGPU: false, groundMask: groundMask))
        XCTAssertEqual(result.warpCount, lifts.count)
        let pointer = try XCTUnwrap(mat_wrapper_data_ptr(result.merged.ref))
        return pointer.withMemoryRebound(to: UInt16.self, capacity: width * height) {
            Array(UnsafeBufferPointer(start: $0, count: width * height))
        }
    }

    func testABrightRidgeWarpedIntoTheSkyLeavesTheBandAtSkyLevel() throws {
        for streaming in [false, true] {
            let without = try merge(groundMask: nil, streaming: streaming)
            XCTAssertEqual(without[(horizon - 5) * width + 40], ground,
                           "the scene must be one where warped ground bleeds in")

            let merged = try merge(groundMask: mask(skyAbove: horizon), streaming: streaming)
            for y in 0..<horizon {
                for x in 0..<width {
                    XCTAssertEqual(merged[y * width + x], sky,
                                   "at \(x),\(y), streaming \(streaming)")
                }
            }
        }
    }

    func testWithNoMaskOrNoGroundTheMergeIsUnchangedAndSoIsEverythingBelowTheHorizon() throws {
        for streaming in [false, true] {
            let none = try merge(groundMask: nil, streaming: streaming)
            XCTAssertEqual(try merge(groundMask: mask(skyAbove: height), streaming: streaming), none)

            let masked = try merge(groundMask: mask(skyAbove: horizon), streaming: streaming)
            XCTAssertEqual(Array(masked[(horizon * width)...]), Array(none[(horizon * width)...]))
        }
    }
}
