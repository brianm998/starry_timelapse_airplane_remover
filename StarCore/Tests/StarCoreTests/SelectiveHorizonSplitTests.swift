import XCTest
import StarCppBridge
@testable import StarCore

/// Selective removal paints each removed pixel from one replacement layer: the star-aligned image
/// above the star-aligned horizon, the earth-aligned image below it, blended across
/// `horizonFeatherPixels` — the same split the automatic composite and the detection reference use.
/// It used to switch hard on a mask raised by a hardcoded 60 px, so every removal within 60 px of
/// the skyline came from the earth layer.
final class SelectiveHorizonSplitTests: FrameHarnessTestCase {

    private let width = 128
    private let height = 200
    private let boundary = 120

    private func uniform(_ value: UInt16, width: Int? = nil, height: Int? = nil) -> PixelatedImage {
        let w = width ?? self.width
        let h = height ?? self.height
        var pixels = [UInt16](repeating: value, count: w * h * 3)
        return pixels.withUnsafeMutableBytes { ptr in
            PixelatedImage(mat: MatWrapper(
              width: w, height: h,
              cvType: 18, // CV_16UC3
              bytesPerRow: w * 6,
              data: ptr.baseAddress!,
              takeOwnership: false
            ).clone()!)!
        }
    }

    private func value(_ image: PixelatedImage, _ x: Int, _ y: Int) -> UInt16 {
        guard case .sixteenBit(let buffer) = image.imageData else {
            XCTFail("expected 16 bit data")
            return 0
        }
        return buffer[(y * image.width + x) * 3]
    }

    private func flatMask(at y: Int, width: Int? = nil, height: Int? = nil) throws -> PixelatedImage {
        let w = width ?? self.width
        return try XCTUnwrap(
          PixelatedImage.fromHorizonColumnY(
            width: w, height: height ?? self.height,
            columnY: [Int?](repeating: y, count: w)))
    }

    func testARemovalAboveTheFeatherTakesTheSkyLayer() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "split-sky")
        harness = h
        let layer = try await h.frame.removalReplacementLayer(
          starAligned: uniform(20000), earthAligned: uniform(30000),
          horizon: try flatMask(at: boundary))
        // 30 px above the horizon: past the 24 px feather, inside the old 60 px raise
        XCTAssertEqual(value(layer, 30, boundary - 30), 20000)
    }

    func testTheReplacementRampsAcrossTheFeather() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "split-ramp")
        harness = h
        let layer = try await h.frame.removalReplacementLayer(
          starAligned: uniform(20000), earthAligned: uniform(30000),
          horizon: try flatMask(at: boundary))
        let feather = FrameAirplaneRemover.horizonFeatherPixels
        var previous = Int(value(layer, 30, boundary))
        for y in stride(from: boundary - 1, through: boundary - feather + 1, by: -1) {
            let v = Int(value(layer, 30, y))
            XCTAssertGreaterThan(v, 20000, "row \(y) is still part way to the earth value")
            XCTAssertLessThan(v, 30000, "row \(y) is already part way to the star value")
            XCTAssertLessThanOrEqual(v, previous, "row \(y): non-increasing toward the sky")
            previous = v
        }
        XCTAssertEqual(value(layer, 30, boundary + 10), 30000)
    }

    func testTheSplitFollowsTheStarAlignedMask() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "split-star-mask")
        harness = h
        // a neighbour whose warp lifts ground 40 px, so the star-aligned sky ends 40 px higher
        let shift = 40.0
        let warp = AlignmentWarpInfoCodable(
          homography: [1, 0, 0, 0, 1, -shift, 0, 0, 1],
          deviation: 0, alignmentState: .homographySuccess, frameIndex: 1)
        let manager = h.configManager
        let database = await MainActor.run { manager.homographyDatabase }
        try await database.write(
          frameIndex: 0, type: .star,
          results: HomographyResultsCodable(for: 0, with: [warp]))
        await h.frame.alignmentProcessor.clearHomographyCache()

        let base = try flatMask(at: boundary)
        let skyMask = await h.frame.alignmentProcessor.starAlignedHorizonMask(from: base)
        let skyBoundary = try XCTUnwrap(HorizonScoring.extractHorizonYPerColumn(from: skyMask)[30])
        XCTAssertLessThan(skyBoundary, boundary, "the star-aligned mask must have lost sky")

        let layer = try await h.frame.removalReplacementLayer(
          starAligned: uniform(20000), earthAligned: uniform(30000), horizon: base)
        // below the star-aligned boundary it is the earth value, even where the base mask says sky
        XCTAssertEqual(value(layer, 30, skyBoundary + 2), 30000)
        XCTAssertEqual(value(layer, 30, (skyBoundary + boundary) / 2), 30000)
        // well above the ramp it is the star value
        XCTAssertEqual(value(layer, 30, skyBoundary - FrameAirplaneRemover.horizonFeatherPixels - 5),
                       20000)
    }

    func testRemoveAirplanesPaintsAGroupAboveTheFeatherFromTheStarLayer() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "split-e2e")
        harness = h
        await h.frame.initializeEmptyOutlierGroups()
        let maybeGroups = await h.frame.getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)

        let gx = 64, gy = boundary - 30
        let pixelSet: Set<SortablePixel> = [SortablePixel(x: gx, y: gy, value: .sixteenBit(1000))]
        let group = OutlierGroup(
          id: 1, size: 1, brightness: 1000,
          bounds: BoundingBox(min: Coord(x: gx, y: gy), max: Coord(x: gx, y: gy)),
          frameIndex: 0, imageWidth: Double(width), imageHeight: Double(height),
          pixels: [1000], pixelSet: pixelSet)
        await groups.add(group)
        _ = await group.shouldRemove(.userSelected(true))

        let image = uniform(5000)
        guard case .sixteenBit(let original) = image.imageData else {
            return XCTFail("expected 16 bit data")
        }
        var data = ImageBuffer<UInt16>(
          pointer: original, width: image.width, height: image.height,
          components: image.componentsPerPixel)
        let mask = try XCTUnwrap(HorizonMask(try flatMask(at: boundary)))
        try await h.frame.removeAirplanes(
          image: image, toData: &data,
          starAlignedImage: uniform(20000), earthAlignedImage: uniform(30000),
          horizonMask: mask)

        let offset = (gy * image.bytesPerRow / 2) + (gx * image.bytesPerPixel / 2)
        XCTAssertEqual(data[offset], 20000, "painted from the star layer, not the earth layer")
    }
}
