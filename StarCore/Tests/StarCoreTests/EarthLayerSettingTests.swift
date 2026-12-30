import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// `Config.allowEarthAlignment` means the same in every clean method: off on a moving camera the
/// ground is the frame itself and nothing is built or warned about; on a fixed camera it has no
/// effect at all.
final class EarthLayerSettingTests: FrameHarnessTestCase {

    private let width = 128
    private let height = 96
    private let horizon = 48
    /// a pixel on the ground, painted by the removal
    private let removed = (x: 64, y: 80)

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [StarWarning] = []
        func append(_ item: StarWarning) { lock.lock(); items.append(item); lock.unlock() }
        var all: [StarWarning] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// The harness with the star aligned image and the merged horizon planted, and no earth image
    /// or homography: whatever wants an earth layer has to build one.
    private func makeFrame(moving: Bool, allow: Bool, method: CleanMethod,
                           named name: String) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: 5, width: width, height: height,
                                            horizonRow: horizon, named: name)
        harness = h
        await h.updateConfig {
            $0.useGPUForMerge = false      // the GPU median merge crashes this machine
            $0.horizonDetectionEnabled = true
            $0.tripodHeadWasMoving = moving
            $0.allowEarthAlignment = allow
            $0.hasStaticReferenceHorizon = false
            $0.cleanMethod = method
        }
        try h.plantImage(FrameHarness.syntheticFrame(width: width, height: height,
                                                     horizonRow: horizon, seed: 99),
                         ofType: .starAligned)
        let mask = FrameHarness.flatMask(width: width, height: height, at: horizon)
        try h.plantImage(mask, ofType: .mergedHorizon)
        try h.plantImage(mask, ofType: .horizon)
        return h
    }

    /// One outlier group on the ground, decided remove.
    private func addGroundOutlier(_ h: FrameHarness) async throws {
        await h.frame.initializeEmptyOutlierGroups()
        let maybeGroups = await h.frame.getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)
        let group = OutlierGroup(
          id: 1, size: 1, brightness: 1000,
          bounds: BoundingBox(min: Coord(x: removed.x, y: removed.y),
                              max: Coord(x: removed.x, y: removed.y)),
          frameIndex: 0, imageWidth: Double(width), imageHeight: Double(height),
          pixels: [1000],
          pixelSet: [SortablePixel(x: removed.x, y: removed.y, value: .sixteenBit(1000))])
        await groups.add(group)
        _ = await group.shouldRemove(.userSelected(true))
    }

    private func pixels(_ image: PixelatedImage, fromRow row: Int = 0) throws -> [UInt16] {
        guard case .sixteenBit(let buffer) = image.imageData else {
            throw "expected 16 bit data"
        }
        return Array(buffer[(row * image.width * image.componentsPerPixel)..<(image.height * image.width * image.componentsPerPixel)])
    }

    private func load(_ h: FrameHarness, _ type: FrameViewMode) async throws -> PixelatedImage {
        let image = try await h.imageAccessor.load(frameIndex: 0, type: type, atSize: .original)
        return try XCTUnwrap(image, "no \(type) image")
    }

    /// Runs the clean method and returns what it wrote.
    private func clean(_ h: FrameHarness, _ method: CleanMethod) async throws -> PixelatedImage {
        switch method {
        case .selective:
            try await addGroundOutlier(h)
            try await h.frame.finishSelective()
            return try await load(h, .selectiveProcessed)
        case .automatic(let useOutliers):
            if useOutliers { await h.frame.initializeEmptyOutlierGroups() }
            try await h.frame.finishAuto(useOutliers: useOutliers)
            return try await load(h, useOutliers ? .autoSelectiveProcessed : .autoProcessed)
        case .dirty:
            try await h.frame.finishDirty()
            return try await load(h, .dirtyProcessed)
        }
    }

    private func warnings(during body: () async throws -> Void) async throws -> [StarWarning] {
        let seen = Collected()
        await UnalignedFrames.shared.reset()
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set { seen.append($0) }
        do {
            try await body()
        } catch {
            await StarWarnings.shared.set(handler: nil)
            await StarWarnings.shared.setMinimumInterval(30)
            throw error
        }
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.setMinimumInterval(30)
        await StarWarnings.shared.reset()
        return seen.all
    }

    // MARK: - a moving camera with the setting off

    func testAMovingCameraWithoutEarthAlignmentUsesTheFramesOwnGroundWithoutWarning() async throws {
        let methods: [CleanMethod] = [.selective, .automatic(true), .automatic(false), .dirty]
        for (index, method) in methods.enumerated() {
            let h = try await makeFrame(moving: true, allow: false, method: method,
                                        named: "earth-off-\(index)")
            let original = try await load(h, .original)
            var output: PixelatedImage? = nil
            var reference: PixelatedImage? = nil
            let seen = try await warnings {
                // what outlier detection subtracts, then the clean itself
                reference = try await h.frame.loadOrCreateAlignedReference().reference
                output = try await self.clean(h, method)
            }
            XCTAssertEqual(seen.map(\.kind), [], "\(method)")
            let ground = try pixels(original, fromRow: horizon)
            XCTAssertEqual(try pixels(try XCTUnwrap(reference), fromRow: horizon), ground,
                           "\(method): the reference's ground")
            let out = try pixels(try XCTUnwrap(output), fromRow: horizon)
            if method == .dirty {
                XCTAssertEqual(out.max(), 0, "the frame minus its own ground")
            } else {
                // the removal blend truncates, so a pixel painted with itself can lose one count
                let worst = zip(out, ground).map { abs(Int($0) - Int($1)) }.max() ?? .max
                XCTAssertLessThanOrEqual(worst, 1, "\(method): the output's ground")
            }
            h.cleanUp()
        }
    }

    // MARK: - a fixed camera

    func testTheSettingHasNoEffectOnAFixedCamera() async throws {
        let methods: [CleanMethod] = [.selective, .automatic(true), .automatic(false), .dirty]
        for (index, method) in methods.enumerated() {
            var results: [[UInt16]] = []
            var references: [[UInt16]] = []
            for allow in [true, false] {
                let h = try await makeFrame(moving: false, allow: allow, method: method,
                                            named: "earth-static-\(index)-\(allow)")
                let reference = try await h.frame.loadOrCreateAlignedReference().reference
                references.append(try pixels(reference))
                results.append(try pixels(try await clean(h, method)))
                let original = try await load(h, .original)
                XCTAssertNotEqual(try pixels(reference, fromRow: horizon),
                                  try pixels(original, fromRow: horizon),
                                  "\(method), \(allow): the ground is the static merge")
                h.cleanUp()
            }
            XCTAssertEqual(references[0], references[1], "\(method): the reference")
            XCTAssertEqual(results[0], results[1], "\(method): the output")
        }
    }
}
