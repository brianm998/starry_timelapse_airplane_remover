import XCTest
import AppKit
import StarCore
import StarCppBridge
@testable import Star

/// Putting a "will remove" group in the trash is an edit: the frame is saved again, and the final image
/// gets the original's pixels back.
@MainActor
final class TrashFinalImageTests: XCTestCase {

    private let width = 32
    private let height = 24

    func testTrashingAWillRemoveGroupRestoresThePixelsInTheFinalImage() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("trashfinal-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let seqDir = dir.appendingPathComponent("seq")
        try fm.createDirectory(at: seqDir, withIntermediateDirectories: true)
        // a black original
        let rep = try XCTUnwrap(NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
          samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .tiff, properties: [:]))
          .write(to: seqDir.appendingPathComponent("frame_000.tiff"))

        var config = Config(
          outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
          writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        config.cleanMethod = .selective
        config.horizonDetectionEnabled = false
        let imageSequence = try ImageSequence(dirname: seqDir.path, supportedImageFileTypes: [".tiff"])
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)
        let manager = ConfigManager(configFilename: dir.appendingPathComponent("c.json").path, config: config)
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence,
                                     frameIndexToBaseNameMap: [0: "frame_000.tiff"])

        // the model's own callbacks, so an edit queues the save as it does in the app
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 1)
        let frame = try await FrameAirplaneRemover(
          with: manager, initialConfig: config,
          width: imageInfo.imageWidth, height: imageInfo.imageHeight,
          componentsPerPixel: imageInfo.componentsPerPixel, callbacks: model.makeCallbacks(),
          imageSequence: imageSequence, atIndex: 0,
          outputFilename: "\(config.outputPath)/\(config.basename)",
          baseName: "frame_000.tiff", writeOutputFiles: true, imageAccessor: accessor)
        model.frames[0].frame = frame

        // a white star-aligned image, so a painted-out pixel is easy to tell from the original
        let samples = width * height * 3
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: samples)
        data.initialize(repeating: .max, count: samples)
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                             bytesPerRow: width * 3 * 2, data: UnsafeMutableRawPointer(data), takeOwnership: true)
        try await accessor.save(try XCTUnwrap(PixelatedImage(mat: mat)), frameIndex: 0, as: .starAligned,
                                atSize: .original, overwrite: true)

        let bounds = BoundingBox(min: Coord(x: 8, y: 8), max: Coord(x: 11, y: 11))
        var pixelSet: Set<SortablePixel> = []
        for y in 8..<12 { for x in 8..<12 { pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
        let group = OutlierGroup(id: 1, size: 16, brightness: 1000, bounds: bounds, frameIndex: 0,
                                 imageWidth: Double(width), imageHeight: Double(height),
                                 pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
        _ = await group.shouldRemove(.userSelected(true))
        let saved = OutlierGroups(frameIndex: 0, config: config)
        await saved.add(group)
        try await saved.writeOutliersBinary(to: await frame.outliersDirname)
        try await saved.write(to: config.outlierOutputDirname)
        try await frame.loadOutliers(loadOnly: true)
        let loadedGroups = await frame.getOutlierGroups()
        let found = await loadedGroups?.get(with: 1)
        let loaded = try XCTUnwrap(found)
        _ = await loaded.shouldRemove(.userSelected(true))

        try await frame.finish()
        let painted = try await finalRed(accessor, x: 9, y: 9)
        XCTAssertGreaterThan(painted, 0, "the group was not painted out, so this test proves nothing")
        let editedBefore = await frame.hasUnsavedEdits()
        XCTAssertFalse(editedBefore)

        await model.frames[0].setOutlierGroups()
        model.frames[0].dumpInTrash(loaded)

        // the edit marks the frame changed and queues its save
        var queued = false
        for _ in 0..<600 {
            if await frame.savingState() == .inPurgatory { queued = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(queued, "no save was queued")
        let edited = await frame.hasUnsavedEdits()
        XCTAssertTrue(edited)

        await model.frameSaveQueue.flush(frames: [frame])

        for y in 8..<12 { for x in 8..<12 {
            let value = try await finalRed(accessor, x: x, y: y)
            XCTAssertEqual(value, 0, "pixel \(x),\(y) is still painted out")
        } }
    }

    private func finalRed(_ accessor: ImageAccessor, x: Int, y: Int) async throws -> UInt16 {
        let loaded = try await accessor.load(frameIndex: 0, type: .final, atSize: .original)
        let image = try XCTUnwrap(loaded).ensure16Bits
        return try image.readPixel(atX: x, andY: y).red
    }
}
