import XCTest
import AppKit
import StarCore
import StarCppBridge
@testable import Star

/// Render Video of a frame edited moments before writes that frame first, and never encodes around one that is not
/// written (#4533).  The daemon's `ExportWaitsForSavesTests` say the same.
@MainActor
final class RenderWaitsForSavesTests: XCTestCase {

    private let fm = FileManager.default

    private struct Fixture {
        let model: ImageSequenceViewModel
        let frame: FrameAirplaneRemover
        let dir: URL
        let config: Config
        let source: URL
        var video: String { "\(dir.path)/out.mp4" }
    }

    private actor Gate {
        var open = false
        var writes = 0
        func release() { open = true }
        func wrote() { writes += 1 }
        func hold() async {
            while !open { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
    }

    /// One frame with no finished image yet.
    private func fixture() async throws -> Fixture {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rws4533-\(UUID().uuidString)")
        let seqDir = dir.appendingPathComponent("seq")
        try fm.createDirectory(at: seqDir, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
          samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let source = seqDir.appendingPathComponent("frame_000.tiff")
        try rep.representation(using: .tiff, properties: [:])!.write(to: source)

        var config = Config(
          outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
          writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        let imageSequence = try ImageSequence(dirname: seqDir.path, supportedImageFileTypes: [".tiff"])
        let filenames = await imageSequence.filenames
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)
        let manager = ConfigManager(configFilename: dir.appendingPathComponent("c.json").path, config: config)
        let name = removePath(fromString: filenames[0])
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: [0: name])
        let frame = try await FrameAirplaneRemover(
          with: manager, initialConfig: config,
          width: imageInfo.imageWidth, height: imageInfo.imageHeight,
          componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
          imageSequence: imageSequence, atIndex: 0,
          outputFilename: "\(config.outputPath)/\(config.basename)",
          baseName: name, writeOutputFiles: false, imageAccessor: accessor)

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 1)
        model.frames[0].frame = frame
        model.sourceFilenames = filenames
        return Fixture(model: model, frame: frame, dir: dir, config: config, source: source)
    }

    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Error?
        let done = XCTestExpectation(description: "the render ended")
        var error: Error? { lock.withLock { stored } }
        func end(_ error: Error?) {
            lock.withLock { stored = error }
            done.fulfill()
        }
    }

    private func render(_ f: Fixture) -> Ending {
        let ending = Ending()
        f.model.renderVideo(named: "out.mp4", frameRate: .fps_24, encoder: .libx264, pixelFormat: .yuv420p, muxer: .mp4,
                            progress: { _, _, _ in },
                            completion: { ending.end(nil) },
                            errorCallback: { ending.end($0) })
        return ending
    }

    private func waitUntilSaving(_ f: Fixture) async throws {
        for _ in 0..<600 where f.model.videoRenderSavingCount == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(f.model.videoRenderSavingCount, 1, "the sheet is told what it waits for")
    }

    func testAFrameEditedJustBeforeARenderIsWrittenBeforeTheFramesAreListed() async throws {
        let f = try await fixture()
        defer { try? fm.removeItem(at: f.dir) }
        let gate = Gate()
        let output = f.config.outputSequenceDirname
        let source = f.source
        f.model.frameSaveQueue.writeFrame = { frame in
            await gate.wrote()
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: URL(fileURLWithPath: "\(output)/\(source.lastPathComponent)"))
            await frame.set(state: .complete)
        }
        await f.frame.markAsChanged()

        let ending = render(f)
        await fulfillment(of: [ending.done], timeout: 120)

        let writes = await gate.writes
        XCTAssertEqual(writes, 1, "the edited frame was not saved before the render ran")
        // With no image when the frames were listed, the render fails for want of frames.  (ffmpeg may not be found.)
        if case .noFrames = ending.error as? ImageSequenceViewModel.RenderVideoError {
            XCTFail("the frames were listed before the edited one was written")
        }
    }

    func testAFrameWhoseSaveNeverEndsFailsTheRender() async throws {
        let f = try await fixture()
        defer { try? fm.removeItem(at: f.dir) }
        let gate = Gate()
        f.model.frameSaveQueue.writeFrame = { _ in await gate.hold() }
        f.model.videoRenderSaveStallTimeout = 1
        await f.frame.markAsChanged()

        let ending = render(f)
        await fulfillment(of: [ending.done], timeout: 60)

        XCTAssertEqual((ending.error as? UnsavedEditsError)?.frameCount, 1, "\(String(describing: ending.error))")
        XCTAssertFalse(fm.fileExists(atPath: f.video))
        await gate.release()
    }

    func testCancellingEndsTheWait() async throws {
        let f = try await fixture()
        defer { try? fm.removeItem(at: f.dir) }
        let gate = Gate()
        f.model.frameSaveQueue.writeFrame = { _ in await gate.hold() }
        await f.frame.markAsChanged()

        let ending = render(f)
        try await waitUntilSaving(f)
        f.model.cancelVideoRender()
        await fulfillment(of: [ending.done], timeout: 60)

        XCTAssertTrue(ending.error is CancellationError, "\(String(describing: ending.error))")
        XCTAssertFalse(f.model.isRenderingVideo)
        XCTAssertEqual(f.model.videoRenderSavingCount, 0)
        XCTAssertFalse(fm.fileExists(atPath: f.video))
        await gate.release()
    }

    /// #4561: Render This Frame (and the one-frame decision tree) writes at once, not after the save queue's ten seconds.
    func testRenderThisFrameWritesWithoutTheSaveWait() async throws {
        let f = try await fixture()
        defer { try? fm.removeItem(at: f.dir) }
        let gate = Gate()
        f.model.frameSaveQueue.writeFrame = { frame in
            await gate.wrote()
            await frame.set(state: .complete)
        }
        await f.frame.markAsChanged()

        let written = expectation(description: "the frame was written")
        try await f.model.renderAtOnce(frame: f.frame) { written.fulfill() }
        // well inside the save queue's ten seconds
        await fulfillment(of: [written], timeout: 5)

        let writes = await gate.writes
        XCTAssertEqual(writes, 1, "the frame was written at once")
    }

    /// #4561: a run writes the frames itself, so the one-frame commands are off during one.
    func testRenderThisFrameIsOffDuringARun() async throws {
        let f = try await fixture()
        defer { try? fm.removeItem(at: f.dir) }
        XCTAssertTrue(f.model.canWriteOneFrame)
        f.model.isProcessingFrames = true
        XCTAssertFalse(f.model.canWriteOneFrame)
        f.model.isProcessingFrames = false

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let menu = try String(contentsOf: root.appendingPathComponent("star/StarCommands.swift"), encoding: .utf8)
        let item = try XCTUnwrap(menu.range(of: "RenderCurrentFrameButton()"))
        XCTAssertTrue(menu[item.upperBound...].prefix(200).contains(".disabled(!viewModel.canWriteOneFrame)"))
    }
}
