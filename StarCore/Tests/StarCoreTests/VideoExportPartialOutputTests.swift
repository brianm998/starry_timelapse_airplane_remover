import XCTest
@testable import StarCore

final class VideoExportPartialOutputTests: XCTestCase {
    private var dir = ""
    override func setUp() {
        dir = NSTemporaryDirectory() + "/partial-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func testANewFileIsRemoved() throws {
        let path = dir + "/a.mov"
        try Data("partial".utf8).write(to: URL(fileURLWithPath: path))
        VideoExport.removePartialOutput(at: path, before: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAChangedFileIsRemoved() throws {
        let path = dir + "/b.mov"
        try Data("old".utf8).write(to: URL(fileURLWithPath: path))
        let before = VideoExport.outputFileState(at: path)
        XCTAssertNotNil(before)
        try Data("truncated and longer".utf8).write(to: URL(fileURLWithPath: path))
        VideoExport.removePartialOutput(at: path, before: before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAnUnchangedFileIsKept() throws {
        let path = dir + "/c.mov"
        try Data("good".utf8).write(to: URL(fileURLWithPath: path))
        let before = VideoExport.outputFileState(at: path)
        VideoExport.removePartialOutput(at: path, before: before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testNothingThereIsNoState() {
        XCTAssertNil(VideoExport.outputFileState(at: dir + "/none.mov"))
        VideoExport.removePartialOutput(at: dir + "/none.mov", before: nil)
    }
}
