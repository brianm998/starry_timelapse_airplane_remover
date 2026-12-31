import XCTest
import Foundation
@testable import StarCore

/// The skip predicates that let a re-run reuse cached artifacts ask only whether the file
/// exists, which meant a settings change had no effect on an already-processed sequence.
/// `ArtifactInputs` is what closes that: it records what each stage was built with so a
/// later run can tell.
///
/// Two ways for this to be wrong, and both are worse than the bug it fixes. Recording too
/// little means a changed setting still silently does nothing. Recording too much means a
/// harmless setting throws away hours of alignment — so the tests below pin the specific
/// settings that must and must not invalidate, not just the mechanism.
final class ArtifactInputsTests: XCTestCase {

    private func config() -> Config {
        var c = Config()
        c.useGPUForMerge = false
        c.tempOutputPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtifactInputs-\(UUID().uuidString)").path
        return c
    }

    private func tearDownPath(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

    /// A record as some earlier star wrote it, with one keypoint input edited or dropped.
    /// The only way to stand in for "written by a different build", since `current` can
    /// only ever report this build's constant.
    private func record(_ inputs: ArtifactInputs,
                        withKeypointInput key: String,
                        setTo value: String?) -> ArtifactInputs {
        var stages = inputs.stages
        var keypoints = stages[ArtifactStage.keypoints.rawValue] ?? [:]
        keypoints[key] = value
        stages[ArtifactStage.keypoints.rawValue] = keypoints
        return ArtifactInputs(version: inputs.version, stages: stages)
    }

    // MARK: - input frame fingerprint

    private func frames(_ names: [String], size: Int64? = 10, mtime: Int64? = 100) -> [InputFrame] {
        names.map { InputFrame(name: $0, size: size, mtime: mtime) }
    }

    func testARecordWithoutInputFramesIsNotAChange() {
        let c = config()
        let withPrint = ArtifactInputs.current(from: c, inputFrames: frames(["a", "b"]))
        let without = ArtifactInputs.current(from: c)
        XCTAssertTrue(withPrint.staleStages(comparedTo: without).isEmpty)
        XCTAssertTrue(without.staleStages(comparedTo: withPrint).isEmpty)
    }

    func testUnextractedFramesAreNotAContentChange() {
        let c = config()
        let old = ArtifactInputs.current(from: c, inputFrames: frames(["a", "b"], size: nil, mtime: nil))
        let new = ArtifactInputs.current(from: c, inputFrames: frames(["a", "b"]))
        XCTAssertTrue(new.staleStages(comparedTo: old).isEmpty)
        XCTAssertTrue(old.staleStages(comparedTo: new).isEmpty)
    }

    func testInputFramesRoundTrip() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }
        let record = ArtifactInputs.current(from: c, inputFrames: frames(["a", "b"]))
        try record.save(toTempOutputPath: c.tempOutputPath)
        XCTAssertEqual(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath)?.inputFrames,
                       frames(["a", "b"]))

        let old = try JSONEncoder().encode(ArtifactInputs.current(from: c))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        json.removeValue(forKey: "inputFrames")
        let decoded = try JSONDecoder().decode(
          ArtifactInputs.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.inputFrames)
    }

    // MARK: - the dependency chain

    /// Each stage consumes the one before it, so a change never invalidates only itself.
    func testStagesAreDeclaredInDependencyOrder() {
        XCTAssertEqual(ArtifactStage.allCases,
                       [.horizon, .mergedHorizon, .keypoints,
                        .alignment, .horizonConsensus, .alignedMerge, .outliers, .output],
                       "andDownstream slices allCases, so the declaration order IS the " +
                       "dependency order — reordering these silently breaks the cascade")
    }

    func testDownstreamOfAStageIncludesItselfAndEverythingAfter() {
        XCTAssertEqual(ArtifactStage.horizon.andDownstream,
                       [.horizon, .mergedHorizon, .keypoints,
                        .alignment, .horizonConsensus, .alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.mergedHorizon.andDownstream,
                       [.mergedHorizon, .keypoints, .alignment, .horizonConsensus,
                        .alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.keypoints.andDownstream,
                       [.keypoints, .alignment, .horizonConsensus, .alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.alignment.andDownstream,
                       [.alignment, .horizonConsensus, .alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.horizonConsensus.andDownstream,
                       [.horizonConsensus, .alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.alignedMerge.andDownstream,
                       [.alignedMerge, .outliers, .output])
        XCTAssertEqual(ArtifactStage.outliers.andDownstream, [.outliers, .output])
        XCTAssertEqual(ArtifactStage.output.andDownstream, [.output])
    }

    /// Every stage says what it owns on disk.  That half of the mapping is what
    /// `FrameGraphBuilder.invalidateStaleArtifacts` has to keep deleting: a stage that
    /// records a setting and removes nothing when it moves is the original bug, one level
    /// further down the pipeline.
    func testEveryStageDescribesWhatItLeavesOnDisk() {
        for stage in ArtifactStage.allCases {
            XCTAssertFalse(stage.artifactDescription.isEmpty, "\(stage)")
            XCTAssertFalse(stage.logDescription.isEmpty, "\(stage)")
        }
    }

    /// A record with a setting in it that nothing deletes is a setting that still silently
    /// does nothing on an already-processed sequence.
    func testEveryStageRecordsSomeSettings() {
        let inputs = ArtifactInputs.current(from: config())
        for stage in ArtifactStage.allCases {
            XCTAssertFalse(inputs.stages[stage.rawValue]?.isEmpty ?? true,
                           "\(stage) records no settings at all")
        }
    }

    /// The merged horizon masks keypoint detection, so a horizon-detection change reaches
    /// the keypoints even though no keypoint setting moved.
    func testAHorizonChangeInvalidatesEverythingDownstream() {
        var before = config()
        before.horizonDetectionEnabled = true
        var after = before
        after.horizonDetectionEnabled = false

        let stale = ArtifactInputs.current(from: after)
            .staleStages(comparedTo: ArtifactInputs.current(from: before))

        XCTAssertEqual(stale, [.horizon, .mergedHorizon, .keypoints,
                               .alignment, .horizonConsensus, .alignedMerge, .outliers, .output])
    }

    /// The connector's neighbour bound decides which blobs join, so moving it off the default
    /// (or to 0, unbounded) invalidates the outliers and the output; leaving it at the default
    /// must leave a record exactly as it was before the setting existed.
    func testTheLineConnectorHopBoundInvalidatesOutliersOnlyOffTheDefault() {
        var base = config()
        base.cleanMethod = .selective
        var unbounded = base
        unbounded.linearConnectorNeighborHops = 0
        var wider = base
        wider.linearConnectorNeighborHops = 5

        let current = ArtifactInputs.current(from: base)
        XCTAssertNil(current.stages[ArtifactStage.outliers.rawValue]?["linearConnectorNeighborHops"],
                     "the default must not add a key an existing record lacks")
        XCTAssertEqual(ArtifactInputs.current(from: unbounded).staleStages(comparedTo: current), [.outliers, .output])
        XCTAssertEqual(ArtifactInputs.current(from: wider).staleStages(comparedTo: current), [.outliers, .output])
        XCTAssertEqual(ArtifactInputs.current(from: base).staleStages(comparedTo: current), [])
    }

    func testAKeypointChangeInvalidatesTheKeypointsAndWhatConsumesThem() {
        var before = config()
        before.alignmentMaxKeypoints = 2000
        var after = before
        after.alignmentMaxKeypoints = 3000

        let stale = ArtifactInputs.current(from: after)
            .staleStages(comparedTo: ArtifactInputs.current(from: before))

        XCTAssertEqual(stale, [.keypoints, .alignment, .horizonConsensus, .alignedMerge, .outliers, .output],
                       "nothing recorded here feeds back into the horizon masks, but " +
                       "everything after the keypoints was built from them")
    }

    // MARK: - the code that produces the keypoints

    /// Settings are enough for a stage whose behaviour lives in settings.  Keypoint
    /// detection's mostly lives in `ia_find_features`, so the code gets recorded too —
    /// without it, a change to the stretch or the detector leaves every cached feature
    /// file in place and does nothing at all on a resumed sequence.
    func testTheKeypointStageRecordsTheVersionOfTheCodeThatBuiltIt() {
        let recorded = ArtifactInputs.current(from: config())
            .stages[ArtifactStage.keypoints.rawValue]
        XCTAssertEqual(recorded?["detectionAlgorithmVersion"],
                       "\(ArtifactInputs.detectionAlgorithmVersion)")
    }

    /// The whole reason this lever is affordable.  Nothing upstream of `keypoints` depends
    /// on it, so `andDownstream` reaches forward only: a bump discards the alignment, the
    /// outlier groups and the frames rendered from them, and leaves the horizon masks —
    /// which cost far more to rebuild, and which the detection code has no hand in — alone.
    ///
    /// The three stages after `keypoints` were once one lump inside
    /// `invalidateStaleArtifacts`, deleted by the keypoint branch itself, so naming them
    /// changed what this reports and not what a bump costs.
    func testBumpingTheDetectionVersionInvalidatesTheKeypointsAndNothingUpstream() {
        let c = config()
        let current = ArtifactInputs.current(from: c)
        let builtByAnEarlierStar = record(current,
                                          withKeypointInput: "detectionAlgorithmVersion",
                                          setTo: "1")

        let stale = current.staleStages(comparedTo: builtByAnEarlierStar)

        XCTAssertEqual(stale, [.keypoints, .alignment, .horizonConsensus, .alignedMerge, .outliers, .output],
                       "a detection-code change cannot have moved a horizon mask, and " +
                       "rebuilding those would cost the whole sequence (got \(stale))")
        XCTAssertEqual(current.differences(from: builtByAnEarlierStar)[.keypoints],
                       ["detectionAlgorithmVersion 1 -> " +
                          "\(ArtifactInputs.detectionAlgorithmVersion)"],
                       "and the log has to be able to name the reason")
    }

    /// The fitting code gets its own lever, so a change to it re-fits the homographies
    /// without throwing away the keypoints they are fitted from, which cost far more.
    func testBumpingTheAlignmentVersionLeavesTheKeypointsAlone() {
        let alignment = ArtifactStage.alignment.rawValue
        let current = ArtifactInputs.current(from: config())
        XCTAssertEqual(current.stages[alignment]?["alignmentAlgorithmVersion"],
                       "\(ArtifactInputs.alignmentAlgorithmVersion)")

        var stages = current.stages
        stages[alignment]?["alignmentAlgorithmVersion"] = "1"
        let fittedByAnEarlierStar = ArtifactInputs(version: current.version, stages: stages)

        XCTAssertEqual(current.staleStages(comparedTo: fittedByAnEarlierStar),
                       [.alignment, .horizonConsensus, .alignedMerge, .outliers, .output])
        XCTAssertEqual(current.differences(from: fittedByAnEarlierStar)[.alignment],
                       ["alignmentAlgorithmVersion 1 -> " +
                          "\(ArtifactInputs.alignmentAlgorithmVersion)"])
    }

    /// Every temp directory written by 0.11.4 or 0.11.5 is in this state: a record at the
    /// current version whose keypoint stage predates this key. Their features came out of
    /// the min/max stretch that 485c4e04 replaced, so they have to go — once.
    ///
    /// Only those. A directory from before `ArtifactInputs` existed has no record at all,
    /// and `staleStages(comparedTo: nil)` invalidates nothing by design
    /// (`testNoStoredRecordInvalidatesNothing`), so this cannot reach it: those sequences
    /// keep the old stretch's keypoints until they are reprocessed from scratch.
    func testARecordFromBeforeThisKeyExistedInvalidatesItsKeypointsExactlyOnce() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }
        let current = ArtifactInputs.current(from: c)
        let pre = record(current, withKeypointInput: "detectionAlgorithmVersion", setTo: nil)
        XCTAssertEqual(pre.version, ArtifactInputs.currentVersion,
                       "precondition: same version, so this is compared rather than " +
                       "waved through as an unreadable format")

        XCTAssertEqual(current.staleStages(comparedTo: pre),
                       [.keypoints, .alignment, .horizonConsensus, .alignedMerge, .outliers, .output],
                       "the key appearing at all is what invalidates these — its value " +
                       "is never compared against anything, because they have none")

        // Once: the run that rebuilds them records the current inputs, and the run after
        // that finds nothing to do.
        try current.save(toTempOutputPath: c.tempOutputPath)
        let stored = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath))
        XCTAssertTrue(ArtifactInputs.current(from: c).staleStages(comparedTo: stored).isEmpty)
    }

    /// The horizon stages record a code version only where the code behind it builds
    /// something, because `horizon` leads the dependency order: a version there takes the
    /// merged masks, every keypoint set and every homography with it — a full reprocess,
    /// against the keypoint lever's re-alignment.
    ///
    /// A static sequence's merged mask comes from the temporal median
    /// (`TemporalHorizonDetector`), so the merged stage records that method's version — but
    /// only where the merge runs, a static sequence with no painted reference.  A moving
    /// sequence's per-frame masks come from `CombinedHorizonDetector`, so the horizon stage
    /// records its version there and nowhere else.
    func testTheHorizonStagesRecordACodeVersionOnlyWhereItBuildsSomething() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        let movingInputs = ArtifactInputs.current(from: moving)
        XCTAssertEqual(movingInputs.stages[ArtifactStage.horizon.rawValue]?["movingHorizonDetectionAlgorithmVersion"],
                       String(ArtifactInputs.movingHorizonDetectionAlgorithmVersion))
        let movingMergedVersions = (movingInputs.stages[ArtifactStage.mergedHorizon.rawValue] ?? [:]).keys
          .filter { $0.lowercased().contains("algorithmversion") }
        XCTAssertTrue(movingMergedVersions.isEmpty, "got \(movingMergedVersions)")

        var painted = config()
        painted.tripodHeadWasMoving = false
        painted.hasStaticReferenceHorizon = true
        var noHorizon = moving
        noHorizon.horizonDetectionEnabled = false
        for (name, c) in [("a painted static sequence", painted),
                          ("horizon detection off", noHorizon)] {
            let inputs = ArtifactInputs.current(from: c)
            for stage in [ArtifactStage.horizon, .mergedHorizon] {
                let versionKeys = (inputs.stages[stage.rawValue] ?? [:]).keys
                  .filter { $0.lowercased().contains("algorithmversion") }
                XCTAssertTrue(versionKeys.isEmpty,
                              "\(name): \(stage) records \(versionKeys), which invalidates it and " +
                              "everything downstream on any star upgrade that bumps it")
            }
        }

        var unpainted = config()
        unpainted.tripodHeadWasMoving = false
        let inputs = ArtifactInputs.current(from: unpainted)
        let horizonVersions = (inputs.stages[ArtifactStage.horizon.rawValue] ?? [:]).keys
          .filter { $0.lowercased().contains("algorithmversion") }
        XCTAssertTrue(horizonVersions.isEmpty,
                      "a static sequence detects no per-frame masks; got \(horizonVersions)")
        XCTAssertEqual(inputs.stages[ArtifactStage.mergedHorizon.rawValue]?["temporalHorizonAlgorithmVersion"],
                       String(TemporalHorizonDetector.algorithmVersion))
    }

    /// A moving run whose masks predate the detector version — the band and working-size
    /// change of 6804f8f3 — rebuilds from its first-round masks down, once; a static run
    /// recorded before the key is left as it was.
    func testAMovingRunFromBeforeTheDetectorVersionRebuildsOnce() throws {
        let key = "movingHorizonDetectionAlgorithmVersion"
        var moving = config()
        moving.tripodHeadWasMoving = true
        defer { tearDownPath(moving.tempOutputPath) }
        let current = ArtifactInputs.current(from: moving)

        var stages = current.stages
        stages[ArtifactStage.horizon.rawValue]?.removeValue(forKey: key)
        let detectedBeforeTheKey = ArtifactInputs(version: current.version, stages: stages)
        XCTAssertEqual(current.staleStages(comparedTo: detectedBeforeTheKey),
                       Set(ArtifactStage.horizon.andDownstream))
        XCTAssertEqual(current.differences(from: detectedBeforeTheKey)[.horizon]?.count, 1)

        try current.save(toTempOutputPath: moving.tempOutputPath)
        let stored = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: moving.tempOutputPath))
        XCTAssertTrue(ArtifactInputs.current(from: moving).staleStages(comparedTo: stored).isEmpty)

        var fixed = config()
        fixed.tripodHeadWasMoving = false
        let fixedInputs = ArtifactInputs.current(from: fixed)
        XCTAssertNil(fixedInputs.stages[ArtifactStage.horizon.rawValue]?[key])
    }

    // MARK: - the horizon consensus

    /// The consensus runs only on a moving camera with its ground aligned, so only there do
    /// its switch and its code version say anything about what was built.
    func testTheHorizonConsensusIsRecordedOnlyWhereItCanRun() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        moving.allowEarthAlignment = true
        let recorded = ArtifactInputs.current(from: moving).stages[ArtifactStage.horizonConsensus.rawValue]
        XCTAssertEqual(recorded?["useHorizonConsensus"], "true")
        XCTAssertEqual(recorded?["horizonConsensusAlgorithmVersion"],
                       String(HorizonConsensus.algorithmVersion))

        var fixed = moving
        fixed.tripodHeadWasMoving = false
        var noGround = moving
        noGround.allowEarthAlignment = false
        for c in [fixed, noGround] {
            let stage = ArtifactInputs.current(from: c).stages[ArtifactStage.horizonConsensus.rawValue]
            XCTAssertNil(stage?["useHorizonConsensus"])
            XCTAssertNil(stage?["horizonConsensusAlgorithmVersion"])
        }
    }

    /// Switching it changes the horizon the outlier subtraction and the merge composite with,
    /// so both are rebuilt — and nothing the alignment depends on is.
    func testSwitchingTheHorizonConsensusRebuildsWhatCompositesWithIt() {
        var on = config()
        on.tripodHeadWasMoving = true
        on.allowEarthAlignment = true
        var off = on
        off.useHorizonConsensus = false
        XCTAssertEqual(ArtifactInputs.current(from: off)
                         .staleStages(comparedTo: ArtifactInputs.current(from: on)),
                       [.horizonConsensus, .alignedMerge, .outliers, .output])

        var fixedOn = config()
        fixedOn.tripodHeadWasMoving = false
        var fixedOff = fixedOn
        fixedOff.useHorizonConsensus = false
        XCTAssertEqual(ArtifactInputs.current(from: fixedOff)
                         .staleStages(comparedTo: ArtifactInputs.current(from: fixedOn)),
                       [], "a fixed camera never had a consensus to rebuild")
    }

    /// Every sequence processed before the consensus existed has no record of it, and keeps
    /// the output it has.
    func testARecordFromBeforeTheHorizonConsensusRebuildsNothing() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        moving.allowEarthAlignment = true
        let current = ArtifactInputs.current(from: moving)
        var stages = current.stages
        stages[ArtifactStage.horizonConsensus.rawValue] = nil
        let before = ArtifactInputs(version: current.version, stages: stages)
        XCTAssertEqual(current.staleStages(comparedTo: before), [])
    }

    // MARK: - settings that must invalidate

    /// The motivating case. Raising the keypoint cap used to leave every frame with its
    /// old feature file, so the setting did nothing on an already-processed sequence.
    func testEverySettingFedToFindFeaturesInvalidatesTheKeypoints() {
        let base = config()
        let mutations: [(String, (inout Config) -> Void)] = [
            ("alignmentMaxKeypoints",            { $0.alignmentMaxKeypoints = 4000 }),
            ("alignmentSkyHorizonExtension",     { $0.alignmentSkyHorizonExtension = 0 }),
            ("alignmentBaseImageDilateSize",     { $0.alignmentBaseImageDilateSize = 33 }),
            ("alignmentBaseImageThresholdValue", { $0.alignmentBaseImageThresholdValue = 55 }),
            ("alignmentKeypointDetectionDivisor", { $0.alignmentKeypointDetectionDivisor = 2.0 }),
            ("horizonDetectionEnabled",          { $0.horizonDetectionEnabled = false }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.contains(.keypoints),
                          "changing \(name) must invalidate the keypoints — it is passed " +
                          "to ImageAligner.findFeatures, so the cached features were " +
                          "detected with a different value")
        }
    }

    func testSettingsFedToTheMergeInvalidateTheMergedHorizon() {
        var base = config()
        base.tripodHeadWasMoving = true
        let mutations: [(String, (inout Config) -> Void)] = [
            ("numberAlignedNeighborFrames",  { $0.numberAlignedNeighborFrames = 12 }),
            ("useReferenceHorizonSmoothing", { $0.useReferenceHorizonSmoothing = false }),
            ("referenceHorizonNeighborhoodSize", { $0.referenceHorizonNeighborhoodSize = 9 }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.contains(.mergedHorizon),
                          "changing \(name) must invalidate the merged horizon")
            XCTAssertTrue(stale.contains(.keypoints),
                          "and the keypoints with it, since the merged mask is what " +
                          "detection is masked with")
        }
    }

    /// The alignment stage: what the homographies and the aligned images were fitted
    /// under.  Before these were recorded, turning earth alignment on for a
    /// half-processed moving sequence left the first half aligned the old way.
    func testSettingsFedToAlignmentInvalidateIt() {
        var base = config()
        base.tripodHeadWasMoving = true
        let mutations: [(String, (inout Config) -> Void)] = [
            // Toggled rather than set: earth alignment defaults to on now, so assigning
            // `true` here mutated nothing and the assertion below passed on an unchanged
            // config. What matters is that the setting *changed*, not which way.
            ("allowEarthAlignment",        { $0.allowEarthAlignment.toggle() }),
            ("numberAlignedNeighborFrames", { $0.numberAlignedNeighborFrames = 12 }),
            ("horizonDetectionEnabled",    { $0.horizonDetectionEnabled = false }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.contains(.alignment),
                          "changing \(name) must invalidate the alignment")
            XCTAssertTrue(stale.contains(.output),
                          "and the output with it, since the finished frame is composited " +
                          "from the aligned neighbours")
        }
    }

    func testOnlyFramesAbove24MPRecordTheScaledAlignment() {
        var small = config()
        small.imageWidth = 6000
        small.imageHeight = 4000
        var large = small
        large.imageWidth = 9504
        large.imageHeight = 6336
        func key(_ c: Config) -> String? {
            ArtifactInputs.current(from: c)
              .stages[ArtifactStage.alignment.rawValue]?["frameScaledAlignmentVersion"]
        }
        XCTAssertNil(key(small))
        XCTAssertEqual(key(large), "1")

        // a record from before the key, of a large sequence, re-aligns it
        let now = ArtifactInputs.current(from: large)
        var stages = now.stages
        stages[ArtifactStage.alignment.rawValue]?["frameScaledAlignmentVersion"] = nil
        let stale = now.staleStages(comparedTo: ArtifactInputs(version: now.version,
                                                               stages: stages))
        XCTAssertTrue(stale.contains(.alignment))
        XCTAssertFalse(stale.contains(.keypoints))
    }

    // MARK: - settings only the merges read

    /// A record as the star before this one wrote it: the merge settings under `alignment`
    /// and the mask merge, and the two settings that changed nothing.
    private func recordWithRetiredKeys(_ config: Config) -> ArtifactInputs {
        var stages = ArtifactInputs.current(from: config).stages
        let horizon = ArtifactStage.horizon.rawValue
        stages[horizon]?["useCannyForHorizonDetection"] = "false"
        stages[horizon]?["cannyMinThreshold"] = "99"
        stages[horizon]?["cannyMaxThreshold"] = "200"
        stages[horizon]?["cannyUseL2Gradient"] = "false"
        stages[horizon]?["useCombinedHorizonDetection"] = "true"
        for key in Self.legacySearchKeys { stages[horizon]?[key] = "1" }
        let merge = ArtifactStage.alignedMerge.rawValue
        stages[merge]?.removeValue(forKey: "pixelThreshold")
        stages[merge]?.removeValue(forKey: "numberStaticNeighborFrames")
        stages[merge]?.removeValue(forKey: "staticNeighborFrameOverrides")
        for stage in [ArtifactStage.mergedHorizon, .alignment] {
            stages[stage.rawValue]?["pixelThreshold"] = "1.2"
            stages[stage.rawValue]?["numberStaticNeighborFrames"] = "16"
            stages[stage.rawValue]?["staticNeighborFrameOverrides"] = "[]"
        }
        stages[ArtifactStage.keypoints.rawValue]?["alignmentGroundHorizonExtension"] = "250"
        stages[ArtifactStage.alignment.rawValue]?["homographySmoothingEpsilon"] = "0.25"
        return ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
    }

    private static let legacySearchKeys = [
        "horizonSearchCropBounds", "horizonSearchCropCount1", "horizonSearchCropCount2",
        "horizonSearchNarrowingRange", "horizonSearchSize", "dpHorizonSmoothnessLambdaValues",
        "dpHorizonSobelWeightValues", "dpHorizonCannyWeightValues",
    ]

    /// The legacy detector recorded its mode as off, its search settings, and no version of
    /// the detector that replaced it.  None of that rebuilds the masks it made.
    func testARecordMadeByTheLegacyDetectorHasNoStaleStage() throws {
        var moving = config()
        moving.tripodHeadWasMoving = true
        var fixed = config()
        fixed.tripodHeadWasMoving = false
        for c in [moving, fixed] {
            defer { tearDownPath(c.tempOutputPath) }
            let current = ArtifactInputs.current(from: c)
            var stages = recordWithRetiredKeys(c).stages
            let horizon = ArtifactStage.horizon.rawValue
            stages[horizon]?["useCombinedHorizonDetection"] = "false"
            stages[horizon]?.removeValue(forKey: "movingHorizonDetectionAlgorithmVersion")
            try ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
              .save(toTempOutputPath: c.tempOutputPath)
            let loaded = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath))
            XCTAssertEqual(current.differences(from: loaded), [:])
        }
    }

    func testARecordWithTheRetiredKeysHasNoStaleStage() throws {
        var moving = config()
        moving.tripodHeadWasMoving = true
        var fixed = config()
        fixed.tripodHeadWasMoving = false
        var noHorizon = fixed
        noHorizon.horizonDetectionEnabled = false

        for c in [moving, fixed, noHorizon] {
            defer { tearDownPath(c.tempOutputPath) }
            let current = ArtifactInputs.current(from: c)
            let old = recordWithRetiredKeys(c)
            // as `PartialBuilds` decodes it, and as `load` hands it back
            XCTAssertEqual(current.differences(from: old), [:])
            try old.save(toTempOutputPath: c.tempOutputPath)
            let loaded = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath))
            XCTAssertEqual(current.differences(from: loaded), [:])
            XCTAssertFalse(current.earthMergeIsStale(comparedTo: loaded))
        }
    }

    /// The value a record kept under `alignment` is still compared, under the merge.
    func testAMergeSettingChangedSinceAnOlderRecordRedoesOnlyTheMerges() {
        var fixed = config()
        fixed.tripodHeadWasMoving = false
        let old = recordWithRetiredKeys(fixed)
        for mutate: (inout Config) -> Void in [{ $0.pixelThreshold = 2.5 },
                                               { $0.numberStaticNeighborFrames = 20 }] {
            var after = fixed
            mutate(&after)
            let current = ArtifactInputs.current(from: after)
            XCTAssertEqual(current.staleStages(comparedTo: old), [.alignedMerge, .outliers, .output])
            XCTAssertTrue(current.earthMergeIsStale(comparedTo: old))
        }
    }

    func testAMergeSettingMakesTheMergeStaleAndLeavesTheAlignment() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        var fixed = config()
        fixed.tripodHeadWasMoving = false
        let mutations: [(String, Config, (inout Config) -> Void)] = [
            ("pixelThreshold, moving",      moving, { $0.pixelThreshold = 2.5 }),
            ("pixelThreshold, fixed",       fixed,  { $0.pixelThreshold = 2.5 }),
            ("numberStaticNeighborFrames",   fixed, { $0.numberStaticNeighborFrames = 20 }),
        ]
        for (name, base, mutate) in mutations {
            var after = base
            mutate(&after)
            let current = ArtifactInputs.current(from: after)
            let stored = ArtifactInputs.current(from: base)
            XCTAssertEqual(current.staleStages(comparedTo: stored),
                           [.alignedMerge, .outliers, .output], name)
            XCTAssertTrue(current.earthMergeIsStale(comparedTo: stored), name)
        }
    }

    /// A moving camera has no static earth merge, so the static counts say nothing there.
    func testTheStaticCountsAreNothingToAMovingCamera() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        var after = moving
        after.numberStaticNeighborFrames = 20
        after.staticNeighborFrameOverrides = [3: 4]
        XCTAssertEqual(ArtifactInputs.current(from: after)
                         .staleStages(comparedTo: ArtifactInputs.current(from: moving)), [])
    }

    func testTheCloudAwareMergeLeavesTheEarthMergeAlone() {
        var on = config()
        on.cloudAwareMerge = true
        XCTAssertFalse(ArtifactInputs.current(from: on)
                         .earthMergeIsStale(comparedTo: ArtifactInputs.current(from: config())))
    }

    /// The cloud-aware merge is the merge stage's input, and both ways round: turning it off
    /// again redoes the merges it made.
    func testCloudAwareMergeIsTheMergeStagesInput() {
        let merge = ArtifactStage.alignedMerge.rawValue
        let off = ArtifactInputs.current(from: config())
        var onConfig = config()
        onConfig.cloudAwareMerge = true
        let on = ArtifactInputs.current(from: onConfig)

        XCTAssertEqual(off.stages[merge]?["cloudAwareMerge"], "false")
        XCTAssertNil(off.stages[merge]?["cloudAwareMergeAlgorithmVersion"])
        XCTAssertEqual(on.stages[merge], ["cloudAwareMerge": "true",
                                          "pixelThreshold": "1.2",
                                          "mergeAlgorithmVersion":
                                            String(ArtifactInputs.mergeAlgorithmVersion),
                                          "numberStaticNeighborFrames": "16",
                                          "staticNeighborFrameOverrides": "[]",
                                          "mergeExcludesWarpedGround":
                                            String(onConfig.starMergeExcludesWarpedGround),
                                          "cloudAwareMergeAlgorithmVersion":
                                            String(ArtifactInputs.cloudAwareMergeAlgorithmVersion)])
        XCTAssertNil(on.stages[ArtifactStage.alignment.rawValue]?["cloudAwareMerge"],
                     "the alignment does not read it")
        XCTAssertEqual(off.staleStages(comparedTo: on), [.alignedMerge, .outliers, .output])
    }

    /// The bug this stage was split out for: turning the cloud-aware merge on for a
    /// finished moving sequence re-fitted all 1407 frames' star and earth homographies and
    /// rebuilt the horizon consensus fitted along them, to change only how the warped
    /// neighbours are combined.
    func testCloudAwareMergeRedoesTheMergeAndKeepsTheAlignment() {
        var moving = config()
        moving.tripodHeadWasMoving = true
        var on = moving
        on.cloudAwareMerge = true
        let stale = ArtifactInputs.current(from: on)
            .staleStages(comparedTo: ArtifactInputs.current(from: moving))
        XCTAssertEqual(stale, [.alignedMerge, .outliers, .output])
    }

    /// A record written while `cloudAwareMerge` lived under `alignment` — the one that run
    /// left behind.  Read back, it must compare as the record it would have been, both ways
    /// round: not as an alignment change (which re-fits everything once more for nothing),
    /// and not as a record with no merge stage (which no flag change can ever invalidate).
    /// One written with the stage on was made by its first version, so its merges are redone
    /// once whatever the flag now says, and nothing before them is.
    func testARecordFromBeforeTheMergeStageLoadsInItsShape() throws {
        let alignment = ArtifactStage.alignment.rawValue
        let merge = ArtifactStage.alignedMerge.rawValue
        var onConfig = config()
        onConfig.tripodHeadWasMoving = true
        onConfig.cloudAwareMerge = true
        var offConfig = onConfig
        offConfig.cloudAwareMerge = false

        func legacy(_ config: Config) -> ArtifactInputs {
            var stages = recordWithRetiredKeys(config).stages
            // recorded then only while on
            stages.removeValue(forKey: merge)
            if config.cloudAwareMerge { stages[alignment]?["cloudAwareMerge"] = "true" }
            return ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
        }

        let dir = NSTemporaryDirectory() + "artifact-inputs-legacy-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let cases: [(Config, Config, Set<ArtifactStage>)] = [
            (onConfig, onConfig, [.alignedMerge, .outliers, .output]),
            // no record from before the merge stage has the merge's version
            (offConfig, offConfig, [.alignedMerge, .outliers, .output]),
            (offConfig, onConfig, [.alignedMerge, .outliers, .output]),
            (onConfig, offConfig, [.alignedMerge, .outliers, .output]),
        ]
        for (written, now, expected) in cases {
            try legacy(written).save(toTempOutputPath: dir)
            let loaded = ArtifactInputs.load(fromTempOutputPath: dir)
            XCTAssertEqual(ArtifactInputs.current(from: now).staleStages(comparedTo: loaded),
                           expected,
                           "written with \(written.cloudAwareMerge), now \(now.cloudAwareMerge)")
        }
    }

    /// The cloud-aware stage's version is the merge's input while the stage is on, and
    /// nothing's while it is off: a record its first version wrote redoes the merges and
    /// keeps the alignment, and a merge made with it off is the one it always was.
    func testTheCloudAwareMergeVersionRedoesOnlyItsOwnMerges() {
        let merge = ArtifactStage.alignedMerge.rawValue
        var on = config()
        on.tripodHeadWasMoving = true
        on.cloudAwareMerge = true
        var stages = ArtifactInputs.current(from: on).stages
        stages[merge]?.removeValue(forKey: "cloudAwareMergeAlgorithmVersion")
        let firstVersion = ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
        XCTAssertEqual(ArtifactInputs.current(from: on).staleStages(comparedTo: firstVersion),
                       [.alignedMerge, .outliers, .output])

        var off = on
        off.cloudAwareMerge = false
        XCTAssertNil(ArtifactInputs.current(from: off).stages[merge]?["cloudAwareMergeAlgorithmVersion"])
        XCTAssertEqual(ArtifactInputs.current(from: off)
                         .staleStages(comparedTo: ArtifactInputs.current(from: off)), [])
    }

    /// A record written before the merges matched exposure has stale star and earth merges,
    /// and keeps its alignment.
    func testARecordWithoutTheMergeVersionRedoesBothMergesAndKeepsTheAlignment() {
        let merge = ArtifactStage.alignedMerge.rawValue
        var moving = config()
        moving.tripodHeadWasMoving = true
        for config in [config(), moving] {
            let now = ArtifactInputs.current(from: config)
            var stages = now.stages
            stages[merge]?.removeValue(forKey: "mergeAlgorithmVersion")
            let before = ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
            XCTAssertEqual(now.staleStages(comparedTo: before),
                           [.alignedMerge, .outliers, .output])
            XCTAssertTrue(now.earthMergeIsStale(comparedTo: before))
        }
    }

    /// Version 3 matched exposure on any window whose level moved, so its merges are redone once
    /// and the alignment is kept.
    func testAVersionThreeMergeIsRedoneAndKeepsTheAlignment() {
        let merge = ArtifactStage.alignedMerge.rawValue
        let now = ArtifactInputs.current(from: config())
        var stages = now.stages
        stages[merge]?["mergeAlgorithmVersion"] = "3"
        let before = ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
        XCTAssertEqual(now.staleStages(comparedTo: before), [.alignedMerge, .outliers, .output])
        XCTAssertTrue(now.earthMergeIsStale(comparedTo: before))
    }

    /// The star merge leaves warped ground out on the CPU and the GPU alike, so a stored merge
    /// recorded as made without that (a GPU merge, before its kernels read the mask) is rebuilt.
    func testTheStarMergesGroundHandlingIsTheMergeStagesInput() {
        let merge = ArtifactStage.alignedMerge.rawValue
        for useGPU in [false, true] {
            var on = config()
            on.useGPUForMerge = useGPU
            let now = ArtifactInputs.current(from: on)
            XCTAssertTrue(on.starMergeExcludesWarpedGround, "useGPUForMerge \(useGPU)")
            XCTAssertEqual(now.stages[merge]?["mergeExcludesWarpedGround"], "true")

            var stages = now.stages
            stages[merge]?["mergeExcludesWarpedGround"] = "false"
            let envelopeMade = ArtifactInputs(version: ArtifactInputs.currentVersion, stages: stages)
            XCTAssertEqual(now.staleStages(comparedTo: envelopeMade), [.alignedMerge, .outliers, .output])
            XCTAssertFalse(now.earthMergeIsStale(comparedTo: envelopeMade))

            var noHorizon = on
            noHorizon.horizonDetectionEnabled = false
            XCTAssertFalse(noHorizon.starMergeExcludesWarpedGround)
            XCTAssertNil(ArtifactInputs.current(from: noHorizon).stages[merge]?["mergeExcludesWarpedGround"])
        }
    }

    /// A fixed camera has no ground to align — the earth branch median merges the static
    /// neighbours and reads none of the earth settings — so the toggle cannot have changed
    /// anything that is on disk.
    func testEarthAlignmentDoesNotInvalidateAFixedCamera() {
        var base = config()
        base.tripodHeadWasMoving = false
        var after = base
        after.allowEarthAlignment.toggle()   // see the note in the moving case above

        let stale = ArtifactInputs.current(from: after)
            .staleStages(comparedTo: ArtifactInputs.current(from: base))
        XCTAssertTrue(stale.isEmpty, "got \(stale)")
    }

    /// Without horizon detection there is no ground layer, so the toggle is read by nothing,
    /// and a record that still holds it (written before it was left out) is not a change.
    func testEarthAlignmentIsNotRecordedWithoutHorizonDetection() {
        var on = config()
        on.tripodHeadWasMoving = true
        on.horizonDetectionEnabled = false
        on.allowEarthAlignment = true
        var off = on
        off.allowEarthAlignment = false

        let current = ArtifactInputs.current(from: off)
        XCTAssertEqual(current.staleStages(comparedTo: ArtifactInputs.current(from: on)), [])

        var stages = current.stages
        for stage in [ArtifactStage.alignment, .output] {
            XCTAssertNil(stages[stage.rawValue]?["allowEarthAlignment"])
            stages[stage.rawValue]?["allowEarthAlignment"] = "true"
        }
        let older = ArtifactInputs(version: current.version, stages: stages)
        XCTAssertEqual(current.staleStages(comparedTo: older), [])
    }

    /// The ground fit's lever is recorded only where a ground is fitted, so a bump — or
    /// the key first appearing, which is what every existing moving-camera record sees,
    /// once — re-aligns exactly those sequences, keeps their keypoints, and leaves every
    /// other sequence's alignment where it was.
    func testTheGroundFitVersionReachesOnlySequencesThatFitTheirGround() {
        let alignment = ArtifactStage.alignment.rawValue
        let key = "earthAlignmentAlgorithmVersion"

        var moving = config()
        moving.tripodHeadWasMoving = true
        let current = ArtifactInputs.current(from: moving)
        XCTAssertEqual(current.stages[alignment]?[key],
                       "\(ArtifactInputs.earthAlignmentAlgorithmVersion)")

        var stages = current.stages
        stages[alignment]?.removeValue(forKey: key)
        let fittedBeforeTheKey = ArtifactInputs(version: current.version, stages: stages)
        // the horizon consensus is carried along the ground those fits describe
        XCTAssertEqual(current.staleStages(comparedTo: fittedBeforeTheKey),
                       [.alignment, .horizonConsensus, .alignedMerge, .outliers, .output])

        var fixed = config()
        fixed.tripodHeadWasMoving = false
        var earthOff = moving
        earthOff.allowEarthAlignment = false
        var noHorizon = moving
        noHorizon.horizonDetectionEnabled = false
        for (name, other) in [("a fixed camera", fixed),
                              ("earth alignment off", earthOff),
                              ("horizon detection off", noHorizon)] {
            XCTAssertNil(ArtifactInputs.current(from: other).stages[alignment]?[key],
                         "\(name) fits no ground, so must not record the ground fit's version")
        }
    }

    func testSettingsFedToOutlierDetectionInvalidateIt() {
        var base = config()
        base.cleanMethod = .selective
        let mutations: [(String, (inout Config) -> Void)] = [
            ("detectionType",     { $0.detectionType = .excessive }),
            ("ignoreLowerPixels", { $0.ignoreLowerPixels = 200 }),
            ("numberFinalProcessingNeighborsNeeded",
                                  { $0.numberFinalProcessingNeighborsNeeded = 4 }),
            ("cleanMethod",       { $0.cleanMethod = .automatic(true) }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.contains(.outliers),
                          "changing \(name) must invalidate the outlier groups")
            XCTAssertTrue(stale.contains(.output),
                          "and the output with it, since the removal is painted from them")
            XCTAssertFalse(stale.contains(.alignment),
                           "but not the alignment: \(name) is read after the frames are " +
                           "aligned, and re-aligning for it would throw away the expensive " +
                           "half of the run for nothing")
        }
    }

    /// A clean method with no outliers writes no outlier group, so nothing about how they
    /// would have been detected can be stale.
    func testOutlierDetectionSettingsDoNotInvalidateAnAutomaticOnlyRun() {
        var base = config()
        base.cleanMethod = .automatic(false)
        var after = base
        after.detectionType = .excessive
        after.ignoreLowerPixels = 200

        let stale = ArtifactInputs.current(from: after)
            .staleStages(comparedTo: ArtifactInputs.current(from: base))
        XCTAssertTrue(stale.isEmpty, "got \(stale)")
    }

    /// The last stage.  These change how the finished frame is painted and nothing
    /// upstream of it, so the alignment — hours of work on a long sequence — must survive.
    func testSettingsFedToTheOutputInvalidateOnlyTheOutput() {
        let base = config()
        let mutations: [(String, (inout Config) -> Void)] = [
            ("outlierGroupPaintBorderPixels",
               { $0.outlierGroupPaintBorderPixels = 40 }),
            ("outlierGroupPaintBorderInnerWallPixels",
               { $0.outlierGroupPaintBorderInnerWallPixels = 9 }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertEqual(stale, [.output],
                           "changing \(name) must redo the merge and keep everything " +
                           "that fed it (got \(stale))")
        }
    }

    /// `pixelReplacementOverrides` is a dictionary, and an unordered one recorded two ways
    /// would invalidate the output every run for a sequence that had not changed at all.
    func testTheSameOverridesRecordTheSameWayWhateverOrderTheyWereBuiltIn() {
        var one = config()
        one.pixelReplacementOverrides = [1: .selective, 7: .automatic(true), 3: .automatic(false)]
        var two = config()
        two.pixelReplacementOverrides = [3: .automatic(false), 1: .selective, 7: .automatic(true)]

        XCTAssertEqual(ArtifactInputs.current(from: one).stages,
                       ArtifactInputs.current(from: two).stages)
    }

    // MARK: - per-frame overrides

    /// Each map is compared frame by frame, under the stages that record it, and no longer
    /// makes a stage stale for the whole sequence.
    func testAnOverrideIsReportedForItsFrameAndNotAsAStaleStage() {
        var base = config()
        base.tripodHeadWasMoving = false
        base.pixelReplacementOverrides = [1: .dirty]
        let cases: [(String, [ArtifactStage: Set<Int>], (inout Config) -> Void)] = [
            ("clean method added", [.output: [4]],
             { $0.pixelReplacementOverrides[4] = .automatic(true) }),
            ("clean method removed", [.output: [1]], { $0.pixelReplacementOverrides = [:] }),
            ("static count", [.alignedMerge: [3]], { $0.staticNeighborFrameOverrides = [3: 4] }),
            ("aligned count", [.mergedHorizon: [3], .alignment: [3]],
             { $0.alignedNeighborFrameOverrides = [3: 4] }),
        ]
        let stored = ArtifactInputs.current(from: base)
        for (name, expected, mutate) in cases {
            var after = base
            mutate(&after)
            let current = ArtifactInputs.current(from: after)
            XCTAssertEqual(current.changedOverrideFrames(comparedTo: stored), expected, name)
            XCTAssertEqual(current.staleStages(comparedTo: stored), [], name)
        }
    }

    /// A record written by the release before this one, with the same maps.
    func testARecordWithEqualOverrideMapsIsNotStale() throws {
        var c = config()
        c.tripodHeadWasMoving = false
        c.pixelReplacementOverrides = [4: .selective, 2: .automatic(false)]
        c.staticNeighborFrameOverrides = [3: 4]
        c.alignedNeighborFrameOverrides = [5: 6]
        let current = ArtifactInputs.current(from: c)
        XCTAssertEqual(current.stages[ArtifactStage.output.rawValue]?["pixelReplacementOverrides"],
                       "[2:automatic(false),4:selective]", "the recorded form has not changed")
        defer { tearDownPath(c.tempOutputPath) }
        try current.save(toTempOutputPath: c.tempOutputPath)
        let loaded = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath))
        XCTAssertEqual(current.differences(from: loaded), [:])
        XCTAssertEqual(current.changedOverrideFrames(comparedTo: loaded), [:])
    }

    /// Two frames' settings that cannot be told apart from the record leave nothing to narrow
    /// to, so the stage is rebuilt whole.
    func testAnUnreadableOverrideMapStillMakesTheStageStale() {
        let current = ArtifactInputs.current(from: config())
        var stages = current.stages
        stages[ArtifactStage.output.rawValue]?["pixelReplacementOverrides"] = "garbled"
        let stored = ArtifactInputs(version: current.version, stages: stages)
        XCTAssertEqual(current.staleStages(comparedTo: stored), [.output])
        XCTAssertEqual(current.changedOverrideFrames(comparedTo: stored), [:])
    }

    // MARK: - outlier detection code and custom steps

    private func customConfig() -> Config {
        var c = config()
        c.cleanMethod = .selective
        c.detectionType = .custom
        return c
    }

    /// Never saved, so the user's own steps file is left alone.
    private func processor(_ source: AbstractBlobProcessor) -> CustomBlobProcessor {
        let ret = CustomBlobProcessor()
        ret.copySteps(from: source)
        return ret
    }

    private func record(_ inputs: ArtifactInputs,
                        withOutlierInput key: String,
                        setTo value: String?) -> ArtifactInputs {
        var stages = inputs.stages
        stages[ArtifactStage.outliers.rawValue]?[key] = value
        return ArtifactInputs(version: inputs.version, stages: stages)
    }

    func testChangingACustomStepInvalidatesTheOutliersAndNothingBeforeThem() {
        let c = customConfig()
        let custom = processor(MildBlobProcessor())
        let before = ArtifactInputs.current(from: c, customProcessor: custom)
        func stale() -> Set<ArtifactStage> {
            ArtifactInputs.current(from: c, customProcessor: custom).staleStages(comparedTo: before)
        }
        XCTAssertEqual(stale(), [])
        XCTAssertEqual(ArtifactInputs.current(from: c, customProcessor: processor(MildBlobProcessor()))
                         .staleStages(comparedTo: before), [],
                       "the same steps in another processor record the same")

        // different steps
        custom.copySteps(from: StrongBlobProcessor())
        XCTAssertEqual(stale(), [.outliers, .output])

        // one parameter of one step
        custom.copySteps(from: MildBlobProcessor())
        guard let index = custom.steps.firstIndex(where: {
                  if case .smallBlobRemover = $0 { true } else { false }
              }),
              case .smallBlobRemover(let args) = custom.steps[index]
        else { return XCTFail("no small blob remover to edit") }
        custom.steps[index] = .smallBlobRemover(.init(minBlobSize: args.minBlobSize + 1,
                                                      intensityFloor: args.intensityFloor))
        XCTAssertEqual(stale(), [.outliers, .output])

        // a disabled flag, and clearing it again
        custom.copySteps(from: MildBlobProcessor())
        custom.setDisabled(true, atIndex: index)
        XCTAssertEqual(stale(), [.outliers, .output])
        custom.setDisabled(false, atIndex: index)
        XCTAssertEqual(stale(), [])
    }

    func testTheCustomStepsAreRecordedOnlyForTheCustomType() {
        var c = customConfig()
        c.detectionType = .strong
        let before = ArtifactInputs.current(from: c, customProcessor: processor(MildBlobProcessor()))
        XCTAssertNil(before.stages[ArtifactStage.outliers.rawValue]?["customStepsDigest"])
        XCTAssertEqual(ArtifactInputs.current(from: c, customProcessor: processor(StrongBlobProcessor()))
                         .staleStages(comparedTo: before), [])
    }

    /// A record from an earlier version is rebuilt; one without the version key was made by
    /// version 1.  One without only the steps digest is not a change on that account.
    func testARecordFromAnEarlierOutlierVersionRebuildsTheOutliersAndOutputOnly() {
        for type in DetectionType.allCases {
            var c = customConfig()
            c.detectionType = type
            let current = ArtifactInputs.current(from: c, customProcessor: processor(MildBlobProcessor()))
            XCTAssertEqual(current.stages[ArtifactStage.outliers.rawValue]?["outlierAlgorithmVersion"],
                           "\(ArtifactInputs.outlierAlgorithmVersion)")
            for earlier in ["1", "2"] {
                let older = record(current, withOutlierInput: "outlierAlgorithmVersion", setTo: earlier)
                XCTAssertEqual(current.staleStages(comparedTo: older), [.outliers, .output], "\(type)")
            }
            var old = record(current, withOutlierInput: "outlierAlgorithmVersion", setTo: nil)
            old = record(old, withOutlierInput: "customStepsDigest", setTo: nil)
            XCTAssertEqual(current.staleStages(comparedTo: old), [.outliers, .output], "\(type)")
            let undigested = record(current, withOutlierInput: "customStepsDigest", setTo: nil)
            XCTAssertEqual(current.staleStages(comparedTo: undigested), [], "\(type)")
        }
    }

    /// A record without the custom steps' digest is still not stale for lacking it.
    func testARecordWithoutTheCustomStepsDigestStillMatches() {
        let c = customConfig()
        let current = ArtifactInputs.current(from: c, customProcessor: processor(MildBlobProcessor()))
        let old = record(current, withOutlierInput: "customStepsDigest", setTo: nil)
        XCTAssertEqual(current.staleStages(comparedTo: old), [])
    }

    /// The constant cannot be raised from a test, so the current record is edited to the raised value.
    func testRaisingTheOutlierVersionInvalidatesTheOutliersAndOutputOnly() {
        var c = customConfig()
        c.detectionType = .strong
        let current = ArtifactInputs.current(from: c)
        let raised = record(current, withOutlierInput: "outlierAlgorithmVersion",
                            setTo: "\(ArtifactInputs.outlierAlgorithmVersion + 1)")
        XCTAssertEqual(raised.staleStages(comparedTo: current), [.outliers, .output])

        let unversioned = record(current, withOutlierInput: "outlierAlgorithmVersion", setTo: nil)
        XCTAssertEqual(raised.staleStages(comparedTo: unversioned), [.outliers, .output],
                       "a record from before the key was made by version 1")
    }

    // MARK: - settings that must NOT invalidate

    /// Invalidating on these would discard good artifacts — and, through the keypoint
    /// cascade, hours of alignment — for a setting that cannot change what was produced.
    func testPerformanceAndDebugSettingsInvalidateNothing() {
        let base = config()
        let mutations: [(String, (inout Config) -> Void)] = [
            ("alignmentWriteDebugImages",  { $0.alignmentWriteDebugImages = true }),
            ("mergeStreamingThresholdMB",  { $0.mergeStreamingThresholdMB = 512 }),
            ("numberOfFramesToProcessConcurrently", { $0.numberOfFramesToProcessConcurrently = 4 }),
            ("maxConcurrentKeypointOps",   { $0.maxConcurrentKeypointOps = 2 }),
            ("keypointCacheMaxMB",         { $0.keypointCacheMaxMB = 64 }),
            ("maxMatMemoryFraction",       { $0.maxMatMemoryFraction = 0.5 }),
            ("keypointMemoryMultiplier",   { $0.keypointMemoryMultiplier = 12 }),
            ("writeFramePreviewFiles",     { $0.writeFramePreviewFiles = false }),
            // The answer to "redo the frames that were done differently?" is not itself a
            // difference — recording it would make every run that was told "no" look
            // changed to the run after it.
            ("reprocessOnSettingsChange",  { $0.reprocessOnSettingsChange = false }),
            // about the video made from the finished frames
            ("renderVideoAfterProcessing", { $0.renderVideoAfterProcessing = true }),
            ("outputResolution",           { $0.outputResolution = .p1080 }),
        ]
        for (name, mutate) in mutations {
            var after = base
            mutate(&after)
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.isEmpty,
                          "changing \(name) must not invalidate anything — it changes how " +
                          "the work is done or what it costs, not what comes out, and " +
                          "invalidating would throw away good artifacts (got \(stale))")
        }
    }

    /// The reference-horizon passes are moving-sequence only.
    func testReferenceHorizonSettingsDoNotInvalidateAStaticSequence() {
        var base = config()
        base.tripodHeadWasMoving = false
        var after = base
        after.referenceHorizonBrightnessRefinementSearchRadius = 250
        after.horizonSpikeMaxWidth = 99

        let stale = ArtifactInputs.current(from: after)
            .staleStages(comparedTo: ArtifactInputs.current(from: base))
        XCTAssertTrue(stale.isEmpty, "got \(stale)")
    }

    /// A static sequence's merged mask comes from the temporal median or from the per-frame
    /// vote, and the two give different masks, so switching between them — or changing how
    /// many frames the median is taken over — rebuilds it.
    func testTheStaticHorizonMethodInvalidatesTheMergedHorizon() {
        var base = config()
        base.tripodHeadWasMoving = false
        base.useTemporalStaticHorizon = true

        var voted = base
        voted.useTemporalStaticHorizon = false
        XCTAssertTrue(ArtifactInputs.current(from: voted)
                        .staleStages(comparedTo: ArtifactInputs.current(from: base))
                        .contains(.mergedHorizon))

        var fewer = base
        fewer.temporalHorizonSampleCount = 12
        let stale = ArtifactInputs.current(from: fewer)
            .staleStages(comparedTo: ArtifactInputs.current(from: base))
        XCTAssertTrue(stale.contains(.mergedHorizon))
        XCTAssertFalse(stale.contains(.horizon), "no per-frame mask is involved either way")
    }

    /// Where the merge never runs — a moving sequence, or a static one with a painted
    /// reference — the method is not an input, and recording it there would throw away a
    /// sequence's alignment over a mask nothing reads.
    func testTheStaticHorizonMethodIsNotAnInputWhereTheMergeDoesNotUseIt() {
        for moving in [true, false] {
            var base = config()
            base.tripodHeadWasMoving = moving
            base.hasStaticReferenceHorizon = !moving
            var after = base
            after.useTemporalStaticHorizon.toggle()
            after.temporalHorizonSampleCount = 7
            let stale = ArtifactInputs.current(from: after)
                .staleStages(comparedTo: ArtifactInputs.current(from: base))
            XCTAssertTrue(stale.isEmpty, "moving \(moving): got \(stale)")
        }
    }

    /// A record written before the temporal method existed has no key for it, so the one
    /// static merged mask it describes — the per-frame vote's — is rebuilt once, by the method
    /// that replaced it.
    func testAStaticRecordFromBeforeTheTemporalMethodRebuildsItsMergedHorizon() {
        var c = config()
        c.tripodHeadWasMoving = false
        let current = ArtifactInputs.current(from: c)
        var stages = current.stages
        var merged = stages[ArtifactStage.mergedHorizon.rawValue] ?? [:]
        merged["useTemporalStaticHorizon"] = nil
        merged["temporalHorizonSampleCount"] = nil
        merged["temporalHorizonAlgorithmVersion"] = nil
        stages[ArtifactStage.mergedHorizon.rawValue] = merged
        let older = ArtifactInputs(version: current.version, stages: stages)

        let stale = current.staleStages(comparedTo: older)
        XCTAssertTrue(stale.contains(.mergedHorizon))
        XCTAssertFalse(stale.contains(.horizon))
    }

    // MARK: - what a missing or foreign record means

    /// Every sequence anyone already has temp files for is in this state. Treating "I
    /// cannot tell" as "everything is stale" would make upgrading star reprocess all of
    /// them, which is far worse than continuing to behave as it does today.
    func testNoStoredRecordInvalidatesNothing() {
        let stale = ArtifactInputs.current(from: config()).staleStages(comparedTo: nil)
        XCTAssertTrue(stale.isEmpty)
    }

    func testARecordFromADifferentVersionInvalidatesNothing() {
        let c = config()
        let current = ArtifactInputs.current(from: c)
        var changed = c
        changed.alignmentMaxKeypoints = 9999
        let foreign = ArtifactInputs(version: ArtifactInputs.currentVersion + 1,
                                     stages: ArtifactInputs.current(from: changed).stages)

        XCTAssertTrue(current.staleStages(comparedTo: foreign).isEmpty,
                      "a format difference is not evidence of a settings change")
    }

    /// A stage absent from an older record is not evidence of a change either.
    func testAStageMissingFromTheStoredRecordInvalidatesNothing() {
        let c = config()
        let current = ArtifactInputs.current(from: c)
        let partial = ArtifactInputs(stages: [
            ArtifactStage.horizon.rawValue: current.stages[ArtifactStage.horizon.rawValue]!
        ])
        XCTAssertTrue(current.staleStages(comparedTo: partial).isEmpty)
    }

    func testAnUnchangedConfigInvalidatesNothing() {
        let c = config()
        let a = ArtifactInputs.current(from: c)
        let b = ArtifactInputs.current(from: c)
        XCTAssertEqual(a, b)
        XCTAssertTrue(a.staleStages(comparedTo: b).isEmpty)
    }

    // MARK: - reporting

    /// A run about to discard alignment should be able to say which setting caused it,
    /// which is the whole reason this records values rather than a hash.
    func testDifferencesNameTheSettingAndBothValues() {
        var before = config()
        before.alignmentMaxKeypoints = 2000
        var after = before
        after.alignmentMaxKeypoints = 3000

        let differences = ArtifactInputs.current(from: after)
            .differences(from: ArtifactInputs.current(from: before))

        XCTAssertEqual(differences[.keypoints], ["alignmentMaxKeypoints 2000 -> 3000"])
    }

    /// Because the input sets branch on mode, flipping one mode flag brings a dozen
    /// settings into the record at once — and the flag is the only one of them that
    /// explains anything. It has to be reported before the passengers, since the caller
    /// truncates the list.
    func testTheSettingThatMovedIsReportedBeforeTheOnesThatMerelyAppeared() {
        var before = config()
        before.tripodHeadWasMoving = true
        before.useReferenceHorizonBrightnessRefinement = false
        var after = before
        after.useReferenceHorizonBrightnessRefinement = true

        let changes = try? XCTUnwrap(ArtifactInputs.current(from: after)
                                       .differences(from: ArtifactInputs.current(from: before))[.mergedHorizon])
        let changes2 = changes ?? []

        XCTAssertGreaterThan(changes2.count, 1,
                             "precondition: turning refinement on brings its settings " +
                             "into the record")
        XCTAssertEqual(changes2.first, "useReferenceHorizonBrightnessRefinement false -> true",
                       "the mode flag is the cause and must lead; everything after it " +
                       "only appeared because of it (got \(changes2))")
        for change in changes2.dropFirst() {
            XCTAssertTrue(change.contains("<unset> ->"),
                          "only newly-recorded settings should follow the cause: \(change)")
        }
    }

    // MARK: - persistence

    func testARecordRoundTripsThroughDisk() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }

        let written = ArtifactInputs.current(from: c)
        try written.save(toTempOutputPath: c.tempOutputPath)

        let read = try XCTUnwrap(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath))
        XCTAssertEqual(read, written)
        XCTAssertTrue(written.staleStages(comparedTo: read).isEmpty)
    }

    func testSavingCreatesTheTempDirectoryIfItIsNotThereYet() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: c.tempOutputPath))

        try ArtifactInputs.current(from: c).save(toTempOutputPath: c.tempOutputPath)

        XCTAssertTrue(FileManager.default.fileExists(
                        atPath: ArtifactInputs.filename(inTempOutputPath: c.tempOutputPath)))
    }

    func testLoadingReturnsNilRatherThanThrowingOnGarbage() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }
        StarCore.mkdir(c.tempOutputPath)
        try Data("not json".utf8).write(
          to: URL(fileURLWithPath: ArtifactInputs.filename(inTempOutputPath: c.tempOutputPath)))

        XCTAssertNil(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath),
                     "an unreadable record means the same as an absent one; failing the " +
                     "run over it would be worse than not invalidating")
    }

    func testLoadingReturnsNilWhenThereIsNoFile() {
        XCTAssertNil(ArtifactInputs.load(fromTempOutputPath: config().tempOutputPath))
    }

    /// Saving twice must replace rather than append or fail.
    func testSavingOverAnExistingRecordReplacesIt() throws {
        let c = config()
        defer { tearDownPath(c.tempOutputPath) }
        try ArtifactInputs.current(from: c).save(toTempOutputPath: c.tempOutputPath)

        var changed = c
        changed.alignmentMaxKeypoints = 4321
        let second = ArtifactInputs.current(from: changed)
        try second.save(toTempOutputPath: c.tempOutputPath)

        XCTAssertEqual(ArtifactInputs.load(fromTempOutputPath: c.tempOutputPath), second)
    }

    // MARK: - value formatting

    /// Values are compared as strings, so a Double that arrives via different arithmetic
    /// must not record two ways. This is the pattern `quantizedKeypointDivisor` exists to
    /// avoid in the keypoint filename, for the same reason.
    func testADoubleThatArrivesByDifferentArithmeticRecordsIdentically() {
        var a = config()
        a.pixelThreshold = 1.2
        var b = a
        b.pixelThreshold = 0.4 + 0.8   // 1.2000000000000002 in binary floating point

        XCTAssertNotEqual(0.4 + 0.8, 1.2, "precondition: these really do differ as Doubles")
        XCTAssertTrue(ArtifactInputs.current(from: b)
                        .staleStages(comparedTo: ArtifactInputs.current(from: a)).isEmpty,
                      "recording at %.10g means float representation noise cannot look " +
                      "like a settings change and rebuild the whole sequence")
    }

    /// Dictionaries have no order, so the recorded form has to impose one.
    func testOverrideMapsRecordTheSameWhateverTheInsertionOrder() {
        var a = config()
        a.staticNeighborFrameOverrides = [:]
        a.staticNeighborFrameOverrides[7] = 2
        a.staticNeighborFrameOverrides[1] = 4
        var b = config()
        b.tempOutputPath = a.tempOutputPath
        b.staticNeighborFrameOverrides = [:]
        b.staticNeighborFrameOverrides[1] = 4
        b.staticNeighborFrameOverrides[7] = 2

        XCTAssertEqual(ArtifactInputs.current(from: a), ArtifactInputs.current(from: b))
    }

    /// Every recorded value must be a real reading of the config, not a default that
    /// happens to match. A stage recording nothing would silently never invalidate.
    func testEveryStageRecordsAtLeastOneSetting() {
        let inputs = ArtifactInputs.current(from: config())
        for stage in ArtifactStage.allCases {
            let recorded = inputs.stages[stage.rawValue]
            XCTAssertNotNil(recorded, "\(stage) records nothing at all")
            XCTAssertFalse(recorded?.isEmpty ?? true, "\(stage) records an empty set")
        }
    }
}
