import XCTest
import StarCore
import StarDaemonMessages
@testable import StardLib

/// `Session.InspectConfig`, `Cleanup.Estimate` and `Cleanup.Run` on a temp tree laid out the way a video run leaves it.
final class CleanupHandlersTests: XCTestCase {

    private let fm = FileManager.default
    private var scratch = ""
    private let frames = ["image_0001.tiff", "image_0002.tiff"]

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("star-cleanup-handlers-" + UUID().uuidString).path
        try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: scratch) }

    private func write(_ path: String) throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
    }

    private func makeTree(fromVideo: Bool = true) throws -> (config: Config, configPath: String, rendered: RunCleanup.Rendered, video: String) {
        let video = "\(scratch)/clip.mov"
        let framesDir = "\(scratch)/clip"
        var config = Config(outputPath: scratch, imageSequenceName: "clip", imageSequencePath: scratch,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        if fromVideo {
            config.set(videoInfo: VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores,
                                            pixelFormat: .yuv422p10le, muxer: .mov, hasAudio: false, sourcePath: video))
        }
        try write(video)
        for name in frames { try write("\(framesDir)/\(name)") }
        if fromVideo {
            FrameExtractionSidecar(videoPath: video, videoSize: 1, videoModified: 0, frameCount: frames.count,
                                   countIsExact: true, digits: 4, format: .tiff16, accessKind: .seekable,
                                   complete: true).write(inFolder: framesDir)
        }
        for name in frames { try write("\(config.outputSequenceDirname)/\(name)") }
        try write("\(config.tempOutputPath)/keypoints/0")
        let configPath = "\(config.tempOutputPath)/config.json"
        try config.writeJson(named: configPath, overwrite: true)
        let output = "\(scratch)/clip-out.mov"
        try write(output)
        return (config, configPath, RunCleanup.Rendered(videoPath: output, sourceFilenames: frames.map { "\(framesDir)/\($0)" }), video)
    }

    func testAConfigThatWasNotCleanedUpInspectsAsIntact() throws {
        let tree = try makeTree()
        let answer = try CleanupHandlers.inspect(configPath: tree.configPath)
        XCTAssertFalse(answer.intermediateDataDeleted)
        XCTAssertFalse(answer.framesMissing)
        XCTAssertEqual(answer.sourceVideoPath, tree.video)
    }

    func testTheEstimateIsWhatRunFrees() throws {
        let tree = try makeTree()

        let estimate = CleanupHandlers.estimate(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        let run = CleanupHandlers.perform(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertGreaterThan(estimate.bytes, 0)
        XCTAssertTrue(estimate.removesFrames)
        XCTAssertEqual(run.bytesFreed, estimate.bytes)
        XCTAssertEqual(run.error, "")
        XCTAssertTrue(run.removedFrames)
        XCTAssertFalse(fm.fileExists(atPath: "\(scratch)/clip"), "the extracted frames")
        XCTAssertTrue(fm.fileExists(atPath: tree.video))
        XCTAssertTrue(fm.fileExists(atPath: tree.rendered.videoPath))
    }

    func testRunMarksTheConfigAndInspectThenSaysTheFramesAreGone() throws {
        let tree = try makeTree()
        _ = CleanupHandlers.perform(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        let answer = try CleanupHandlers.inspect(configPath: tree.configPath)

        XCTAssertTrue(answer.intermediateDataDeleted)
        XCTAssertTrue(answer.framesMissing)
        XCTAssertEqual(answer.sequenceName, "clip")
        XCTAssertTrue(answer.sourceVideoExists)
    }

    #if !os(Windows)
    func testAFailedDeletionStillMarksTheConfig() throws {
        try XCTSkipIf(getuid() == 0, "root can delete from a read-only folder")
        let tree = try makeTree()
        let outputDir = tree.config.outputSequenceDirname
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outputDir)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outputDir) }

        let run = CleanupHandlers.perform(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertFalse(run.error.isEmpty)
        XCTAssertFalse(run.removedFrames)
        XCTAssertTrue(try CleanupHandlers.inspect(configPath: tree.configPath).intermediateDataDeleted)
    }
    #endif

    func testAnImageSequenceKeepsItsFramesAndIsNotMissingThem() throws {
        let tree = try makeTree(fromVideo: false)
        let run = CleanupHandlers.perform(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        let answer = try CleanupHandlers.inspect(configPath: tree.configPath)

        XCTAssertFalse(run.removedFrames)
        XCTAssertTrue(answer.intermediateDataDeleted)
        XCTAssertFalse(answer.framesMissing, "its images are still there, so it opens")
        XCTAssertTrue(fm.fileExists(atPath: "\(scratch)/clip/\(frames[0])"))
    }

    func testNoVideoPathPlansOnlyTheWorkingFiles() throws {
        let tree = try makeTree()
        XCTAssertNil(CleanupHandlers.rendered(videoPath: "", filenames: frames, lastExport: "/x.mov"))
        let estimate = CleanupHandlers.estimate(config: tree.config, configPath: tree.configPath, rendered: nil)
        XCTAssertFalse(estimate.removesFrames)
        XCTAssertEqual(estimate.bytes, 1, "keypoints/0 only")
    }

    func testAPathThisSessionNeverExportedRemovesNoFrames() throws {
        let tree = try makeTree()
        for last in [nil, "\(scratch)/other.mov"] as [String?] {
            let planned = CleanupHandlers.rendered(videoPath: tree.rendered.videoPath, filenames: frames, lastExport: last)
            XCTAssertNil(planned)
            XCTAssertFalse(CleanupHandlers.estimate(config: tree.config, configPath: tree.configPath, rendered: planned).removesFrames)
        }
        let run = CleanupHandlers.perform(config: tree.config, configPath: tree.configPath,
                                          rendered: CleanupHandlers.rendered(videoPath: tree.rendered.videoPath, filenames: frames, lastExport: nil))
        XCTAssertFalse(run.removedFrames)
        for name in frames { XCTAssertTrue(fm.fileExists(atPath: "\(scratch)/clip/\(name)")) }
    }

    func testTheLastSuccessfulExportStillTakesTheFrames() throws {
        let tree = try makeTree()
        let path = tree.rendered.videoPath
        let spelled = "\(scratch)/./sub/../clip-out.mov"
        let planned = CleanupHandlers.rendered(videoPath: spelled, filenames: frames,
                                               lastExport: URL(fileURLWithPath: path).standardizedFileURL.path)
        XCTAssertNotNil(planned)
        XCTAssertTrue(CleanupHandlers.estimate(config: tree.config, configPath: tree.configPath, rendered: planned).removesFrames)
        XCTAssertTrue(CleanupHandlers.perform(config: tree.config, configPath: tree.configPath, rendered: planned).removedFrames)
    }

    func testCleanupIsRefusedWhileAnExportRuns() {
        XCTAssertNil(CleanupHandlers.refusal(exportsRunning: 0))
        XCTAssertNotNil(CleanupHandlers.refusal(exportsRunning: 1))
    }

    func testTheMarkTravelsOverTheWire() {
        var config = Config()
        config.intermediateDataDeleted = true
        let wire = Mapping.protoConfig(config)
        XCTAssertTrue(wire.intermediateDataDeleted)
        var back = Config()
        Mapping.applyExpertConfig(&back, from: wire)
        XCTAssertTrue(back.intermediateDataDeleted)
        XCTAssertFalse(Mapping.protoConfig(Config()).intermediateDataDeleted)
    }
}
