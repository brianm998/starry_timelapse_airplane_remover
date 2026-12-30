import XCTest
import Foundation
@testable import StarCore

/// The saved aligned reference (`AlignedReferenceStore`): an outlier method finishes a frame
/// from the blend made when the frame was subtracted, with the same pixels as blending the
/// aligned images again.
final class AlignedReferenceTests: FrameHarnessTestCase {

    private func make(horizon: Bool, cleanMethod: CleanMethod) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: 1, named: "aligned-reference")
        harness = h
        await h.updateConfig {
            $0.cleanMethod = cleanMethod
            $0.horizonDetectionEnabled = horizon
            $0.tripodHeadWasMoving = true
        }
        try h.plantImage(FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48, seed: 1),
                         ofType: .starAligned)
        try h.plantImage(FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48, seed: 2),
                         ofType: .earthAligned)
        try h.plantImage(FrameHarness.flatMask(width: 128, height: 96, at: 48), ofType: .mergedHorizon)
        return h
    }

    private func pixels(_ image: PixelatedImage?) throws -> [UInt16] {
        guard case .sixteenBit(let buffer) = try XCTUnwrap(image).imageData else {
            throw "not a 16 bit image"
        }
        return Array(buffer)
    }

    /// Once subtracted, the aligned images are not read again, and the automatic image made
    /// from the saved reference is the one the two aligned images blend to.
    func testAFinishReadsTheReferenceTheSubtractionSaved() async throws {
        let h = try await make(horizon: true, cleanMethod: .automatic(true))
        let composite = try await h.frame.createAutoProcessedImage()
        let blended = try pixels(composite)

        let reference = try await h.frame.loadOrCreateAlignedReference().reference
        XCTAssertEqual(try pixels(reference), blended)
        XCTAssertTrue(AlignedReferenceStore.exists(frameIndex: 0, config: h.config))

        // gone without the accessor, which would take the reference with them
        for type in [FrameViewMode.starAligned, .earthAligned] {
            try FileManager.default.removeItem(
              atPath: try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: 0, ofType: type,
                                                                 atSize: .original)))
        }
        await h.frame.initializeEmptyOutlierGroups()
        try await h.frame.finishAuto(useOutliers: true)

        let output = try await h.imageAccessor.load(frameIndex: 0, type: .autoSelectiveProcessed,
                                                    atSize: .original)
        XCTAssertEqual(try pixels(output), blended)
    }

    /// A horizon mask that changes leaves the reference blended across the old one unread.
    func testAChangedHorizonMaskFindsNoReference() async throws {
        let h = try await make(horizon: true, cleanMethod: .selective)
        let old = HorizonMask(FrameHarness.flatMask(width: 128, height: 96, at: 48))
        let new = HorizonMask(FrameHarness.flatMask(width: 128, height: 96, at: 60))
        XCTAssertNotEqual(AlignedReferenceStore.path(frameIndex: 0, horizonMask: old, config: h.config),
                          AlignedReferenceStore.path(frameIndex: 0, horizonMask: new, config: h.config))
    }

    func testDeletingAnAlignedImageDeletesTheReference() async throws {
        let h = try await make(horizon: false, cleanMethod: .selective)
        _ = try await h.frame.loadOrCreateAlignedReference()
        XCTAssertTrue(AlignedReferenceStore.exists(frameIndex: 0, config: h.config))

        h.imageAccessor.deleteImages(frameIndex: 0, ofTypes: [.starAligned], atSizes: [.original])

        XCTAssertFalse(AlignedReferenceStore.exists(frameIndex: 0, config: h.config))
    }

    /// The default clean method keeps none.
    func testNoReferenceIsSavedWithoutOutliers() async throws {
        let h = try await make(horizon: false, cleanMethod: .automatic(false))
        _ = try await h.frame.loadOrCreateAlignedReference()
        XCTAssertFalse(AlignedReferenceStore.exists(frameIndex: 0, config: h.config))
    }
}
