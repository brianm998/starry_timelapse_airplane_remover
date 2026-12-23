import XCTest
import SwiftUI
import StarCore
// The app target is named `Star`, not `star`: see SequenceProgressTests.
@testable import Star

/// The question asked after a video render ("Delete the intermediate files?"), what Delete does, and what a sequence that was
/// cleaned up looks like when it is opened again.  The desktop client's `AppViewModel` prompt tests and `ReopenVerdictTest` say the same.
@MainActor
final class CleanupPromptTests: XCTestCase {

    private let fm = FileManager.default
    private var scratch = ""
    private let frames = ["image_0001.tiff", "image_0002.tiff", "image_0003.tiff"]

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("star-cleanup-prompt-" + UUID().uuidString).path
        try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: scratch)
    }

    // MARK: - the tree a run leaves

    private func write(_ path: String) throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
    }

    private struct Tree {
        var config: Config
        let video: String
        let framesDir: String
        let outputDir: String
        let tempDir: String
        let configPath: String
        let rendered: RunCleanup.Rendered
    }

    private func makeTree(fromVideo: Bool) throws -> Tree {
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
        let outputDir = config.outputSequenceDirname
        for name in frames { try write("\(outputDir)/\(name)") }
        let tempDir = config.tempOutputPath
        for file in ["keypoints/0", "aligned/0.tiff"] { try write("\(tempDir)/\(file)") }
        let configPath = "\(tempDir)/config.json"
        try config.writeJson(named: configPath, overwrite: true)
        let output = "\(scratch)/clip-out.mov"
        try write(output)
        return Tree(config: config, video: video, framesDir: framesDir, outputDir: outputDir, tempDir: tempDir,
                    configPath: configPath,
                    rendered: RunCleanup.Rendered(videoPath: output, sourceFilenames: frames.map { "\(framesDir)/\($0)" }))
    }

    private func model(for tree: Tree) -> (ImageSequenceViewModel, ConfigManager) {
        let manager = ConfigManager(configFilename: tree.configPath, config: tree.config)
        return (ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0), manager)
    }

    // MARK: - A1: the prompt carries the size, and Delete runs RunCleanup

    func testThePromptCarriesWhatDeletingWouldFree() throws {
        let tree = try makeTree(fromVideo: true)

        let prompt = try XCTUnwrap(IntermediateCleanup.prompt(config: tree.config, configPath: tree.configPath,
                                                              rendered: tree.rendered, skipped: false))

        // keypoints/0 and aligned/0.tiff, the three output frames and the three extracted ones with their record
        XCTAssertEqual(prompt.bytes, 2 + 3 + 3 + Int64(fm.fileSize(tree.framesDir + "/extraction.json")))
        XCTAssertTrue(prompt.removesFrames)
        XCTAssertEqual(prompt.videoPath, tree.rendered.videoPath)
        XCTAssertFalse(prompt.sizeText.isEmpty)
    }

    func testAnImageSequenceIsOfferedOnlyItsWorkingFiles() throws {
        let tree = try makeTree(fromVideo: false)

        let prompt = try XCTUnwrap(IntermediateCleanup.prompt(config: tree.config, configPath: tree.configPath,
                                                              rendered: tree.rendered, skipped: false))

        XCTAssertEqual(prompt.bytes, 2, "the images, input and output, are the user's")
        XCTAssertFalse(prompt.removesFrames)
    }

    func testDontAskAgainAsksNothing() throws {
        let tree = try makeTree(fromVideo: true)
        XCTAssertNil(IntermediateCleanup.prompt(config: tree.config, configPath: tree.configPath,
                                                rendered: tree.rendered, skipped: true))
    }

    func testDeleteRemovesThePlannedFilesAndMarksTheConfig() async throws {
        let tree = try makeTree(fromVideo: true)

        let outcome = await IntermediateCleanup.delete(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertNil(outcome.error)
        XCTAssertTrue(outcome.removedFrames)
        XCTAssertFalse(fm.fileExists(atPath: tree.framesDir), "the extracted frames")
        XCTAssertFalse(fm.fileExists(atPath: tree.outputDir), "the output frames")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.tempDir), ["config.json"])
        XCTAssertTrue(fm.fileExists(atPath: tree.video))
        XCTAssertTrue(fm.fileExists(atPath: tree.rendered.videoPath))
        let saved = try Config.read(fromJsonFilename: tree.configPath)
        XCTAssertTrue(saved.intermediateDataDeleted)
        XCTAssertEqual(saved.sourceVideoPath, tree.video, "the rest of the config is kept")
    }

    #if !os(Windows)
    func testAFailedDeletionStillMarksTheConfig() async throws {
        try XCTSkipIf(getuid() == 0, "root can delete from a read-only folder")
        let tree = try makeTree(fromVideo: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tree.outputDir)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree.outputDir) }

        let outcome = await IntermediateCleanup.delete(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertNotNil(outcome.error)
        XCTAssertFalse(outcome.removedFrames)
        XCTAssertFalse(fm.fileExists(atPath: "\(tree.tempDir)/keypoints"), "the rest is still deleted")
        XCTAssertTrue(try Config.read(fromJsonFilename: tree.configPath).intermediateDataDeleted)
    }
    #endif

    func testTheViewModelsPromptIsAnsweredByDelete() async throws {
        let tree = try makeTree(fromVideo: false)
        let (model, manager) = model(for: tree)
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 2, removesFrames: false)

        let outcome = await model.deleteIntermediateData()

        XCTAssertNil(model.cleanupPrompt)
        XCTAssertEqual(outcome?.error, nil)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.tempDir), ["config.json"])
        XCTAssertTrue(manager.config().intermediateDataDeleted, "the live config says so too, so a later write keeps the mark")
        XCTAssertTrue(try Config.read(fromJsonFilename: tree.configPath).intermediateDataDeleted)
    }

    // MARK: - the render sheet around a Delete

    private func loadedModel(tree: Tree) -> (ImageSequenceViewModel, ViewModel) {
        let top = ViewModel()
        let manager = ConfigManager(configFilename: tree.configPath, config: tree.config)
        let model = ImageSequenceViewModel(viewModel: top, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        top.imageSequence = model
        model.renderVideoSheetShowing = true
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 2, removesFrames: false)
        return (model, top)
    }

    func testTheSheetSaysItIsDeletingWhileItDeletes() async throws {
        let tree = try makeTree(fromVideo: false)
        let (model, _) = loadedModel(tree: tree)
        XCTAssertFalse(model.cleanupInProgress)
        let gate = Gate()
        defer { gate.release() }   // a failure must not leave the shared preview queue occupied
        await frameGraphBuilder.add(operation: HeldWriteOp(path: "\(tree.tempDir)/late.tiff", gate: gate))
        try await waitUntil("the held operation is running") { gate.started }

        let deleting = Task { await model.deleteIntermediateData() }
        // the delete cannot finish while the gate is closed, so this stays true once it is
        try await waitUntil("the delete has started") { model.cleanupInProgress }

        XCTAssertTrue(model.cleanupInProgress, "the sheet shows the deleting view, not the success view")
        XCTAssertNil(model.cleanupPrompt)
        gate.release()
        let outcome = await deleting.value
        XCTAssertNotNil(outcome)
        XCTAssertNil(outcome?.error)
        XCTAssertFalse(model.cleanupInProgress)
        XCTAssertTrue(model.cleanedUpAfterRender)
    }

    func testDismissAfterDeleteReturnsToTheStartScreenWithoutThePanel() async throws {
        let tree = try makeTree(fromVideo: true)
        let (model, top) = loadedModel(tree: tree)

        await model.deleteIntermediateData()

        XCTAssertNotNil(top.imageSequence, "still loaded until the sheet is closed")
        XCTAssertNil(top.cleanedUpSequence)
        model.finishRenderSheet(reveal: false)
        XCTAssertNil(top.imageSequence)
        XCTAssertNil(top.cleanedUpSequence)
        XCTAssertFalse(model.renderVideoSheetShowing)
    }

    func testRevealAfterDeleteRevealsTheVideoAndCloses() async throws {
        let tree = try makeTree(fromVideo: true)
        let (model, top) = loadedModel(tree: tree)
        var revealed: [String] = []
        var sequenceWasClosedAtReveal: Bool?
        model.revealer = { path in
            revealed.append(path)
            sequenceWasClosedAtReveal = top.imageSequence == nil
        }
        await model.deleteIntermediateData()

        model.finishRenderSheet(reveal: true)
        XCTAssertNil(top.imageSequence)
        XCTAssertNil(top.cleanedUpSequence)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(revealed, [tree.rendered.videoPath])
        XCTAssertEqual(sequenceWasClosedAtReveal, true, "Finder is revealed after the window has changed")
    }

    func testAfterRenderDecision() {
        let deleted = AfterRender(deleted: true, videoPath: "/v.mov")
        XCTAssertTrue(deleted.closesSequence)
        XCTAssertTrue(deleted.revealsAfterClose)
        XCTAssertEqual(deleted.revealPath, "/v.mov")
        XCTAssertFalse(deleted.showsCleanedUpPanel)
        let kept = AfterRender(deleted: false, videoPath: "/v.mov")
        XCTAssertFalse(kept.closesSequence)
        XCTAssertFalse(kept.revealsAfterClose)
    }

    // MARK: - nothing writes into the folders being emptied

    /// Holds a `HeldWriteOp` until the test releases it.  A checked continuation ignores Task cancellation, so the cancel
    /// the delete issues cannot open it (`Task.sleep` would return at once).
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isStarted = false
        private var isReleased = false
        private var waiter: CheckedContinuation<Void, Never>?

        var started: Bool { lock.withLock { isStarted } }

        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let open = lock.withLock {
                    isStarted = true
                    if !isReleased { waiter = continuation }
                    return isReleased
                }
                if open { continuation.resume() }
            }
        }

        func release() {
            let continuation = lock.withLock {
                isReleased = true
                defer { waiter = nil }
                return waiter
            }
            continuation?.resume()
        }
    }

    /// An operation that writes a file into the temp folder when released, as a preview does when it finishes.
    private final class HeldWriteOp: AsyncOperation, @unchecked Sendable {
        let path: String
        let gate: Gate
        init(path: String, gate: Gate) {
            self.path = path
            self.gate = gate
            super.init(for: .preview)
        }
        override func asyncExecute() async {
            await gate.wait()
            try? Data("late".utf8).write(to: URL(fileURLWithPath: path))
        }
    }

    /// Waits for a condition, however slow the machine; the deadline only stops a broken test hanging.
    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting until \(what)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testDeleteWaitsForRunningOperationsBeforeDeleting() async throws {
        let tree = try makeTree(fromVideo: false)
        let (model, _) = model(for: tree)
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 2, removesFrames: false)
        let gate = Gate()
        defer { gate.release() }
        // still running after the cancel the delete issues: it writes only once released
        await frameGraphBuilder.add(operation: HeldWriteOp(path: "\(tree.tempDir)/late.tiff", gate: gate))
        try await waitUntil("the held operation is running") { gate.started }

        let deleting = Task { await model.deleteIntermediateData() }
        try await waitUntil("the delete has started") { model.cleanupInProgress }
        // time for a delete that does not wait to remove something; one that does is blocked on the gate
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertTrue(fm.fileExists(atPath: "\(tree.tempDir)/keypoints/0"), "nothing is deleted while an operation runs")
        XCTAssertTrue(model.cleanupInProgress)
        gate.release()
        _ = await deleting.value

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.tempDir), ["config.json"])
    }

    func testClosingAfterCleanupWritesNothingBack() async throws {
        let tree = try makeTree(fromVideo: false)
        let top = ViewModel()
        let manager = ConfigManager(configFilename: tree.configPath, config: tree.config)
        let model = ImageSequenceViewModel(viewModel: top, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 1)
        // a frame the user edited: it would be saved again on close
        let frame = try await makeFrame(tree: tree, manager: manager)
        model.frames[0].frame = frame
        await frame.set(state: .userModified)
        top.imageSequence = model
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 2, removesFrames: false)

        await model.deleteIntermediateData()
        model.finishRenderSheet(reveal: false)
        try await Task.sleep(nanoseconds: 1_500_000_000)   // the close's own tasks settle

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.tempDir), ["config.json"])
    }

    private func makeFrame(tree: Tree, manager: ConfigManager) async throws -> FrameAirplaneRemover {
        let seqDir = scratch + "/seq"
        try fm.createDirectory(atPath: seqDir, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
          samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try rep.representation(using: .tiff, properties: [:])!.write(to: URL(fileURLWithPath: seqDir + "/frame_000.tiff"))
        let imageSequence = try ImageSequence(dirname: seqDir, supportedImageFileTypes: [".tiff"])
        let imageInfo = try await imageSequence.getImageInfo()
        var config = tree.config
        config.set(imageInfo: imageInfo)
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: [0: "frame_000"])
        return try await FrameAirplaneRemover(
          with: manager, initialConfig: config,
          width: imageInfo.imageWidth, height: imageInfo.imageHeight,
          componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
          imageSequence: imageSequence, atIndex: 0,
          outputFilename: "\(config.outputPath)/\(config.basename)",
          baseName: "frame_000", writeOutputFiles: true, imageAccessor: accessor)
    }

    func testKeepLeavesEverythingAndPutsTheQuestionAway() throws {
        let tree = try makeTree(fromVideo: true)
        let (model, _) = model(for: tree)
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 8, removesFrames: true)

        model.keepIntermediateData()

        XCTAssertNil(model.cleanupPrompt)
        XCTAssertTrue(fm.fileExists(atPath: tree.outputDir))
        XCTAssertTrue(fm.fileExists(atPath: tree.tempDir + "/keypoints/0"))
        XCTAssertFalse(try Config.read(fromJsonFilename: tree.configPath).intermediateDataDeleted)
    }

    // MARK: - a render that left frames out

    func testAVideoWithFramesLeftOutAsksNothingAndSaysHowMany() async throws {
        let tree = try makeTree(fromVideo: true)
        let (model, _) = model(for: tree)
        model.cleanupPrompt = CleanupPrompt(videoPath: tree.rendered.videoPath, bytes: 8, removesFrames: true)

        await model.offerCleanup(videoPath: tree.rendered.videoPath, missingFrames: 1, totalFrames: 3)

        XCTAssertNil(model.cleanupPrompt)
        XCTAssertEqual(model.renderedLeftOut, FramesLeftOut(missing: 1, total: 3))
        XCTAssertEqual(model.renderedLeftOut?.message, localized("ui.render_video_frames_left_out", 1, 3))
        XCTAssertEqual(model.renderedVideoPath, tree.rendered.videoPath, "Reveal still has its video")
        XCTAssertTrue(fm.fileExists(atPath: tree.outputDir))
    }

    // MARK: - A2: reopening a cleaned-up sequence

    func testAVideoSequenceWhoseFramesWentIsNotOpenedButShownAsCleanedUp() async throws {
        let tree = try makeTree(fromVideo: true)
        XCTAssertNil(CleanedUpSequence.of(config: tree.config, configPath: tree.configPath), "nothing is cleaned up yet")
        _ = await IntermediateCleanup.delete(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        let config = try Config.read(fromJsonFilename: tree.configPath)

        let cleaned = try XCTUnwrap(CleanedUpSequence.of(config: config, configPath: tree.configPath))

        XCTAssertEqual(cleaned.sourceVideoPath, tree.video)
        XCTAssertTrue(cleaned.canImportAgain)
        XCTAssertEqual(cleaned.actions, [.close, .revealVideo, .reimportVideo])
        for action in cleaned.actions { XCTAssertNotEqual(action, .startProcessing); XCTAssertNotEqual(action, .renderVideo) }
    }

    func testTheCleanedUpPanelOffersNoVideoActionsWhenTheVideoIsGone() async throws {
        let tree = try makeTree(fromVideo: true)
        _ = await IntermediateCleanup.delete(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        try fm.removeItem(atPath: tree.video)
        let config = try Config.read(fromJsonFilename: tree.configPath)

        let cleaned = try XCTUnwrap(CleanedUpSequence.of(config: config, configPath: tree.configPath))

        XCTAssertFalse(cleaned.canImportAgain)
        XCTAssertEqual(cleaned.actions, [.close])
    }

    func testAnImageSequenceThatLostOnlyItsWorkingFilesStillOpens() async throws {
        let tree = try makeTree(fromVideo: false)
        _ = await IntermediateCleanup.delete(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        let config = try Config.read(fromJsonFilename: tree.configPath)

        XCTAssertEqual(RunCleanup.State.of(config), .workingFilesDeleted)
        XCTAssertNil(CleanedUpSequence.of(config: config, configPath: tree.configPath), "its images are there")
        XCTAssertTrue(fm.fileExists(atPath: tree.framesDir + "/" + frames[0]))
    }

    // MARK: - the features that need the working files

    func testEveryFeatureThatReadsWorkingFilesIsOffWhenTheyWereDeleted() {
        for feature in WorkingFilesFeature.allCases {
            XCTAssertFalse(feature.isAvailable(workingFilesGone: true), "\(feature)")
            XCTAssertTrue(feature.isAvailable(workingFilesGone: false), "\(feature)")
        }
        XCTAssertEqual(WorkingFilesFeature.allCases.count, 6, "the list in docs/decisions/1510-cleanup-after-render.md")
    }

    func testAModelOpenedFromACleanedUpConfigGatesTheOutlierToolsAndWindows() throws {
        var tree = try makeTree(fromVideo: false)
        tree.config.intermediateDataDeleted = true
        let (model, _) = model(for: tree)

        XCTAssertTrue(model.workingFilesGone)
        XCTAssertEqual(model.selectionMode, .none, "no outlier tool is armed")
        model.selectionMode = .remove
        XCTAssertEqual(model.selectionMode, .none, "and none can be chosen")
        for feature in WorkingFilesFeature.allCases { XCTAssertFalse(model.isAvailable(feature), "\(feature)") }
        let windows = SecondaryWindowState()
        XCTAssertFalse(windows.isMenuItemEnabled(.outlier, hasSequence: true, workingFilesGone: true))
        XCTAssertFalse(windows.isMenuItemEnabled(.alignment, hasSequence: true, workingFilesGone: true))
        XCTAssertTrue(windows.isMenuItemEnabled(.debug, hasSequence: true, workingFilesGone: true))
        XCTAssertTrue(windows.isMenuItemEnabled(.outlier, hasSequence: true, workingFilesGone: false))
    }

    func testTheReopenPanelSaysTheWorkingFilesAreGone() {
        let progress = SequenceProgress(sequenceName: "a_sequence", frameCount: 3, framesComplete: 3, steps: [])
        // the verdict is unchanged: the frames are there, so the same action is offered, with the banner above the counts
        XCTAssertEqual(SequenceProgressPanel.footerActions(for: progress), [.close, .settings, .renderVideo])
        XCTAssertEqual(SequenceProgressAction.revealVideo.accessibilityIdentifier, "sequenceprogress.revealvideo")
        XCTAssertEqual(SequenceProgressAction.reimportVideo.accessibilityIdentifier, "sequenceprogress.reimportvideo")
    }
}

private extension FileManager {
    func fileSize(_ path: String) -> Int {
        ((try? attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}
