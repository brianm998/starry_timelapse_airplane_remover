import XCTest
import Foundation
@testable import StarCore

/// A processed image that cannot be written fails the frame instead of completing it.
final class FrameOutputWriteFailureTests: FrameHarnessTestCase {

    override func setUp() async throws {
        try await super.setUp()
        await OutputWriteFailures.shared.reset()
    }

    override func tearDown() async throws {
        await OutputWriteFailures.shared.reset()
        try await super.tearDown()
    }

    /// Replace the folder a type is written into by a regular file.
    private func breakFolder(_ h: FrameHarness, for type: FrameViewMode) throws {
        let dir = try XCTUnwrap(h.config.dirForImage(ofType: type, atSize: .original))
        try? FileManager.default.removeItem(atPath: dir)
        XCTAssertTrue(FileManager.default.createFile(atPath: dir, contents: Data([0])))
    }

    func testAutoSelectiveWriteFailureFailsTheFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "write-fail-auto")
        harness = h
        await h.updateConfig { $0.cleanMethod = .automatic(true) }
        try h.plantImage(FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48),
                         ofType: .autoProcessed)
        try breakFolder(h, for: .autoSelectiveProcessed)
        await h.frame.initializeEmptyOutlierGroups()

        do {
            try await h.frame.finishAuto(useOutliers: true)
            XCTFail("finishAuto should throw")
        } catch {}
        let state = await h.frame.processingState()
        XCTAssertNotEqual(state, .complete)
        XCTAssertFalse(h.imageAccessor.imageExists(frameIndex: 0, ofType: .final, atSize: .original))
        let isEmpty = await OutputWriteFailures.shared.isEmpty()
        XCTAssertFalse(isEmpty)
    }

    func testSelectiveWriteFailureFailsTheFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "write-fail-selective")
        harness = h
        await h.updateConfig {
            $0.cleanMethod = .selective
            $0.horizonDetectionEnabled = false
        }
        try h.plantImage(FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48),
                         ofType: .starAligned)
        try breakFolder(h, for: .selectiveProcessed)
        await h.frame.initializeEmptyOutlierGroups()

        do {
            try await h.frame.finishSelective()
            XCTFail("finishSelective should throw")
        } catch {}
        let state = await h.frame.processingState()
        XCTAssertNotEqual(state, .complete)
        let isEmpty = await OutputWriteFailures.shared.isEmpty()
        XCTAssertFalse(isEmpty)
    }

    func testAMissingOriginalFailsAutoSelective() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "write-fail-original")
        harness = h
        await h.updateConfig { $0.cleanMethod = .automatic(true) }
        try h.plantImage(FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48),
                         ofType: .autoProcessed)
        for f in try FileManager.default.contentsOfDirectory(atPath: h.sequenceDir.path) {
            try FileManager.default.removeItem(atPath: h.sequenceDir.appendingPathComponent(f).path)
        }
        await h.frame.initializeEmptyOutlierGroups()
        do {
            try await h.frame.finishAuto(useOutliers: true)
            XCTFail("finishAuto should throw")
        } catch {}
    }
}
