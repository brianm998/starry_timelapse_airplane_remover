import XCTest
@testable import StarCore
@testable import star

/// What the cli deletes once a run is over: `cleanUpAfterRun`, the step `run()` takes after the render.
/// `StarCoreTests.RunCleanupTests` covers what `RunCleanup` itself will and will not delete.
final class RunCleanupAfterRunTests: XCTestCase {

    private var scratch: String!
    private let fm = FileManager.default
    private var config: Config!
    private var framesDir: String { "\(scratch!)/clip" }
    private var configPath: String { "\(config.tempOutputPath)/config.json" }
    private var rendered: RunCleanup.Rendered {
        RunCleanup.Rendered(videoPath: "\(scratch!)/out.mov", sourceFilenames: ["\(framesDir)/image_0001.tiff"])
    }

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("star-after-run-tests-" + UUID().uuidString).path
        config = Config(outputPath: scratch, imageSequenceName: "clip", imageSequencePath: scratch,
                        writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                        writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.set(videoInfo: VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores, pixelFormat: .yuv422p10le,
                                        muxer: .mov, hasAudio: false, sourcePath: "\(scratch!)/clip.mov"))
        for path in ["\(scratch!)/clip.mov", rendered.videoPath, "\(framesDir)/image_0001.tiff",
                     "\(config.outputSequenceDirname)/image_0001.tiff", "\(config.tempOutputPath)/keypoints/0", configPath]
        {
            try fm.createDirectory(atPath: path.pathDeletingLastComponent, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        }
        try config.writeJson(named: configPath, overwrite: true)
        FrameExtractionSidecar(videoPath: "\(scratch!)/clip.mov", videoSize: 1, videoModified: 0, frameCount: 1,
                               countIsExact: true, digits: 4, format: .tiff16, accessKind: .seekable,
                               complete: true).write(inFolder: framesDir)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: scratch)
    }

    private func cleanUp(keepTempFiles: Bool = false, frameErrors: [String] = [],
                         rendered: RunCleanup.Rendered?, lastFrameIndex: Int? = nil) async -> Bool {
        await cleanUpAfterRun(config: config, configPath: configPath, keepTempFiles: keepTempFiles,
                              frameErrors: frameErrors, rendered: rendered,
                              coveredLastFrame: runCoversLastFrame(lastFrameIndex: lastFrameIndex, frameCount: 10))
    }

    private var framesAndOutputExist: Bool {
        fm.fileExists(atPath: "\(framesDir)/image_0001.tiff")
          && fm.fileExists(atPath: "\(config.outputSequenceDirname)/image_0001.tiff")
    }

    private var tempWorkingFilesExist: Bool {
        fm.fileExists(atPath: "\(config.tempOutputPath)/keypoints/0")
    }

    func testARenderedVideoRunDeletesEverythingButTheConfigAndTheVideos() async {
        let removed = await cleanUp(rendered: rendered)

        XCTAssertTrue(removed)
        XCTAssertFalse(fm.fileExists(atPath: framesDir))
        XCTAssertFalse(fm.fileExists(atPath: config.outputSequenceDirname))
        XCTAssertFalse(tempWorkingFilesExist)
        XCTAssertTrue(fm.fileExists(atPath: configPath))
        XCTAssertTrue(fm.fileExists(atPath: "\(scratch!)/clip.mov"))
        XCTAssertTrue(fm.fileExists(atPath: rendered.videoPath))
        XCTAssertTrue(marked, "the kept config says the intermediate data is gone")
    }

    private var marked: Bool {
        (try? Config.read(fromJsonFilename: configPath))?.intermediateDataDeleted ?? false
    }

    /// No `--render-video`, or a render that failed: the temp working files go, as they always have, and nothing else.
    func testWithNoRenderedVideoOnlyTheTempFilesGo() async {
        let removed = await cleanUp(rendered: nil)

        XCTAssertFalse(removed)
        XCTAssertTrue(framesAndOutputExist)
        XCTAssertFalse(tempWorkingFilesExist)
        XCTAssertTrue(fm.fileExists(atPath: configPath))
    }

    func testKeepTempFilesKeepsEverything() async {
        let removed = await cleanUp(keepTempFiles: true, rendered: rendered)

        XCTAssertFalse(removed)
        XCTAssertTrue(framesAndOutputExist)
        XCTAssertTrue(tempWorkingFilesExist)
    }

    #if !os(Windows)
    /// With output frames possibly left behind, the success message still has to say where they are.
    func testAFailedDeletionIsNotReportedAsRemovingTheFrames() async throws {
        try XCTSkipIf(getuid() == 0, "root can delete from a read-only folder")
        let outputDir = config.outputSequenceDirname
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outputDir)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outputDir) }

        let removed = await cleanUp(rendered: rendered)

        XCTAssertFalse(removed)
        XCTAssertTrue(fm.fileExists(atPath: "\(outputDir)/image_0001.tiff"))
        XCTAssertFalse(tempWorkingFilesExist, "the rest is still deleted")
        XCTAssertTrue(marked, "a partial cleanup is still recorded")
    }
    #endif

    /// `--last-frame` with `--render-video`: the run is not done with the sequence, so nothing is cleaned up.
    func testAVideoThatLeftFramesOutKeepsEverything() async {
        let partial = RunCleanup.Rendered(videoPath: rendered.videoPath, sourceFilenames: rendered.sourceFilenames,
                                          missingFrames: 1)

        let removed = await cleanUp(rendered: partial)

        XCTAssertFalse(removed)
        XCTAssertTrue(framesAndOutputExist)
        XCTAssertTrue(tempWorkingFilesExist)
        XCTAssertFalse(marked)
    }

    /// `--last-frame` short of the end: the full run that follows needs the working files, with or without a video.
    func testAPartialRunKeepsTheWorkingFilesAndDoesNotMarkTheConfig() async {
        for video in [nil, rendered] {
            let removed = await cleanUp(rendered: video, lastFrameIndex: 8)

            XCTAssertFalse(removed)
            XCTAssertTrue(framesAndOutputExist)
            XCTAssertTrue(tempWorkingFilesExist)
            XCTAssertFalse(marked)
        }
    }

    func testALastFrameAtTheEndOfTheSequenceCleansUp() async {
        let removed = await cleanUp(rendered: rendered, lastFrameIndex: 9)

        XCTAssertTrue(removed)
        XCTAssertFalse(tempWorkingFilesExist)
        XCTAssertTrue(marked)
    }

    func testALastFramePastTheEndOfTheSequenceCleansUp() async {
        let removed = await cleanUp(rendered: nil, lastFrameIndex: 999)

        XCTAssertFalse(removed)
        XCTAssertFalse(tempWorkingFilesExist)
        XCTAssertTrue(marked)
    }

    func testFrameErrorsKeepEverything() async {
        let removed = await cleanUp(frameErrors: ["frame 1 failed"], rendered: rendered)

        XCTAssertFalse(removed)
        XCTAssertTrue(framesAndOutputExist)
        XCTAssertTrue(tempWorkingFilesExist)
    }
}
