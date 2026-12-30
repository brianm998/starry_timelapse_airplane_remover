import XCTest
@testable import StarCore

/// Every stored property of `Config` has to be classified: either `ArtifactInputs.current(from:)`
/// records it, so that changing it rebuilds the stages it affects, or `notRecorded` below says
/// why not.  Without this a new setting that is in neither leaves stale results behind without a
/// word.
///
/// Recorded is found by experiment, not by name: change the one setting and see whether the
/// record moves, under a few base configurations, since `ArtifactInputs` records a setting only
/// in the modes that read it.  The properties come from `Mirror`, as in `ConfigRoundTripTests`,
/// so a new one is covered without touching this file, and fails until somebody classifies it.
final class ConfigStageClassificationTests: XCTestCase {

    /// Why a setting is not in `ArtifactInputs`.
    private enum Reason {
        /// Where files are read from or written to.
        case location
        /// Changes speed, memory or concurrency, never what a stage produces.
        case costOnly
        /// About the video made from the finished frames, which no stage caches, or about what
        /// is done with the files after it.
        case videoEncoding
        /// Which files are written beside the ones the stages reuse, how big the previews
        /// are, or what is logged.
        case extraFiles
        /// What the run or a client is doing, not how a stage computes.
        case runState
        /// A fact read from the source frames, not chosen.
        case sourceFact
        /// It CAN change what a stage produces and is not recorded: a known gap, listed here
        /// so it stays visible.  Recording it fails this test until the entry is removed.
        case unrecordedGap(String)
    }

    private static let notRecorded: [String: Reason] = [
        "outputPath": .location,
        "tempOutputPath": .location,
        "imageSequenceDirname": .location,
        "imageSequencePath": .location,
        "finalOutputDir": .location,
        "starVersion": .location,                // names the output dir

        "useGPUForMerge": .costOnly,             // the same merge on another processor
        "bandLimitedEarthMerge": .costOnly,      // identical final frames
        "maxMatMemoryFraction": .costOnly,
        "keypointMemoryMultiplier": .costOnly,
        "maxConcurrentKeypointOps": .costOnly,
        "keypointCacheMaxMB": .costOnly,
        "outlierMemoryMultiplier": .costOnly,
        "mergeMemoryMultiplier": .costOnly,
        "horizonMemoryMultiplier": .costOnly,
        "horizonReservationFloorMB": .costOnly,
        "numberOfFramesToProcessConcurrently": .costOnly,
        "resourceProfile": .costOnly,
        "resourceAutoTune": .costOnly,
        "customResources": .costOnly,
        "mergeStreamingThresholdMB": .costOnly,  // bit identical either way
        "mergeLoadConcurrency": .costOnly,
        "linearConnectorSeedConcurrency": .costOnly,

        "frameRate": .videoEncoding,
        "codec": .videoEncoding,
        "encoder": .videoEncoding,
        "pixelFormat": .videoEncoding,
        "muxer": .videoEncoding,
        "outputResolution": .videoEncoding,
        "renderVideoAfterProcessing": .videoEncoding,
        "hasAudio": .videoEncoding,
        "sourceVideoPath": .videoEncoding,       // read by the cleanup after a render
        "videoColorSpace": .videoEncoding,       // facts about the source, carried by a render
        "videoColorPrimaries": .videoEncoding,
        "videoColorTransfer": .videoEncoding,
        "videoColorRange": .videoEncoding,

        "writeOutlierGroupFiles": .extraFiles,
        "writeOutlierClassificationValues": .extraFiles,
        "writeFramePreviewFiles": .extraFiles,
        "writeFrameProcessedPreviewFiles": .extraFiles,
        "writeFrameThumbnailFiles": .extraFiles,
        "writeOutputFiles": .extraFiles,
        "previewWidth": .extraFiles,
        "previewHeight": .extraFiles,
        "thumbnailWidth": .extraFiles,
        "thumbnailHeight": .extraFiles,
        "alignmentWriteDebugImages": .extraFiles,
        "progressBarLength": .extraFiles,

        "reprocessOnSettingsChange": .runState,  // whether to act on the record at all
        "intermediateDataDeleted": .runState,
        "startupHorizonFrameIndices": .runState,
        "startupHorizonFramePosition": .runState,
        "keypointDivisorWasChosen": .runState,   // the divisor itself is recorded

        "supportedImageFileTypes": .sourceFact,  // the input frames are fingerprinted
        "imageWidth": .sourceFact,
        "imageHeight": .sourceFact,
        "imageBytesPerPixel": .sourceFact,

        "useGPUForSIFT": .unrecordedGap("keypoints: a separate port of SIFT, not OpenCV's"),
        "useGPUForAKAZE": .unrecordedGap("keypoints: a separate port of AKAZE, not OpenCV's"),
    ]

    /// Static and moving, automatic and selective: between them
    /// every branch that decides which settings `ArtifactInputs` records.
    private static func baseConfigs() -> [Config] {
        var bases: [Config] = []
        for moving in [false, true] {
            for cleanMethod in [CleanMethod.automatic(false), .selective] {
                var config = Config()
                config.tripodHeadWasMoving = moving
                config.cleanMethod = cleanMethod
                bases.append(config)
            }
        }
        return bases
    }

    func testEveryStoredPropertyIsClassified() throws {
        let names = ConfigRoundTripTests.propertiesByName(of: Config()).keys.sorted()
        var recorded: Set<String> = []
        var changed: Set<String> = []

        for base in Self.baseConfigs() {
            guard case .object(let encoded) = try JSONValue(encoding: base) else {
                return XCTFail("a Config did not encode as a JSON object")
            }
            let mutated = try ConfigRoundTripTests.mutatedEncoding(of: base)
            let before = try Self.decode(encoded)
            let beforeInputs = ArtifactInputs.current(from: before).stages
            let beforeProperties = ConfigRoundTripTests.propertiesByName(of: before)

            for name in names {
                var one = encoded
                one[name] = mutated[name]
                let after = try Self.decode(one)
                if ConfigRoundTripTests.propertiesByName(of: after)[name] != beforeProperties[name] {
                    changed.insert(name)
                }
                if ArtifactInputs.current(from: after).stages != beforeInputs {
                    recorded.insert(name)
                }
            }
        }

        for name in names {
            // otherwise "the record did not move" would say nothing about the setting
            XCTAssertTrue(changed.contains(name),
                          "Config.\(name) was never actually changed by this test: check that "
                          + "Config.init(from:) decodes it, or give it an alternate in "
                          + "ConfigRoundTripTests.alternates()")
            let listed = Self.notRecorded[name] != nil
            XCTAssertTrue(recorded.contains(name) || listed,
                          "Config.\(name) is not classified. Say which stage it affects by "
                          + "recording it in ArtifactInputs.current(from:) "
                          + "(ArtifactInputs.swift), or why it affects none by adding it to "
                          + "ConfigStageClassificationTests.notRecorded")
            XCTAssertFalse(recorded.contains(name) && listed,
                           "Config.\(name) is recorded by ArtifactInputs.current(from:) and also "
                           + "in ConfigStageClassificationTests.notRecorded: remove it from "
                           + "that table")
        }
        for name in Self.notRecorded.keys.sorted() {
            XCTAssertTrue(names.contains(name),
                          "ConfigStageClassificationTests.notRecorded names \(name), which is "
                          + "not a stored property of Config")
        }
    }

    /// Through JSON, as a saved config is, ignoring this process's STAR_USE_GPU_FOR_MERGE.
    private static func decode(_ json: [String: JSONValue]) throws -> Config {
        let decoder = JSONDecoder()
        decoder.userInfo[Config.environmentUserInfoKey] = [String: String]()
        return try decoder.decode(Config.self, from: try JSONEncoder().encode(json))
    }
}
