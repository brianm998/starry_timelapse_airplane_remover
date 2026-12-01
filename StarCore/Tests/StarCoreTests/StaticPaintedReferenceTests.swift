import XCTest
import Foundation
@testable import StarCore

/// A stationary sequence with a painted reference horizon never detects or merges a horizon,
/// and the merge's own result never lands in the user's `reference.tiff`.
final class StaticPaintedReferenceTests: FrameHarnessTestCase {

    private func makeHarness(temporal: Bool = true) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: 5, width: 128, height: 96,
                                            named: "paintedstatic")
        harness = h
        await h.updateConfig {
            $0.useGPUForMerge = false
            $0.horizonDetectionEnabled = true
            $0.tripodHeadWasMoving = false
            $0.useTemporalStaticHorizon = temporal
            $0.hasStaticReferenceHorizon = false
        }
        return h
    }

    /// Paint a line well above the frames' own horizon, as the painter saves it.
    private func paint(_ h: FrameHarness) async throws {
        try await h.frames[0].horizonProcessor.saveHorizonReferenceMask(
          paintedYPerColumn: [Int?](repeating: 20, count: 128),
          viewWidth: 128, viewHeight: 96)
    }

    private func path(_ h: FrameHarness, _ name: String) throws -> String {
        let (directory, _) = try XCTUnwrap(h.horizonReferenceDirectory())
        return directory.appendingPathComponent(name).path
    }

    private func bytes(_ path: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: path))
    }

    private func medianRow(_ mask: HorizonMask) -> Int {
        let rows = CombinedHorizonDetector.extractHorizonY(from: mask.image)
          .compactMap { $0 }.sorted()
        return rows.isEmpty ? -1 : rows[rows.count / 2]
    }

    /// The horizon operations a build of the whole sequence queues, without running any.
    ///
    /// `resumingPause: false`, because a build otherwise resumes the queue on entry: the
    /// operations would run, and any that finished before being counted would be missed.
    private func horizonOps(_ h: FrameHarness) async -> (detection: Int, merge: Int) {
        let builder = FrameGraphBuilder()
        await builder.set(configManager: h.configManager)
        builder.pause()
        await builder.build(frames: h.frames, closure: { _ in }, errorClosure: { _ in },
                            resumingPause: false)
        XCTAssertTrue(builder.isPaused, "nothing ran while the graph was counted")
        let ops = await builder.queue.operations
        XCTAssertFalse(ops.isEmpty, "the graph was queued")
        let counts = (ops.filter { $0 is HorizonDetectionOp }.count,
                      ops.filter { $0 is HorizonMergeOp }.count)
        let drained = await builder.cancelAllOperationsAndWait()
        XCTAssertTrue(drained)
        return counts
    }

    // MARK: - the graph

    func testAPaintedReferenceWithoutTheFlagBuildsNoHorizonWork() async throws {
        for temporal in [true, false] {
            let h = try await makeHarness(temporal: temporal)
            try await paint(h)

            let ops = await horizonOps(h)

            XCTAssertEqual(ops.detection, 0, "temporal \(temporal)")
            XCTAssertEqual(ops.merge, 0, "temporal \(temporal)")
            let config = await h.configManager.config()
            XCTAssertTrue(config.hasStaticReferenceHorizon, "the flag is repaired")
            h.cleanUp()
        }
    }

    func testWithoutAPaintingTheMergeIsStillBuilt() async throws {
        let h = try await makeHarness()

        let ops = await horizonOps(h)

        XCTAssertEqual(ops.merge, 1)
        let config = await h.configManager.config()
        XCTAssertFalse(config.hasStaticReferenceHorizon)
    }

    func testTheStepRowsLeaveOutTheHorizonForAPaintingOnDisk() async throws {
        let h = try await makeHarness()
        let before = ProcessingSteps.types(for: await h.configManager.config())
        XCTAssertTrue(before.contains(.mergedHorizon))

        try await paint(h)

        let after = ProcessingSteps.types(for: await h.configManager.config())
        XCTAssertFalse(after.contains(.horizon))
        XCTAssertFalse(after.contains(.mergedHorizon))
    }

    func testAMergesOwnReferenceFromAnOlderVersionIsNotAPainting() async throws {
        let h = try await makeHarness()
        try h.plantReferenceMask(FrameHarness.flatMask(width: 128, height: 96, at: 50),
                                 perFrame: false)
        try HorizonTunedParameters().save(
          toDirectory: try XCTUnwrap(h.horizonReferenceDirectory()).directory)

        let config = await h.configManager.config()

        XCTAssertFalse(StaticReferenceHorizon.paintedExistsOnDisk(config: config))
    }

    // MARK: - the merge

    func testTheStaticMergeLeavesAPaintedReferenceAlone() async throws {
        for flag in [false, true] {
            let h = try await makeHarness()
            try await paint(h)
            await h.updateConfig { $0.hasStaticReferenceHorizon = flag }
            let reference = try path(h, StaticReferenceHorizon.paintedName)
            let painted = try bytes(reference)

            let result = try await h.frames[2].horizonProcessor.createMergedHorizonMask()

            XCTAssertEqual(try bytes(reference), painted, "flag \(flag)")
            XCTAssertEqual(medianRow(try XCTUnwrap(result)), 20, accuracy: 1)
            XCTAssertFalse(FileManager.default.fileExists(
                             atPath: try path(h, StaticReferenceHorizon.computedName)))
            h.cleanUp()
        }
    }

    func testAComputedMedianIsReusedWithoutASecondMerge() async throws {
        let h = try await makeHarness()
        _ = try await h.frames[0].horizonProcessor.createMergedHorizonMask()
        let computed = try path(h, StaticReferenceHorizon.computedName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: computed))
        XCTAssertFalse(FileManager.default.fileExists(
                         atPath: try path(h, StaticReferenceHorizon.paintedName)))

        // Told apart from anything a merge would find, and the merged files taken away.
        XCTAssertTrue(FrameHarness.flatMask(width: 128, height: 96, at: 30)
                        .writeTIFFEncoding(toFilename: computed))
        for frame in h.frames {
            h.imageAccessor.deleteImages(frameIndex: frame.frameIndex,
                                         ofTypes: [.mergedHorizon], atSizes: [.original])
        }

        let reused = try await h.frames[3].horizonProcessor.loadOrCreateMergedHorizonMask()

        XCTAssertEqual(medianRow(try XCTUnwrap(reused)), 30, accuracy: 1)
        for frame in h.frames {
            XCTAssertFalse(frame.mergedHorizonMaskExistsOnDisk(), "no second merge")
        }
    }

    func testAPaintingSupersedesTheComputedMedian() async throws {
        let h = try await makeHarness()
        _ = try await h.frames[0].horizonProcessor.createMergedHorizonMask()
        try await paint(h)

        let loaded = try await h.frames[3].horizonProcessor.loadOrCreateMergedHorizonMask()

        XCTAssertEqual(medianRow(try XCTUnwrap(loaded)), 20, accuracy: 1)
    }

    func testInvalidationDropsTheComputedMedianAndKeepsThePainting() async throws {
        let h = try await makeHarness()
        _ = try await h.frames[0].horizonProcessor.createMergedHorizonMask()
        try await paint(h)

        let removed = await FrameGraphBuilder.removeAutomaticStaticReference(
          config: await h.configManager.config())

        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(
                         atPath: try path(h, StaticReferenceHorizon.computedName)))
        XCTAssertTrue(FileManager.default.fileExists(
                        atPath: try path(h, StaticReferenceHorizon.paintedName)))
    }
}
