import XCTest
@testable import StarCore

/// A render must never write its video over a file it is made from: ffmpeg runs with `-y` and reads
/// the frames through a concat list, so nothing else would stop it.
final class VideoRenderTargetTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
          .appendingPathComponent("VideoRenderTarget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func plant(_ relative: String, _ text: String = "original") throws -> String {
        let path = root.appendingPathComponent(relative).path
        try FileManager.default.createDirectory(atPath: path.pathDeletingLastComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func config() -> Config {
        var config = Config(outputPath: root.appendingPathComponent("out").path,
                            imageSequenceName: "seq", imageSequencePath: root.path,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        return config
    }

    // MARK: - targetRefusal

    func testNoRefusalForATargetThatDoesNotExistOrIsDistinct() throws {
        let frame = try plant("seq/a.tif")
        let other = try plant("other.mov")
        XCTAssertNil(VideoExport.targetRefusal(target: root.path + "/new.mov", sourceVideoPath: nil, inputs: [frame]))
        XCTAssertNil(VideoExport.targetRefusal(target: other, sourceVideoPath: frame, inputs: [frame]))
    }

    func testRefusalForTheSourceVideoAnInputAndASpellingOfIt() throws {
        let frame = try plant("seq/a.tif")
        let video = try plant("clip.mov")
        XCTAssertNotNil(VideoExport.targetRefusal(target: video, sourceVideoPath: video, inputs: []))
        XCTAssertNotNil(VideoExport.targetRefusal(target: frame, sourceVideoPath: nil, inputs: [frame]))
        XCTAssertNotNil(VideoExport.targetRefusal(target: root.path + "/seq/../seq/a.tif", sourceVideoPath: nil,
                                                  inputs: [frame]))
    }

    // MARK: - renderOutputVideo

    private func assertRefused(_ target: String, config: Config, sources: [String],
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try Data(contentsOf: URL(fileURLWithPath: target))
        do {
            try await renderOutputVideo(config: config, sourceFilenames: sources, videoPath: target)
            XCTFail("rendering over \(target) should have been refused", file: file, line: line)
        } catch {
            XCTAssertTrue("\(error)".contains(target), "\(error)", file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), before, file: file, line: line)
    }

    func testRenderRefusesAnInputFrame() async throws {
        let input = try plant("seq/a.tif")
        try await assertRefused(input, config: config(), sources: [input])
    }

    func testRenderRefusesAnOutputFrame() async throws {
        let input = try plant("seq/a.tif")
        let cfg = config()
        let output = try plant("\(cfg.outputSequenceDirname.dropFirst(root.path.count + 1))/a.tif")
        try await assertRefused(output, config: cfg, sources: [input])
    }

    func testRenderRefusesTheSourceVideo() async throws {
        let input = try plant("seq/a.tif")
        let video = try plant("clip.mov")
        let cfg = { () -> Config in var c = self.config(); c.sourceVideoPath = video; return c }()
        let output = cfg.outputSequenceDirname
        _ = try plant("\(output.dropFirst(root.path.count + 1))/a.tif")
        try await assertRefused(video, config: cfg, sources: [input])
    }
}
