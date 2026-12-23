import XCTest
import AppKit
import StarCore
import StarCppBridge
@testable import Star

/// Opening a sequence builds full-size horizon lines for the current frame only, and asks the disk
/// nothing on the main thread.
@MainActor
final class OpenSequenceHorizonLinesTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("open3619-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var onMain: [Bool] = []
        func note() { lock.lock(); onMain.append(Thread.isMainThread); lock.unlock() }
        var calls: [Bool] { lock.lock(); defer { lock.unlock() }; return onMain }
    }

    private struct Fixture {
        let model: ImageSequenceViewModel
        let frames: [FrameAirplaneRemover]
        let accessor: ImageAccessor
        let recorder: Recorder
    }

    /// Real frames with a painted reference horizon, so every frame has a line to draw, not yet in the view model.
    private func fixture(count: Int) async throws -> Fixture {
        let seqDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seqDir, withIntermediateDirectories: true)
        for i in 0..<count {
            let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
              samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try rep.representation(using: .tiff, properties: [:])!
              .write(to: seqDir.appendingPathComponent(String(format: "frame_%03d.tiff", i)))
        }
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
        var names: [Int: String] = [:]
        for (i, f) in filenames.enumerated() { names[i] = removePath(fromString: f) }
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: names)

        var frames: [FrameAirplaneRemover] = []
        for i in 0..<count {
            frames.append(try await FrameAirplaneRemover(
              with: manager, initialConfig: config,
              width: imageInfo.imageWidth, height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
              imageSequence: imageSequence, atIndex: i,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: names[i] ?? "frame_\(i)", writeOutputFiles: false, imageAccessor: accessor))
        }
        try await frames[0].saveHorizonReferenceMask(
          paintedYPerColumn: [Int?](repeating: 12, count: 32), viewWidth: 32, viewHeight: 24)

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: count)
        let recorder = Recorder()
        for view in model.frames {
            view.imageExists = { accessor, index, type in
                recorder.note()
                return accessor.imageExists(frameIndex: index, ofType: type, atSize: .original)
            }
        }
        return Fixture(model: model, frames: frames, accessor: accessor, recorder: recorder)
    }

    /// The route the load takes for every frame.
    private func open(_ f: Fixture) async {
        for frame in f.frames { await f.model.append(frame: frame) }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func framesWithFullSizeLines(_ model: ImageSequenceViewModel) -> [Int] {
        model.frames.filter { !$0.frameHorizonOverlays.isEmpty }.map(\.frameIndex)
    }

    private func thumbnailLinesDone(_ model: ImageSequenceViewModel) -> Bool {
        model.frames.allSatisfy { !$0.horizonOverlays.isEmpty }
    }

    func testOnlyTheCurrentFrameHasFullSizeLinesAndSteppingMovesThem() async throws {
        let f = try await fixture(count: 4)
        f.model.interactionMode = .edit
        await open(f)
        try await waitUntil("thumbnail lines on every frame") { thumbnailLinesDone(f.model) }
        try await waitUntil("full-size lines on the current frame") { framesWithFullSizeLines(f.model).contains(0) }
        // a full-size load for any other frame would have been started alongside the thumbnail ones
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(framesWithFullSizeLines(f.model), [0])

        f.model.currentIndex = 2
        try await waitUntil("lines on frame 2") { framesWithFullSizeLines(f.model) == [2] }
        XCTAssertEqual(f.model.frames[2].frameHorizonOverlays.first?.yPerColumn.count, 32)

        // asking every frame for them, as finishing the painter does, still makes only the current one's
        f.model.frames.forEach { $0.refreshFrameHorizonOverlay() }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(framesWithFullSizeLines(f.model), [2])

        // nothing draws them outside the edit view
        f.model.interactionMode = .scrub
        XCTAssertEqual(framesWithFullSizeLines(f.model), [])
        f.model.interactionMode = .edit
        try await waitUntil("lines back on frame 2") { framesWithFullSizeLines(f.model) == [2] }
    }

    func testExistingImagesMatchTheDiskAfterOpening() async throws {
        let f = try await fixture(count: 3)
        await open(f)
        for view in f.model.frames {
            let onDisk = Set(FrameViewMode.allCases.filter {
                f.accessor.imageExists(frameIndex: view.frameIndex, ofType: $0, atSize: .original)
            })
            XCTAssertTrue(onDisk.isSuperset(of: [.original, .userHorizon]), "frame \(view.frameIndex)")
            XCTAssertEqual(view.existingImages, onDisk, "frame \(view.frameIndex)")
        }
    }

    func testOpeningAsksWhetherImagesExistOnlyOffTheMainThread() async throws {
        let f = try await fixture(count: 3)
        f.model.interactionMode = .edit
        await open(f)
        for view in f.model.frames { _ = view.hasImage(type: .userHorizon) }
        try await waitUntil("thumbnail lines on every frame") { thumbnailLinesDone(f.model) }
        XCTAssertFalse(f.recorder.calls.isEmpty)
        XCTAssertFalse(f.recorder.calls.contains(true), "an image-exists check ran on the main thread")
    }
}
