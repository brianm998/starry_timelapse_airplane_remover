import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// Pause / Resume Processing: the view model and the shared frame graph builder, the dialog's second button, and the
/// lower-right button that is a blue Resume while paused.
@MainActor
final class ProcessingPauseTests: XCTestCase {

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pause-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        frameGraphBuilder.resume()
    }

    override func tearDown() async throws {
        // the builder is the app's one: leave it going
        frameGraphBuilder.resume()
        StarLocalization.shared.languageOverride = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func model() -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        return ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
    }

    func testPauseHoldsTheQueueAndResumeLetsItGo() {
        let model = model()
        model.isProcessingFrames = true

        model.pauseProcessing()

        XCTAssertTrue(model.isPaused)
        XCTAssertTrue(frameGraphBuilder.isPaused, "no new operations start")
        XCTAssertTrue(model.isProcessingFrames, "a paused run is still a run")

        model.resumeProcessing()

        XCTAssertFalse(model.isPaused)
        XCTAssertFalse(frameGraphBuilder.isPaused)
        XCTAssertTrue(model.isProcessingFrames)
        model.isProcessingFrames = false
    }

    func testThereIsNothingToPauseWithoutARun() {
        let model = model()
        model.pauseProcessing()
        XCTAssertFalse(model.isPaused)
        XCTAssertFalse(frameGraphBuilder.isPaused)
    }

    func testARunThatEndsIsNotPaused() {
        let model = model()
        model.isProcessingFrames = true
        model.pauseProcessing()
        model.isProcessingFrames = false
        XCTAssertFalse(model.isPaused)
    }

    func testStopWhilePausedCancelsTheRun() async throws {
        let model = model()
        model.isProcessingFrames = true
        model.processingModalShowing = true
        model.pauseProcessing()

        model.stopProcessing()

        XCTAssertFalse(model.isProcessingFrames)
        XCTAssertFalse(model.isPaused)
        XCTAssertFalse(model.processingModalShowing)
        // the cancel lands in a task of its own, and takes the builder's pause with it
        let deadline = Date().addingTimeInterval(10)
        while frameGraphBuilder.isPaused && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(frameGraphBuilder.isPaused)
    }

    func testTheLowerRightButtonIsStopWhileRunningAndResumeWhilePaused() {
        let model = model()
        model.isProcessingFrames = true
        XCTAssertEqual(ProcessingStopRole.current(isPaused: model.isPaused), .stop)
        model.pauseProcessing()
        let paused = ProcessingStopRole.current(isPaused: model.isPaused)
        XCTAssertEqual(paused, .resume)

        // pressing it resumes, and does not stop
        paused.perform(on: model)
        XCTAssertFalse(model.isPaused)
        XCTAssertTrue(model.isProcessingFrames)

        ProcessingStopRole.stop.perform(on: model)
        XCTAssertFalse(model.isProcessingFrames)
    }

    func testTheButtonsWordsAndColours() throws {
        StarLocalization.shared.languageOverride = "en"
        XCTAssertEqual(localized(ProcessingStopRole.stop.labelKey), "Stop")
        XCTAssertEqual(localized(ProcessingStopRole.resume.labelKey), "Resume")
        XCTAssertEqual(localized(ProcessingPauseRole.current(isPaused: false).labelKey), "Pause Processing")
        XCTAssertEqual(localized(ProcessingPauseRole.current(isPaused: true).labelKey), "Resume Processing")

        let stop = try pixel(of: .stop)
        XCTAssertGreaterThan(stop.redComponent, stop.blueComponent + 0.3, "Stop is red")
        let resume = try pixel(of: .resume)
        XCTAssertGreaterThan(resume.blueComponent, resume.redComponent + 0.3, "Resume is blue")
    }

    /// A pixel of the button's ground, left of its text.  Rendered offscreen.
    private func pixel(of role: ProcessingStopRole) throws -> NSColor {
        let renderer = ImageRenderer(content: ProcessingStopLabel(role: role))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: image)
        return try XCTUnwrap(rep.colorAt(x: 3, y: image.height / 2)?.usingColorSpace(.sRGB))
    }

    func testTheHeadlineSaysPaused() {
        StarLocalization.shared.languageOverride = "en"
        let headline = ProcessingHeadline.text(steps: [], extraction: nil, hasPlan: true,
                                               framesComplete: 1, frameCount: 5, paused: true)
        XCTAssertEqual(headline, "Paused")
        let status = MenuBarStatus.make(
          sequenceName: "night", isProcessing: true, isRendering: false, renderFraction: 0, steps: [],
          extraction: nil, hasPlan: true, framesComplete: 1, frameCount: 5,
          secondsRemaining: { _ in nil }, isPaused: true)
        guard case .processing(let run) = status else { return XCTFail("\(status)") }
        XCTAssertEqual(run.stage, "Paused")
    }

    // MARK: stopVideo

    func testStopVideoWithNothingPlayingKeepsTheMode() {
        let m = model()
        m.interactionMode = .edit
        m.stopVideo()
        XCTAssertEqual(m.interactionMode, .edit)
    }

    func testStopVideoAfterPlaybackRestoresTheMode() {
        let m = model()
        m.interactionMode = .edit
        m.togglePlay()
        XCTAssertEqual(m.interactionMode, .scrub)
        m.stopVideo()
        XCTAssertEqual(m.interactionMode, .edit)
        m.interactionMode = .scrub
        m.stopVideo()
        XCTAssertEqual(m.interactionMode, .scrub, "a second stop restores nothing")
    }

    /// An operation that stays queued: it waits on a dependency that is never added.
    private func stuckOperation() async -> (queued: Operation, blocker: Operation) {
        let blocker = BlockOperation {}
        let queued = BlockOperation {}
        queued.addDependency(blocker)
        await frameGraphBuilder.add(operation: queued)
        return (queued, blocker)
    }

    func testProcessAllDuringARunCancelsTheRunningOperations() async throws {
        let model = model()
        model.userPreferences.skipRenderPromptAfterProcessing = true
        model.isProcessingFrames = true
        let (queued, blocker) = await stuckOperation()
        defer { queued.cancel(); blocker.cancel() }

        model.processAll()

        for _ in 0..<50 where !queued.isCancelled {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(queued.isCancelled, "the old run's operations are cancelled before a new graph is built")
    }

    func testProcessAllWithNoRunLeavesTheQueueAlone() async throws {
        let model = model()
        model.userPreferences.skipRenderPromptAfterProcessing = true
        model.isProcessingFrames = false
        let (queued, blocker) = await stuckOperation()
        defer { queued.cancel(); blocker.cancel() }

        model.processAll()

        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(queued.isCancelled, "no run in flight, so nothing to drain")
    }
}
