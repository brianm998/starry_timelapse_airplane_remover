import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// L9 (the owner's answer): a horizon refinement waits for the run that is going, in the gui as in the desktop.
final class HorizonRefinementWaitsTests: XCTestCase {
    func testItNeedsSomethingPendingAndNoRunGoing() {
        XCTAssertTrue(ImageSequenceViewModel.canRefineHorizonsNow(isProcessingFrames: false, hasPending: true))
        XCTAssertFalse(ImageSequenceViewModel.canRefineHorizonsNow(isProcessingFrames: true, hasPending: true), "a run is going")
        XCTAssertFalse(ImageSequenceViewModel.canRefineHorizonsNow(isProcessingFrames: false, hasPending: false), "nothing to refine")
    }

    func testTheButtonAndTheNowAnswerBothWait() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let model = try String(contentsOf: root.appendingPathComponent("gui/star/ImageSequenceViewModel.swift"), encoding: .utf8)
        let body = model.components(separatedBy: "func reprocessHorizonsForUpdatedReferences() {").last ?? ""
        XCTAssertTrue(body.prefix(400).contains("guard !isProcessingFrames"), "\"Now\" during a run claims nothing")
        let panel = try String(contentsOf: root.appendingPathComponent("gui/star/RightPanel.swift"), encoding: .utf8)
        XCTAssertTrue(panel.contains(".disabled(!viewModel.canRefineHorizonsNow)"))
    }

    /// A refinement dropped by a cancel while it is being set up gets no completion, so it has to leave the running state itself.
    @MainActor
    func testARefinementDroppedDuringSetUpLeavesTheRunningState() async throws {
        let (model, _, dir) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.frames[1].existingImages.insert(.userHorizon)
        model.frames[0].existingImages.insert(.final)   // a render to delete first, which waits on the frame
        model.recordReferenceHorizonUpdated(frameIndex: 1)

        let hold = ActorHold()
        let heldFrame = try XCTUnwrap(model.frames[0].frame)
        await hold.take(heldFrame)
        model.reprocessHorizonsForUpdatedReferences()
        XCTAssertTrue(model.isProcessingFrames)
        // long enough for the run to be waiting on the held frame
        try await Task.sleep(nanoseconds: 1_000_000_000)
        await frameGraphBuilder.cancelAllOperations()
        hold.release()

        let deadline = Date().addingTimeInterval(60)
        while model.isProcessingFrames && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(model.isProcessingFrames)
        XCTAssertFalse(model.processingModalShowing)
        // frame 2 had nothing to render, so claiming cleared its mark: only giving the claim back sets it again
        XCTAssertTrue(model.frames[2].isPendingHorizonRefinement, "the dropped refinement gave nothing back")
    }

    /// A cancel after a run's last generation check but before its `build` is entered drops the run.
    @MainActor
    func testAProcessFramesRunCancelledBeforeItsBuildIsDropped() async throws {
        try await assertACancelBeforeTheBuildDropsTheRun { $0.processFrames(from: 0) }
    }

    /// The same for the path through `beginProcessing`.
    @MainActor
    func testARestartedRunCancelledBeforeItsBuildIsDropped() async throws {
        try await assertACancelBeforeTheBuildDropsTheRun { $0.restartProcessing() }
    }

    @MainActor
    private func assertACancelBeforeTheBuildDropsTheRun(_ start: (ImageSequenceViewModel) -> Void) async throws {
        let (model, manager, dir) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        await frameGraphBuilder.set(configManager: manager)

        // `process` asks frame 0 for the sequence's frames before it calls `build`, so holding it stops the run there.
        let hold = ActorHold()
        let heldFrame = try XCTUnwrap(model.frames[0].frame)
        await hold.take(heldFrame)
        let builds = frameGraphViewModel.graphBuildsCompleted
        start(model)
        XCTAssertTrue(model.isProcessingFrames)
        // long enough for the run to be past its checks and waiting on the held frame
        try await Task.sleep(nanoseconds: 1_000_000_000)
        // no generation bump, so only the builder's own `cancelled` can end the run state
        await frameGraphBuilder.cancelAllOperations()
        hold.release()

        let deadline = Date().addingTimeInterval(60)
        while model.isProcessingFrames && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(model.isProcessingFrames)
        XCTAssertFalse(model.processingModalShowing)
        XCTAssertEqual(frameGraphViewModel.graphBuildsCompleted, builds, "the cancelled run built its graph")
        // nothing is left running for the next test
        await frameGraphBuilder.cancelAllOperationsAndWait()
    }

    /// A model over three small frames on disk, and the directory to remove afterwards.
    @MainActor
    private func threeFrameModel() async throws -> (ImageSequenceViewModel, ConfigManager, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refinedrop-\(UUID().uuidString)")
        let seqDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seqDir, withIntermediateDirectories: true)
        for i in 0..<3 {
            let rep = try XCTUnwrap(NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
              samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))
              .write(to: seqDir.appendingPathComponent(String(format: "frame_%03d.tiff", i)))
        }
        var config = Config(
          outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
          writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        let imageSequence = try ImageSequence(dirname: seqDir.path, supportedImageFileTypes: [".tiff"])
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)
        let manager = ConfigManager(configFilename: dir.appendingPathComponent("c.json").path, config: config)
        let names = [0: "frame_000", 1: "frame_001", 2: "frame_002"]
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: names)

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 3)
        for i in 0..<3 {
            model.frames[i].frame = try await FrameAirplaneRemover(
              with: manager, initialConfig: config,
              width: imageInfo.imageWidth, height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
              imageSequence: imageSequence, atIndex: i,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: "frame_00\(i)", writeOutputFiles: false, imageAccessor: accessor)
        }
        return (model, manager, dir)
    }
}

/// Keeps a frame actor busy until `release`, so that every hop into it waits.
private final class ActorHold: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    /// Returns once the actor is held.
    func take(_ frame: FrameAirplaneRemover) async {
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            Task { await frame.block(on: semaphore, entered: entered) }
        }
    }

    func release() { semaphore.signal() }
}

private extension FrameAirplaneRemover {
    func block(on semaphore: DispatchSemaphore, entered: CheckedContinuation<Void, Never>) {
        entered.resume()
        semaphore.wait()
    }
}
