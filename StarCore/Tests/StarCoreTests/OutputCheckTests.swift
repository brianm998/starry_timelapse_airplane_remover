import XCTest
@testable import StarCore

final class OutputCheckTests: XCTestCase {
    func testListsOnlyFramesWithoutAFinal() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("OutputCheckTests-\(UUID().uuidString)")
        let seq = root.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seq, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<3 {
            XCTAssertTrue(FileManager.default.createFile(atPath: seq.appendingPathComponent("f\(i).jpg").path,
                                                         contents: Data([0])))
        }
        let config = Config(outputPath: root.path, imageSequenceName: "seq",
                            imageSequencePath: root.path, writeOutlierGroupFiles: false,
                            writeFramePreviewFiles: false, writeFrameProcessedPreviewFiles: false,
                            writeFrameThumbnailFiles: false)
        let accessor = ImageAccessor(
          config: config,
          imageSequence: try ImageSequence(dirname: seq.path, supportedImageFileTypes: [".jpg"]),
          frameIndexToBaseNameMap: [0: "f0.jpg", 1: "f1.jpg", 2: "f2.jpg"])
        for i in [0, 2] {
            let path = try XCTUnwrap(accessor.nameForImage(frameIndex: i, ofType: .final, atSize: .original))
            try ensureParentDirectoriesExist(for: path)
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1])))
        }
        let missing = OutputCheck.missingFinals(imageAccessor: accessor, frameIndices: 0...2)
        XCTAssertEqual(missing.count, 1)
        XCTAssertTrue(missing[0].contains("1"), missing[0])
    }
}
