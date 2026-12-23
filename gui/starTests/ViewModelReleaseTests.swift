import XCTest
import AppKit
import StarCore
import StarCppBridge
@testable import Star

/// Closing a sequence must let its `ImageSequenceViewModel` deallocate: it holds every frame of the sequence.
@MainActor
final class ViewModelReleaseTests: XCTestCase {
    private func makeModel(dir: URL) async throws -> ImageSequenceViewModel {
        let seqDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seqDir, withIntermediateDirectories: true)
        for i in 0..<3 {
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
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: filenames.count)
        for i in 0..<filenames.count {
            let frame = try await FrameAirplaneRemover(
              with: manager, initialConfig: config,
              width: imageInfo.imageWidth, height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
              imageSequence: imageSequence, atIndex: i,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: names[i] ?? "frame_\(i)", writeOutputFiles: false, imageAccessor: accessor)
            model.frames[i].frame = frame
        }
        return model
    }

    /// One stored outlier group on every frame, so the all-frames classification has something to judge on each.
    private func storeOutliers(_ model: ImageSequenceViewModel) async throws {
        for (i, view) in model.frames.enumerated() {
            let frame = try XCTUnwrap(view.frame)
            let config = await frame.configManager.config()
            let bounds = BoundingBox(min: Coord(x: 2, y: 2), max: Coord(x: 5, y: 5))
            var pixelSet: Set<SortablePixel> = []
            for y in 2..<6 { for x in 2..<6 { pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
            let saved = OutlierGroups(frameIndex: i, config: config)
            await saved.add(OutlierGroup(id: 1, size: 16, brightness: 1000, bounds: bounds, frameIndex: i,
                                         imageWidth: 32, imageHeight: 24,
                                         pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet))
            try await saved.writeOutliersBinary(to: await frame.outliersDirname)
            try await saved.write(to: config.outlierOutputDirname)
        }
    }

    private actor Visits {
        var frames: [Int] = []
        func add(_ index: Int) { frames.append(index) }
    }

    func testDisableEndsTheClassificationOfAllFramesWithinOneFrame() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("vmsweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try await makeModel(dir: dir)
        try await storeOutliers(model)

        let visits = Visits()
        let task = model.applyDecisionTreeToAllFrames { index in
            await visits.add(index)
            await model.disable()
        }
        await task.value

        let visited = await visits.frames
        XCTAssertEqual(visited, [0], "the sweep went on after the sequence was closed")
        XCTAssertFalse(model.hasPendingWork)
    }

    func testTheClassificationOfAllFramesIsPendingWork() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("vmpending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try await makeModel(dir: dir)
        try await storeOutliers(model)
        XCTAssertFalse(model.hasPendingWork)

        let task = model.applyDecisionTreeToAllFrames()
        XCTAssertTrue(model.hasPendingWork, "Close and Quit would not ask")
        XCTAssertEqual(model.pendingWorkDescription, localized("ui.pending.processing_frames"))
        await task.value
        XCTAssertFalse(model.isApplyingDecisionTree)
        model.disable()
    }

    @MainActor private final class Passes { var count = 0 }

    func testTheStatusLoopStopsWhenCancelled() async throws {
        let passes = Passes()
        let task = Task { @MainActor in
            await ImageSequenceViewModel.pollStatus(pause: { try await Task.sleep(nanoseconds: 60_000_000_000) }) {
                passes.count += 1
                return true
            }
        }
        for _ in 0..<200 where passes.count == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(passes.count, 1)
        task.cancel()
        await task.value
        XCTAssertEqual(passes.count, 1, "the loop ran again after it was cancelled")
    }

    func testClosedSequenceViewModelIsReleased() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("vmrelease-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        weak var weakModel: ImageSequenceViewModel?
        var holder: ImageSequenceViewModel? = try await makeModel(dir: dir)
        weakModel = holder
        // let the model's own tasks start, as they do in a real session
        try await Task.sleep(nanoseconds: 300_000_000)

        // the close path of ViewModel.unloadSequence()
        holder!.stopProcessing()
        holder!.cancelVideoRender()
        holder!.stopVideo()
        holder!.disable()
        holder = nil

        for _ in 0..<100 {
            if weakModel == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(weakModel, "the closed sequence's view model is still retained")
    }
}
