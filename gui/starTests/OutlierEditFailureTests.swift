import XCTest
import AppKit
import StarCore
import StarCppBridge
@testable import Star

/// An outlier edit that cannot be written is reported, rather than looking done.
@MainActor
final class OutlierEditFailureTests: XCTestCase {

    private let fm = FileManager.default

    private struct Fixture {
        let model: ImageSequenceViewModel
        let frame: FrameAirplaneRemover
        let dir: URL
        let outliersDir: String
    }

    private func group(id: UInt16, at origin: Int) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: origin, y: origin), max: Coord(x: origin + 3, y: origin + 3))
        var pixelSet: Set<SortablePixel> = []
        for y in origin..<(origin + 4) { for x in origin..<(origin + 4) {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        return OutlierGroup(id: id, size: 16, brightness: 1000, bounds: bounds, frameIndex: 0,
                            imageWidth: 32, imageHeight: 24,
                            pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
    }

    /// One real frame with two stored groups and one in the trash, its groups loaded, and then
    /// everything under its outliers folder made read-only.
    private func fixture() async throws -> Fixture {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("oef3594-\(UUID().uuidString)")
        let seqDir = dir.appendingPathComponent("seq")
        try fm.createDirectory(at: seqDir, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
          samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try rep.representation(using: .tiff, properties: [:])!
          .write(to: seqDir.appendingPathComponent("frame_000.tiff"))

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

        // the shovel finds its blobs in the subtraction image, one channel of 16 bits: a stored one spares it the alignment
        let samples = 32 * 24
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: samples)
        data.initialize(repeating: 0, count: samples)
        let mat = MatWrapper(width: 32, height: 24,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                             bytesPerRow: 32 * 2, data: UnsafeMutableRawPointer(data), takeOwnership: true)
        try await accessor.save(try XCTUnwrap(PixelatedImage(mat: mat)), frameIndex: 0, as: .subtraction,
                                atSize: .original, overwrite: true)

        let saved = OutlierGroups(frameIndex: 0, config: config)
        await saved.add(group(id: 1, at: 2))
        await saved.add(group(id: 2, at: 10))
        await saved.add(group(id: 3, at: 18))
        let third = await saved.get(with: 3)
        await saved.dumpInTrash([try XCTUnwrap(third)])
        let outliersDir = await frame.outliersDirname
        try await saved.writeOutliersBinary(to: outliersDir)
        try await saved.write(to: config.outlierOutputDirname)
        try await frame.loadOutliers(loadOnly: true)

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: 1)
        model.frames[0].frame = frame

        try setPermissions(0o555, under: outliersDir)
        return Fixture(model: model, frame: frame, dir: dir, outliersDir: outliersDir)
    }

    private func setPermissions(_ mode: Int, under dir: String) throws {
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: dir)
    }

    private func remove(_ f: Fixture) {
        try? setPermissions(0o755, under: f.outliersDir)
        try? fm.removeItem(at: f.dir)
    }

    private func assertReported(_ f: Fixture, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if f.model.showErrorAlert { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(f.model.showErrorAlert, "no report", file: file, line: line)
        // the report names the file or folder that could not be written
        XCTAssertTrue(f.model.errorMessage.localizedCaseInsensitiveContains("permission"),
                      f.model.errorMessage, file: file, line: line)
    }

    private let everything = BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 31, y: 23))

    func testTrashBoxReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.frames[0].dumpInTrash(between: .zero, and: CGPoint(x: 31, y: 23))
        try await assertReported(f)
    }

    func testTrashTapReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.frames[0].dumpInTrash(group(id: 1, at: 2))
        try await assertReported(f)
    }

    /// The group is in the trash in memory even though the write failed, so the frame still has an edit to save.
    func testAFailedTrashWriteLeavesTheFrameMarked() async throws {
        let f = try await fixture()
        defer { remove(f) }
        let before = await f.frame.hasUnsavedEdits()
        XCTAssertFalse(before)
        await f.model.frames[0].setOutlierGroups()
        f.model.frames[0].dumpInTrash(group(id: 1, at: 2))
        try await assertReported(f)
        let after = await f.frame.hasUnsavedEdits()
        XCTAssertTrue(after)
    }

    func testGetFromTrashReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.frames[0].extractDust(between: .zero, and: CGPoint(x: 31, y: 23))
        try await assertReported(f)
    }

    func testRazorReportsAndClearsTheSelection() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.selectionStart = CGPoint(x: 3, y: 3)
        f.model.selectionEnd = CGPoint(x: 4, y: 4)
        await f.model.razor(f.model.frames[0],
                            in: BoundingBox(min: Coord(x: 3, y: 3), max: Coord(x: 4, y: 4)))
        try await assertReported(f)
        XCTAssertNil(f.model.selectionStart)
        XCTAssertNil(f.model.selectionEnd)
    }

    func testShovelReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        await shovelFrame(to: f.frame, in: everything, with: f.model)
        try await assertReported(f)
    }

    func testSetAllReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.setAllFrameOutliers(in: f.model.frames[0], to: true, renderImmediately: false)
        try await assertReported(f)
    }

    func testSetUndecidedReports() async throws {
        let f = try await fixture()
        defer { remove(f) }
        f.model.setUndecidedFrameOutliers(in: f.model.frames[0], to: true, renderImmediately: false)
        try await assertReported(f)
    }
}
