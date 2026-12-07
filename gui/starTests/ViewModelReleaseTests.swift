import XCTest
import AppKit
import StarCore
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
