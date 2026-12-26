import XCTest
import Foundation
@testable import StarCore

/// The static camera's earth merge reads the merged horizon mask and must not write it back:
/// a static sequence shares one hard-linked file between all its frames.
final class StaticEarthMergeMaskTests: FrameHarnessTestCase {

    private struct FileState: Equatable {
        let identity: Int
        let links: Int
        let modified: Date
        let contents: Data
    }

    private func state(_ path: String) throws -> FileState {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return FileState(
          identity: try XCTUnwrap(attributes[.systemFileNumber] as? Int),
          links: try XCTUnwrap(attributes[.referenceCount] as? Int),
          modified: try XCTUnwrap(attributes[.modificationDate] as? Date),
          contents: try Data(contentsOf: URL(fileURLWithPath: path)))
    }

    func testTheStaticEarthMergeLeavesTheSharedMergedMaskAlone() async throws {
        let h = try await FrameHarness.make(frameCount: 5, width: 128, height: 96,
                                            named: "staticearthmask")
        harness = h
        await h.updateConfig {
            $0.useGPUForMerge = false
            $0.horizonDetectionEnabled = true
            $0.tripodHeadWasMoving = false
            $0.useTemporalStaticHorizon = true
            $0.hasStaticReferenceHorizon = false
        }
        _ = try await h.frames[0].horizonProcessor.createMergedHorizonMask()

        let paths = try h.frames.map {
            try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: $0.frameIndex,
                                                       ofType: .mergedHorizon,
                                                       atSize: .original))
        }
        let before = try paths.map(state)
        // false where the file system has no hard links, and each frame has a copy instead
        let linked = before[0].links == paths.count

        for index in [1, 2] {
            let result = try await h.frames[index].alignmentProcessor.loadOrCreateEarthAlignedImage()
            // only a real merge hands the mask back; the fallback to the original has none
            XCTAssertNotNil(result.warpedHorizon, "frame \(index)")
        }

        let after = try paths.map(state)
        XCTAssertEqual(after, before)
        if linked {
            XCTAssertEqual(Set(after.map(\.identity)).count, 1)
        }
    }
}
