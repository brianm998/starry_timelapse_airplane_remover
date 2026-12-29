import XCTest
import Foundation
@testable import StarCore

/// Frames a partial-range run rebuilt under other settings are remembered in
/// `artifact_inputs_partial.json` and rebuilt by a later run whose settings differ from
/// the ones they were built with.
final class PartialBuildsInvalidationTests: FrameHarnessTestCase {

    private func makeHarness() async throws -> FrameHarness {
        let harness = try await FrameHarness.make(frameCount: 3, named: "partial-builds")
        self.harness = harness
        return harness
    }

    /// Every stage's artifact, on every frame, so that whatever is deleted can be told from
    /// whatever was never there.
    private func plantEveryArtifact(in harness: FrameHarness, only: Set<Int>? = nil) async throws {
        let config = harness.config
        for frame in harness.frames {
            let index = frame.frameIndex
            if let only, !only.contains(index) { continue }
            let image = try await harness.imageSequence.getImage(withName:
                          await harness.imageSequence.filenames[index]).image()

            for type in [FrameViewMode.horizon, .mergedHorizon, .starAligned,
                         .earthAligned, .subtraction, .final]
            {
                try await harness.imageAccessor.save(image,
                                                     frameIndex: index,
                                                     as: type,
                                                     atSize: .original,
                                                     overwrite: true)
            }

            for type in [FrameViewMode.starAligned, .earthAligned] {
                guard let kpb = config.keypointPath(frameIndex: index, ofType: type)
                else { continue }
                // Odd frames carry only the legacy .yaml, even ones the .kpb: invalidation
                // has to delete both forms.
                let path = index % 2 == 0 ? kpb : Config.legacyKeypointPath(forKeypointPath: kpb)
                StarCore.mkdir((path as NSString).deletingLastPathComponent)
                try Data("keypoints".utf8).write(to: URL(fileURLWithPath: path))
            }

            let outlierDir = "\(config.outlierOutputDirname)/\(index)"
            StarCore.mkdir(outlierDir)
            try Data("outliers".utf8).write(
              to: URL(fileURLWithPath:
                        "\(outlierDir)/\(BlobBinarySaver.outlierBinaryFilename)"))
        }
    }

    private func hasOutput(_ harness: FrameHarness, _ index: Int) -> Bool {
        harness.frames.first { $0.frameIndex == index }!.outputFileExistsOnDisk()
    }

    private func hasKeypoints(_ harness: FrameHarness, _ index: Int) -> Bool {
        harness.frames.first { $0.frameIndex == index }!
          .keypointsExistOnDisk(ofType: .starAligned, config: harness.config)
    }

    private func run(_ harness: FrameHarness, partial: Bool, config: Config) async {
        let indices = harness.frames.map(\.frameIndex)
        let range = FrameGraphRange(sequenceIndices: indices,
                                    startIndex: 0,
                                    endIndex: partial ? 0 : nil,
                                    alignmentNeighbours: [:],
                                    horizonMergeNeighbours: [:])
        var byIndex: [Int: FrameAirplaneRemover] = [:]
        for frame in harness.frames { byIndex[frame.frameIndex] = frame }
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: config)
    }

    private func marker(_ harness: FrameHarness) -> PartialBuilds {
        PartialBuilds.load(fromTempOutputPath: harness.config.tempOutputPath)
    }

    private func recordA(_ harness: FrameHarness) throws {
        try ArtifactInputs.current(from: harness.config)
          .save(toTempOutputPath: harness.config.tempOutputPath)
    }

    func testRevertingASettingRebuildsTheFramesAPartialRunBuiltWithIt() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17

        await run(harness, partial: true, config: b)
        XCTAssertFalse(hasOutput(harness, 0))
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertEqual(marker(harness).entries.count, 1)
        try await plantEveryArtifact(in: harness, only: [0])   // the partial run's rebuild

        await run(harness, partial: false, config: harness.config)
        XCTAssertFalse(hasOutput(harness, 0), "built under B, now running under A")
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertTrue(hasOutput(harness, 2))
        XCTAssertTrue(hasKeypoints(harness, 0), "a paint setting does not own keypoints")
    }

    func testAPartialRunWithNoRecordIsRememberedAndComparedExactly() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17

        await run(harness, partial: true, config: b)
        XCTAssertNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath))
        XCTAssertEqual(marker(harness).entries.count, 1)

        // With no record the partial run deleted nothing (frame 0 keeps its keypoints, so
        // its output is not orphaned) and the marker says frame 0 was built under B.
        XCTAssertTrue(hasOutput(harness, 0))

        // A whole run under exactly B rebuilds nothing for frame 0, adopts B and clears
        // the marker.
        await run(harness, partial: false, config: b)
        XCTAssertTrue(hasOutput(harness, 0), "built under B, running under B: nothing stale")
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertTrue(hasKeypoints(harness, 0))
        XCTAssertTrue(marker(harness).entries.isEmpty)
        XCTAssertNotNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath))
    }

    func testAPartialRunWithNoRecordThenAWholeRunUnderOtherSettingsRebuilds() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17

        await run(harness, partial: true, config: b)
        try await plantEveryArtifact(in: harness, only: [0])
        await run(harness, partial: false, config: harness.config)
        XCTAssertFalse(hasOutput(harness, 0))
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertNotNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath))
    }

    func testAWholeRunClearsThePartialBuilds() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17
        await run(harness, partial: true, config: b)
        let path = PartialBuilds.filename(inTempOutputPath: harness.config.tempOutputPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        await run(harness, partial: false, config: b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNotNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath))
    }

    func testAPartialRunUnderTheRecordTakesFramesOutOfTheMarker() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17
        await run(harness, partial: true, config: b)
        XCTAssertEqual(marker(harness).entries.count, 1)
        try await plantEveryArtifact(in: harness, only: [0])

        await run(harness, partial: true, config: harness.config)
        XCTAssertFalse(hasOutput(harness, 0), "built under B, rebuilt under A")
        XCTAssertTrue(marker(harness).entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
          atPath: PartialBuilds.filename(inTempOutputPath: harness.config.tempOutputPath)))
    }

    /// The partial run cannot write the record, so the next full run still sees the override
    /// against it and rebuilds the frame the partial run left out.
    func testAnOverrideOutsideAPartialRunsRangeIsRebuiltByTheNextFullRun() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.pixelReplacementOverrides[2] = .selective

        await run(harness, partial: true, config: b)   // frame 0 only
        XCTAssertTrue(hasOutput(harness, 2), "outside the range, not touched yet")
        XCTAssertTrue(hasOutput(harness, 0), "frame 0's settings did not change")

        await run(harness, partial: false, config: b)
        XCTAssertFalse(hasOutput(harness, 2))
        XCTAssertTrue(hasOutput(harness, 0))
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertTrue(marker(harness).entries.isEmpty)
    }

    /// The other direction: a partial run builds a frame with an override that is then taken
    /// away again, so the record matches and only the marker remembers.
    func testRemovingAnOverrideRebuildsTheFrameAPartialRunBuiltWithIt() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.pixelReplacementOverrides[0] = .selective

        await run(harness, partial: true, config: b)
        XCTAssertFalse(hasOutput(harness, 0))
        XCTAssertEqual(marker(harness).entries.count, 1)
        try await plantEveryArtifact(in: harness, only: [0])   // the partial run's rebuild

        await run(harness, partial: false, config: harness.config)
        XCTAssertFalse(hasOutput(harness, 0), "built with the override, now without it")
        XCTAssertTrue(hasOutput(harness, 1))
        XCTAssertTrue(hasOutput(harness, 2))
    }

    func testKeepingOldOutputLeavesTheMarkerAlone() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        try recordA(harness)
        var b = harness.config
        b.outlierGroupPaintBorderPixels += 17
        b.reprocessOnSettingsChange = false

        await run(harness, partial: true, config: b)
        XCTAssertTrue(hasOutput(harness, 0))
        XCTAssertTrue(marker(harness).entries.isEmpty)
    }
}
