import XCTest
import Foundation
@testable import StarCore

/// `ArtifactInputs` decides *which* stages a settings change made stale;
/// `FrameGraphBuilder.invalidateStaleArtifacts` is what acts on that, and the two halves
/// can disagree silently.  A stage that records a setting and deletes nothing when it moves
/// leaves the setting doing nothing on an already-processed sequence — the original bug,
/// one level further down.  A stage that deletes more than it owns throws away the
/// expensive half of a run for a setting that could not have affected it.
///
/// So these plant real artifacts on real frames and check what survives.  Files, not
/// reasoning: everything here is a `stat`, and what the pipeline reuses is exactly what a
/// `stat` finds.
final class ArtifactInvalidationTests: FrameHarnessTestCase {

    private func makeHarness() async throws -> FrameHarness {
        let harness = try await FrameHarness.make(frameCount: 3, named: "invalidation")
        self.harness = harness
        return harness
    }

    /// Every stage's artifact, on every frame, so that whatever is deleted can be told from
    /// whatever was never there.
    private func plantEveryArtifact(in harness: FrameHarness) async throws {
        let config = harness.config
        for frame in harness.frames {
            let index = frame.frameIndex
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

    /// What is still on disk, per stage, over the whole harness.
    private func present(in harness: FrameHarness) -> [ArtifactStage: Int] {
        let config = harness.config
        var out: [ArtifactStage: Int] = [:]
        for frame in harness.frames {
            if frame.horizonMaskExistsOnDisk() { out[.horizon, default: 0] += 1 }
            if frame.mergedHorizonMaskExistsOnDisk() { out[.mergedHorizon, default: 0] += 1 }
            if frame.keypointsExistOnDisk(ofType: .starAligned, config: config) {
                out[.keypoints, default: 0] += 1
            }
            if harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                 ofType: .starAligned,
                                                 atSize: .original)
            {
                out[.alignment, default: 0] += 1
            }
            if frame.outliersExistOnDisk(config: config) { out[.outliers, default: 0] += 1 }
            if frame.outputFileExistsOnDisk() { out[.output, default: 0] += 1 }
        }
        return out
    }

    private func wholeSequence(_ harness: FrameHarness) -> (FrameGraphRange, [Int: FrameAirplaneRemover]) {
        let indices = harness.frames.map(\.frameIndex)
        let range = FrameGraphRange(sequenceIndices: indices,
                                    startIndex: 0,
                                    endIndex: nil,
                                    alignmentNeighbours: [:],
                                    horizonMergeNeighbours: [:])
        var byIndex: [Int: FrameAirplaneRemover] = [:]
        for frame in harness.frames { byIndex[frame.frameIndex] = frame }
        return (range, byIndex)
    }

    /// Record `stored` as what the artifacts were built with, then run the invalidation
    /// under `now`.  What the pipeline does at the start of every run.
    private func invalidate(
      _ harness: FrameHarness,
      builtWith stored: Config,
      nowUsing now: Config
    ) async throws {
        try ArtifactInputs.current(from: stored)
          .save(toTempOutputPath: stored.tempOutputPath)

        let (range, byIndex) = wholeSequence(harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames,
          range: range,
          framesByIndex: byIndex,
          config: now
        )
    }

    // MARK: - the input files themselves

    private func saveRecord(_ harness: FrameHarness, inputFrames: [InputFrame]) async throws {
        try ArtifactInputs.current(from: harness.config, inputFrames: inputFrames)
          .save(toTempOutputPath: harness.config.tempOutputPath)
        let (range, byIndex) = wholeSequence(harness)
        let now = await harness.configManager.config()
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: now)
    }

    func testARemovedInputFrameRebuildsFromKeypointsDown() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        var stored = await InputFrames.read(harness.imageSequence)
        stored.insert(InputFrame(name: "deleted-since.jpg", size: 1, mtime: 1), at: 1)
        try await saveRecord(harness, inputFrames: stored)
        let left = present(in: harness)
        XCTAssertNil(left[.keypoints])
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.horizon], 3)
        XCTAssertEqual(left[.mergedHorizon], 3)
    }

    func testAChangedInputFrameRebuildsEverything() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        var stored = await InputFrames.read(harness.imageSequence)
        let first = stored[0]
        stored[0] = InputFrame(name: first.name, size: (first.size ?? 0) + 1, mtime: first.mtime)
        try await saveRecord(harness, inputFrames: stored)
        let left = present(in: harness)
        XCTAssertNil(left[.horizon])
        XCTAssertNil(left[.mergedHorizon])
        XCTAssertNil(left[.keypoints])
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.output])
    }

    /// The preview and thumbnail of a re-exported input frame are of the old picture.  Those of the others are kept,
    /// and so are all of them when the stored output is: they are only copies of the input.
    func testAChangedInputFrameLosesItsOriginalPreviewAndThumbnail() async throws {
        let harness = try await makeHarness()
        var paths: [[String]] = []
        for frame in harness.frames {
            let ofFrame = try [ImageDisplaySize.preview, .thumbnail].map { size in
                try XCTUnwrap(harness.imageAccessor.nameForImage(frameIndex: frame.frameIndex,
                                                                 ofType: .original, atSize: size))
            }
            for path in ofFrame {
                StarCore.mkdir((path as NSString).deletingLastPathComponent)
                try Data("picture".utf8).write(to: URL(fileURLWithPath: path))
            }
            paths.append(ofFrame)
        }
        var stored = await InputFrames.read(harness.imageSequence)
        stored[1] = InputFrame(name: stored[1].name, size: (stored[1].size ?? 0) + 1, mtime: stored[1].mtime)
        try await saveRecord(harness, inputFrames: stored)

        for (index, ofFrame) in paths.enumerated() {
            for path in ofFrame {
                XCTAssertEqual(FileManager.default.fileExists(atPath: path), index != 1, path)
            }
        }
    }

    func testAppendedInputFramesInvalidateNothing() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        let stored = Array(await InputFrames.read(harness.imageSequence).prefix(2))
        try await saveRecord(harness, inputFrames: stored)
        let left = present(in: harness)
        XCTAssertEqual(left[.horizon], 3)
        XCTAssertEqual(left[.keypoints], 3)
        XCTAssertEqual(left[.alignment], 3)
        XCTAssertEqual(left[.output], 3)
    }

    // MARK: - each stage takes only what it owns

    /// A setting read while the finished frame is painted, and nowhere earlier.  The
    /// alignment is the expensive half of a run and has to survive it.
    func testAPaintSettingRedoesTheMergeAndKeepsEverythingThatFedIt() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        XCTAssertEqual(present(in: harness)[.output], 3, "the harness planted nothing")

        var changed = harness.config
        changed.outlierGroupPaintBorderPixels += 17

        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.output], "the output is painted with this and must be redone")
        XCTAssertEqual(left[.alignment], 3, "nothing upstream of the paint can have changed")
        XCTAssertEqual(left[.outliers], 3)
        XCTAssertEqual(left[.keypoints], 3)
        XCTAssertEqual(left[.horizon], 3)
        XCTAssertEqual(left[.mergedHorizon], 3)
    }

    func testAChangedSourceFrameFormatRebuildsTheSequence() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        var changed = harness.config
        changed.fileExtension = changed.fileExtension == "jpg" ? "tiff" : "jpg"
        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)
        let left = present(in: harness)
        XCTAssertNil(left[.horizon])
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.output])
    }

    func testARecordWithoutSourceFrameFormatIsNotAChange() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        let current = ArtifactInputs.current(from: harness.config)
        var stages = current.stages
        for (stage, var inputs) in stages {
            inputs.removeValue(forKey: "sourceFrameFormat")
            stages[stage] = inputs
        }
        try ArtifactInputs(version: current.version, stages: stages).save(toTempOutputPath: harness.config.tempOutputPath)
        let (range, byIndex) = wholeSequence(harness)
        let now = await harness.configManager.config()
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: now)
        XCTAssertEqual(present(in: harness)[.horizon], 3)
        XCTAssertEqual(present(in: harness)[.alignment], 3)
    }

    /// A record from before the intermediates were lossless TIFF has no
    /// `intermediateFormatVersion`.  That reads as a change in every stage that owns them, so a
    /// sequence with JPEG caches is rebuilt once rather than mixing old and new files.
    func testAnOlderIntermediateFormatRebuildsTheSequenceOnce() async throws {
        let harness = try await makeHarness()
        var older = harness.config
        older.cleanMethod = .selective
        await harness.updateConfig { $0.cleanMethod = .selective }
        try await plantEveryArtifact(in: harness)

        // the record an older star wrote: the same inputs without the format key
        var record = ArtifactInputs.current(from: older)
        var stages = record.stages
        for (stage, var inputs) in stages {
            inputs.removeValue(forKey: "intermediateFormatVersion")
            stages[stage] = inputs
        }
        record = ArtifactInputs(version: record.version, stages: stages)
        XCTAssertNotEqual(record, ArtifactInputs.current(from: older))
        try record.save(toTempOutputPath: older.tempOutputPath)

        let (range, byIndex) = wholeSequence(harness)
        let now = await harness.configManager.config()
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: now)

        let left = present(in: harness)
        XCTAssertNil(left[.horizon])
        XCTAssertNil(left[.mergedHorizon])
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])

        // rebuilt once: the record is now current, and the next run deletes nothing
        try await plantEveryArtifact(in: harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: now)
        XCTAssertEqual(present(in: harness)[.alignment], 3)
        XCTAssertEqual(present(in: harness)[.outliers], 3)
    }

    /// The saved aligned reference is blended from the aligned merges, so it goes with the
    /// homographies and the merge settings, and stays through a setting read after them.
    func testTheSavedAlignedReferenceGoesStaleWithTheAlignment() async throws {
        let harness = try await makeHarness()
        await harness.updateConfig {
            $0.cleanMethod = .selective
            $0.tripodHeadWasMoving = true
        }
        var before = harness.config
        before.cleanMethod = .selective
        before.tripodHeadWasMoving = true

        var alignment = before
        alignment.numberAlignedNeighborFrames += 2
        var mergeOnly = before
        mergeOnly.pixelThreshold += 0.5
        var outliersOnly = before
        outliersOnly.ignoreLowerPixels = 250

        for (changed, survives) in [(alignment, false), (mergeOnly, false), (outliersOnly, true)] {
            try await plantEveryArtifact(in: harness)
            let mask = HorizonMask(FrameHarness.flatMask(width: 128, height: 96, at: 48))
            for frame in harness.frames {
                try await AlignedReferenceStore.save(
                  FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48),
                  to: AlignedReferenceStore.path(frameIndex: frame.frameIndex, horizonMask: mask,
                                                 config: harness.config))
            }

            try await invalidate(harness, builtWith: before, nowUsing: changed)

            for frame in harness.frames {
                XCTAssertEqual(AlignedReferenceStore.exists(frameIndex: frame.frameIndex,
                                                            config: harness.config),
                               survives, "frame \(frame.frameIndex)")
            }
        }
    }

    /// Read while outliers are classified, after the frames are aligned.
    func testAnOutlierSettingRedoesTheOutliersAndTheOutputOnly() async throws {
        let harness = try await makeHarness()
        var before = harness.config
        before.cleanMethod = .selective
        await harness.updateConfig { $0.cleanMethod = .selective }
        try await plantEveryArtifact(in: harness)

        var changed = before
        changed.ignoreLowerPixels = 250

        try await invalidate(harness, builtWith: before, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output], "the removal is painted from the outlier groups")
        XCTAssertEqual(left[.alignment], 3,
                       "re-aligning for an outlier setting would throw away the expensive " +
                       "half of the run for nothing")
        XCTAssertEqual(left[.keypoints], 3)
    }

    /// The stored subtraction image of a version 1 run is grey, and detection would reload it.
    func testARecordFromTheGreySubtractionLosesItsSubtractionAndOutliers() async throws {
        let harness = try await makeHarness()
        await harness.updateConfig { $0.cleanMethod = .selective }
        try await plantEveryArtifact(in: harness)
        // a frame that has a subtraction image and no groups loses it too
        try FileManager.default.removeItem(
          atPath: "\(harness.config.outlierOutputDirname)/\(harness.frames[1].frameIndex)")

        let current = ArtifactInputs.current(from: harness.config)
        var stages = current.stages
        stages[ArtifactStage.outliers.rawValue]?["outlierAlgorithmVersion"] = "1"
        let old = ArtifactInputs(version: current.version, stages: stages)
        try old.save(toTempOutputPath: harness.config.tempOutputPath)

        let (range, byIndex) = wholeSequence(harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex,
          config: await harness.configManager.config())

        for frame in harness.frames {
            XCTAssertFalse(harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                             ofType: .subtraction,
                                                             atSize: .original))
        }
        let left = present(in: harness)
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.alignment], 3)
        XCTAssertEqual(left[.keypoints], 3)
    }

    /// Read while the homographies are fitted.  Everything after it was built from them.
    func testAnAlignmentSettingRedoesTheAlignmentAndEverythingAfterIt() async throws {
        let harness = try await makeHarness()
        await harness.updateConfig { $0.tripodHeadWasMoving = true }
        try await plantEveryArtifact(in: harness)

        var before = harness.config
        before.tripodHeadWasMoving = true
        var changed = before
        changed.allowEarthAlignment.toggle()

        try await invalidate(harness, builtWith: before, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.keypoints], 3, "the keypoints were not fitted, they were detected")
        XCTAssertEqual(left[.horizon], 3)
    }

    /// Both merges are median merged under it, and neither fit reads it.
    func testThePixelThresholdRedoesBothMergesAndKeepsTheHomographies() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        let database = await harness.configManager.homographyDatabase
        for frame in harness.frames {
            try await database.write(
              frameIndex: frame.frameIndex, type: .star,
              results: HomographyResultsCodable(for: frame.frameIndex, with: []))
        }

        var changed = harness.config
        changed.pixelThreshold += 0.5
        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.keypoints], 3)
        XCTAssertEqual(left[.mergedHorizon], 3)
        for frame in harness.frames {
            XCTAssertFalse(harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                             ofType: .earthAligned,
                                                             atSize: .original))
            let kept = try await database.read(frameIndex: frame.frameIndex, type: .star)
            XCTAssertNotNil(kept)
        }
    }

    /// A setting read only while the warped neighbours are combined: the star aligned merge
    /// and what was made from it go, the homographies it was warped by stay, and so does the
    /// earth aligned merge the setting never reaches.
    func testTheCloudAwareMergeRedoesTheStarMergeAndKeepsTheHomographies() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        let database = await harness.configManager.homographyDatabase
        for frame in harness.frames {
            for type in [HomographyDatabase.HomographyType.star, .earth] {
                try await database.write(
                  frameIndex: frame.frameIndex, type: type,
                  results: HomographyResultsCodable(for: frame.frameIndex, with: []))
            }
        }

        var changed = harness.config
        changed.cloudAwareMerge = true
        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.alignment], "the star aligned merge is what the setting changes")
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.keypoints], 3)
        XCTAssertEqual(left[.horizon], 3)
        for frame in harness.frames {
            XCTAssertFalse(harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                             ofType: .subtraction,
                                                             atSize: .original),
                           "the subtraction image is made from the star aligned merge")
            XCTAssertTrue(harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                            ofType: .earthAligned,
                                                            atSize: .original))
        }
        let indices = Set(harness.frames.map(\.frameIndex))
        let star = try await database.storedFrameIndices(type: .star)
        let earth = try await database.storedFrameIndices(type: .earth)
        XCTAssertEqual(star, indices, "the homographies are the expensive half, and still good")
        XCTAssertEqual(earth, indices)
    }

    /// A reprocess after the output directory was deleted by hand (a9-3, 2026-10-29).  The
    /// output stage keyed its deletion on the output image alone, found none, and left the
    /// processed images in the temp directory, which the merge then linked straight back:
    /// the run took two minutes and rendered the old merge.  Output-stage settings fail the
    /// same way, so this covers more than the cloud-aware merge.
    func testTheProcessedImagesGoEvenWhenTheOutputDirectoryIsGone() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)
        for frame in harness.frames {
            let image = try await harness.imageSequence.getImage(withName:
                          await harness.imageSequence.filenames[frame.frameIndex]).image()
            try await harness.imageAccessor.save(image,
                                                 frameIndex: frame.frameIndex,
                                                 as: .autoProcessed,
                                                 atSize: .original,
                                                 overwrite: true)
            try harness.imageAccessor.deleteImage(frameIndex: frame.frameIndex,
                                                  ofType: .final,
                                                  atSize: .original)
        }
        XCTAssertNil(present(in: harness)[.output], "the harness left an output behind")

        var changed = harness.config
        changed.cloudAwareMerge = true
        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        for frame in harness.frames {
            XCTAssertFalse(harness.imageAccessor.imageExists(frameIndex: frame.frameIndex,
                                                             ofType: .autoProcessed,
                                                             atSize: .original),
                           "frame \(frame.frameIndex) would be linked back as its output")
            let state = await frame.processingState()
            XCTAssertEqual(state, .unprocessed, "frame \(frame.frameIndex) has to be merged again")
        }
    }

    /// The motivating case, now with the whole chain behind it.
    func testAKeypointSettingRedoesEverythingFromDetectionOnwards() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)

        var changed = harness.config
        changed.alignmentMaxKeypoints += 1000

        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        let left = present(in: harness)
        XCTAssertNil(left[.keypoints])
        XCTAssertNil(left[.alignment])
        XCTAssertNil(left[.outliers])
        XCTAssertNil(left[.output])
        XCTAssertEqual(left[.horizon], 3, "detection is masked with the horizon, not the " +
                                          "other way round")
        XCTAssertEqual(left[.mergedHorizon], 3)
    }

    // MARK: - one frame's override

    /// Which frames still hold each file after `change` was made to the settings.  Frames'
    /// neighbour lists follow the new settings, as the clients set them.
    private func survivors(
      frameCount: Int,
      configure: @escaping @Sendable (inout Config) -> Void = { _ in },
      change: @escaping @Sendable (inout Config) -> Void,
      discardsOutputsOf types: [FrameViewMode] = []
    ) async throws -> (FrameHarness, [String: Set<Int>]) {
        let h = try await FrameHarness.make(frameCount: frameCount, named: "override",
                                            configure: { config, _ in
                                                config.useGPUForMerge = false
                                                config.numberAlignedNeighborFrames = 2
                                                configure(&config)
                                            })
        harness = h
        try await plantEveryArtifact(in: h)
        for frame in h.frames {
            let index = frame.frameIndex
            let image = try await h.imageSequence.getImage(withName:
                          await h.imageSequence.filenames[index]).image()
            for type in types {
                try await h.imageAccessor.save(image, frameIndex: index, as: type,
                                               atSize: .original, overwrite: true)
            }
        }
        let before = h.config
        await h.updateConfig(change)
        let now = await h.configManager.config()
        for frame in h.frames { await frame.setNumberOfAlignedFrames(with: now) }
        try await invalidate(h, builtWith: before, nowUsing: now)

        var left: [String: Set<Int>] = [:]
        for frame in h.frames {
            let index = frame.frameIndex
            func keep(_ name: String, _ there: Bool) {
                if there { left[name, default: []].insert(index) }
            }
            func image(_ type: FrameViewMode) -> Bool {
                h.imageAccessor.imageExists(frameIndex: index, ofType: type, atSize: .original)
            }
            keep("horizon", frame.horizonMaskExistsOnDisk())
            keep("mergedHorizon", frame.mergedHorizonMaskExistsOnDisk())
            keep("keypoints", frame.keypointsExistOnDisk(ofType: .starAligned, config: now))
            keep("starAligned", image(.starAligned))
            keep("earthAligned", image(.earthAligned))
            keep("outliers", frame.outliersExistOnDisk(config: now))
            keep("final", image(.final))
            for type in types { keep(type.rawValue, image(type)) }
        }
        return (h, left)
    }

    func testACleanMethodOverrideRemovesOnlyThatFramesOutput() async throws {
        let (_, left) = try await survivors(
          frameCount: 6,
          change: { $0.pixelReplacementOverrides[4] = .selective },
          discardsOutputsOf: [.autoProcessed])
        let all = Set(0..<6)
        let others = all.subtracting([4])
        XCTAssertEqual(left["final"], others)
        XCTAssertEqual(left[FrameViewMode.autoProcessed.rawValue], others)
        for name in ["horizon", "mergedHorizon", "keypoints", "starAligned",
                     "earthAligned", "outliers"]
        {
            XCTAssertEqual(left[name], all, name)
        }
    }

    func testAStaticNeighbourOverrideRedoesOnlyThatFramesMerge() async throws {
        let (_, left) = try await survivors(
          frameCount: 6,
          configure: { $0.tripodHeadWasMoving = false; $0.horizonDetectionEnabled = true },
          change: { $0.staticNeighborFrameOverrides[3] = 4 })
        let all = Set(0..<6)
        let others = all.subtracting([3])
        for name in ["starAligned", "earthAligned", "outliers", "final"] {
            XCTAssertEqual(left[name], others, name)
        }
        for name in ["horizon", "mergedHorizon", "keypoints"] {
            XCTAssertEqual(left[name], all, name)
        }
    }

    /// The cloud-aware merge never reaches the earth merge, so every other frame keeps its
    /// own; frame 3's was made with the old neighbour count.
    func testAStaticNeighbourOverrideWithACloudAwareChangeStillRedoesThatFramesEarthMerge()
      async throws
    {
        let (_, left) = try await survivors(
          frameCount: 6,
          configure: { $0.tripodHeadWasMoving = false; $0.horizonDetectionEnabled = true },
          change: { $0.staticNeighborFrameOverrides[3] = 4; $0.cloudAwareMerge = true })
        XCTAssertEqual(left["earthAligned"], Set(0..<6).subtracting([3]))
        XCTAssertNil(left["starAligned"])
        XCTAssertNil(left["final"])
    }

    /// Six frames, two aligned neighbours each, and frame 3 given four.
    ///
    /// Frame 3's merged horizon votes over its neighbours' masks, so it is rebuilt, and its
    /// keypoints are masked with it.  Frames 2 and 4 align against frame 3 (their neighbours
    /// are 1, 3 and 3, 5), so their homographies were fitted to those keypoints and are
    /// stale.  Frames 0, 1 and 5 align against none of them.  Frame 1 and frame 5 are among
    /// frame 3's four new neighbours, but it is frame 3 that aligns against them, not them
    /// against it.
    func testAnAlignedNeighbourOverrideRedoesItsFrameAndTheFramesThatAlignAgainstIt()
      async throws
    {
        let (_, left) = try await survivors(
          frameCount: 6,
          configure: { $0.tripodHeadWasMoving = true; $0.horizonDetectionEnabled = true },
          change: { $0.alignedNeighborFrameOverrides[3] = 4 })
        let all = Set(0..<6)
        XCTAssertEqual(left["horizon"], all)
        XCTAssertEqual(left["mergedHorizon"], all.subtracting([3]))
        XCTAssertEqual(left["keypoints"], all.subtracting([3]))
        for name in ["starAligned", "earthAligned", "outliers", "final"] {
            XCTAssertEqual(left[name], [0, 1, 5], name)
        }
    }

    /// A fixed camera's merged horizon is one vote over the whole sequence, which no
    /// neighbour count changes.
    func testAnAlignedNeighbourOverrideOnAFixedCameraRealignsOnlyItsFrame() async throws {
        let (_, left) = try await survivors(
          frameCount: 6,
          configure: { $0.tripodHeadWasMoving = false; $0.horizonDetectionEnabled = true },
          change: { $0.alignedNeighborFrameOverrides[3] = 4 })
        let all = Set(0..<6)
        XCTAssertEqual(left["mergedHorizon"], all)
        XCTAssertEqual(left["keypoints"], all)
        for name in ["starAligned", "outliers", "final"] {
            XCTAssertEqual(left[name], all.subtracting([3]), name)
        }
    }

    // MARK: - settings that change nothing on disk

    /// The other failure mode, and the worse one: this must never delete anything.
    func testAConcurrencyChangeDeletesNothing() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)

        var changed = harness.config
        changed.numberOfFramesToProcessConcurrently = 2
        changed.keypointMemoryMultiplier += 5
        changed.alignmentWriteDebugImages = !changed.alignmentWriteDebugImages

        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        XCTAssertEqual(present(in: harness),
                       [.horizon: 3, .mergedHorizon: 3, .keypoints: 3,
                        .alignment: 3, .outliers: 3, .output: 3])
    }

    // MARK: - the answer to the confirmation

    /// "No": keep what is already written, and let the new settings apply to the frames
    /// that are left.  Nothing is deleted, and the record is written all the same so the
    /// question is not asked again at the start of every subsequent run.
    func testKeepingTheOldOutputDeletesNothingAndStillRecordsTheNewSettings() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)

        var changed = harness.config
        changed.alignmentMaxKeypoints += 1000
        changed.reprocessOnSettingsChange = false

        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        XCTAssertEqual(present(in: harness),
                       [.horizon: 3, .mergedHorizon: 3, .keypoints: 3,
                        .alignment: 3, .outliers: 3, .output: 3])

        let recorded = ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath)
        XCTAssertEqual(recorded?.staleStages(comparedTo: ArtifactInputs.current(from: changed)),
                       [],
                       "the run adopted the new settings, so the next one has nothing " +
                       "left to ask about")
    }

    /// And the same change with the default answer, so the test above is not passing
    /// because the change was never detected in the first place.
    func testTheSameChangeWithTheDefaultAnswerDoesDelete() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)

        var changed = harness.config
        changed.alignmentMaxKeypoints += 1000
        XCTAssertTrue(changed.reprocessOnSettingsChange, "the default is to rebuild")

        try await invalidate(harness, builtWith: harness.config, nowUsing: changed)

        XCTAssertNil(present(in: harness)[.keypoints])
    }

    // MARK: - no record at all

    /// Every sequence anyone already has temp files for.  Treating "I cannot tell" as
    /// "everything is stale" would make upgrading star reprocess all of them.
    func testASequenceWithNoRecordKeepsEverythingAndAdoptsTheCurrentSettings() async throws {
        let harness = try await makeHarness()
        try await plantEveryArtifact(in: harness)

        var changed = harness.config
        changed.alignmentMaxKeypoints += 1000

        let (range, byIndex) = wholeSequence(harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames,
          range: range,
          framesByIndex: byIndex,
          config: changed
        )

        XCTAssertEqual(present(in: harness)[.keypoints], 3)
        XCTAssertNotNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath),
                        "the run should have recorded what it ran with")
    }

    /// Plant only the final images: what an earlier run leaves when its temp folder is gone.
    private func plantOnlyOutputs(in harness: FrameHarness) async throws {
        for frame in harness.frames {
            let index = frame.frameIndex
            let image = try await harness.imageSequence.getImage(withName:
                          await harness.imageSequence.filenames[index]).image()
            try await harness.imageAccessor.save(image, frameIndex: index, as: .final,
                                                 atSize: .original, overwrite: true)
        }
    }

    func testOutputsWithNoRecordAndNoInputsAreRebuilt() async throws {
        let harness = try await makeHarness()
        try await plantOnlyOutputs(in: harness)
        XCTAssertEqual(present(in: harness)[.output], 3)

        let (range, byIndex) = wholeSequence(harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex,
          config: harness.config)

        XCTAssertNil(present(in: harness)[.output])
        XCTAssertNotNil(ArtifactInputs.load(fromTempOutputPath: harness.config.tempOutputPath))
    }

    func testOrphanedOutputsAreKeptWhenReprocessingIsOff() async throws {
        let harness = try await makeHarness()
        try await plantOnlyOutputs(in: harness)
        var config = harness.config
        config.reprocessOnSettingsChange = false

        let (range, byIndex) = wholeSequence(harness)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex, config: config)

        XCTAssertEqual(present(in: harness)[.output], 3)
    }

    func testOnlyFramesInTheOutputRangeLoseOrphanedOutputs() async throws {
        let harness = try await makeHarness()
        try await plantOnlyOutputs(in: harness)
        let (_, byIndex) = wholeSequence(harness)
        let indices = harness.frames.map(\.frameIndex)
        let range = FrameGraphRange(sequenceIndices: indices,
                                    startIndex: 0,
                                    endIndex: indices[indices.count - 2],
                                    alignmentNeighbours: [:],
                                    horizonMergeNeighbours: [:])
        let left = harness.frames.filter { !range.output.contains($0.frameIndex) }
        XCTAssertFalse(left.isEmpty, "the range must leave a frame out")

        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: harness.frames, range: range, framesByIndex: byIndex,
          config: harness.config)

        for frame in harness.frames {
            XCTAssertEqual(frame.outputFileExistsOnDisk(),
                           !range.output.contains(frame.frameIndex))
        }
    }

    // MARK: - output folder is the input folder

    private func inputBytes(_ harness: FrameHarness) async -> [String: Data] {
        var out: [String: Data] = [:]
        for name in await harness.imageSequence.filenames {
            out[name] = FileManager.default.contents(atPath: name)
        }
        return out
    }

    func testAnOutputFolderThatIsTheInputFolderIsRefusedAndDeletesNothing() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "output-is-input")
        harness = h
        let before = await inputBytes(h)
        XCTAssertEqual(before.count, 3)

        let link = h.root.appendingPathComponent("link-to-seq").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: h.sequenceDir.path)
        let spellings = [h.sequenceDir.path,
                         "\(h.root.path)/x/../seq",
                         link]
        for spelling in spellings {
            await h.updateConfig { $0.finalOutputDir = spelling }
            let builder = FrameGraphBuilder()
            await builder.set(configManager: h.configManager)
            let closureErrors = Box<[String]>([])
            let reported = Box<[String]>([])
            await builder.build(frames: h.frames,
                                closure: { closureErrors.value = $0 },
                                errorClosure: { reported.value.append($0) })
            let expected = localized("error.output_folder_is_input", spelling)
            XCTAssertEqual(closureErrors.value, [expected], spelling)
            XCTAssertEqual(reported.value, [expected], spelling)
            let queued = await builder.queue.operationCount
            XCTAssertEqual(queued, 0, spelling)
            let after = await inputBytes(h)
            XCTAssertEqual(after, before, "an input frame changed for \(spelling)")
        }
    }

    func testInvalidationNeverDeletesAnInputFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "invalidate-input",
                                            configure: { config, dir in config.finalOutputDir = dir })
        harness = h
        let before = await inputBytes(h)
        let (range, byIndex) = wholeSequence(h)
        await frameGraphBuilder.invalidateStaleArtifacts(
          frames: h.frames, range: range, framesByIndex: byIndex, config: h.config)
        let after = await inputBytes(h)
        XCTAssertEqual(after, before)
    }
}

/// `FrameOutlierProcessor.deleteOutliers()` used to go through `outlierGroups?`, so it
/// deleted nothing at all for a frame whose outliers had never been loaded into memory —
/// and the next run then loaded the stale binary it left behind.
///
/// Reached by every path that means "redo the outliers": the right panel's Redo picker, and
/// the invalidation an outlier-detection settings change triggers.  Both of those act on
/// frames the user has not necessarily looked at, which is exactly the case that did
/// nothing.
final class DeleteOutliersTests: FrameHarnessTestCase {

    func testOutliersAreDeletedForAFrameWhoseGroupsWereNeverLoaded() async throws {
        let harness = try await FrameHarness.make(frameCount: 1, named: "delete-outliers")
        self.harness = harness

        let frame = harness.frame
        let dir = "\(harness.config.outlierOutputDirname)/\(frame.frameIndex)"
        StarCore.mkdir(dir)
        try Data("outliers".utf8).write(
          to: URL(fileURLWithPath: "\(dir)/\(BlobBinarySaver.outlierBinaryFilename)"))
        XCTAssertTrue(frame.outliersExistOnDisk(config: harness.config),
                      "the test planted nothing")

        try await frame.deleteOutliers()

        XCTAssertFalse(frame.outliersExistOnDisk(config: harness.config))
    }

    /// And the trash beside them, which is stored in the same directory and is just as
    /// stale once the groups it came from are gone.
    func testTheTrashGoesWithThem() async throws {
        let harness = try await FrameHarness.make(frameCount: 1, named: "delete-trash")
        self.harness = harness

        let frame = harness.frame
        let dir = "\(harness.config.outlierOutputDirname)/\(frame.frameIndex)"
        StarCore.mkdir(dir)
        let trash = "\(dir)/\(BlobBinarySaver.trashBinaryFilename)"
        try Data("trash".utf8).write(to: URL(fileURLWithPath: trash))

        try await frame.deleteOutliers()

        XCTAssertFalse(FileManager.default.fileExists(atPath: trash))
    }

    /// Deleting what is not there is not an error: the invalidation runs over every frame
    /// in range, most of which have nothing.
    func testDeletingNothingSucceeds() async throws {
        let harness = try await FrameHarness.make(frameCount: 1, named: "delete-nothing")
        self.harness = harness
        try await harness.frame.deleteOutliers()
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ v: T) { value = v }
}
