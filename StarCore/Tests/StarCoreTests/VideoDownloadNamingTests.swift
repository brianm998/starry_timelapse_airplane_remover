import XCTest
import StarCore

final class VideoDownloadNamingTests: XCTestCase {
    private typealias Naming = VideoDownloadNaming

    func testSuggestedName() {
        func name(_ header: String?, _ path: String = "a/my%20clip.mov") -> String {
            Naming.suggestedName(contentDisposition: header,
                                 finalURL: URL(string: "https://example.com/" + path)!,
                                 contentType: nil)
        }
        XCTAssertEqual(name("attachment; filename=x; filename*=UTF-8''my%20file.mp4"), "my_file.mp4")
        XCTAssertEqual(name("attachment; filename*=UTF-8'en'a%2Fb.mov; filename=x"), "b.mov")
        XCTAssertEqual(name("attachment; filename=\"../../etc/passwd\""), "passwd")
        XCTAssertEqual(name("attachment; filename=a/b.mov"), "b.mov")
        XCTAssertEqual(name("attachment; filename=\"a\\my;clip.mov\""), "my_clip.mov")
        XCTAssertEqual(name(nil), "my_clip.mov")
        XCTAssertEqual(name(nil, ""), "video")
        XCTAssertEqual(name("attachment; filename=..", ""), "video")
    }

    func testExtension() {
        func ext(_ format: String?, _ type: String?, _ name: String = "clip.webm") -> String? {
            Naming.extensionFor(name: name, contentType: type, ffprobeFormatName: format)
        }
        for known in videoFileExtensions {
            XCTAssertEqual(ext("avi", "video/mp4", "clip." + known.uppercased()), known)
        }
        let mp4 = "mov,mp4,m4a,3gp,3g2,mj2"
        XCTAssertEqual(ext(mp4, "video/quicktime"), "mov")
        for (format, expected) in [(mp4, "mp4"), ("matroska,webm", "mkv"), ("avi", "avi"),
                                   ("mpeg", "mpg"), ("mpegts", "mpg")] {
            XCTAssertEqual(ext(format, "video/webm"), expected)
        }
        for (type, expected) in [("mp4", "mp4"), ("quicktime", "mov"), ("x-matroska", "mkv"),
                                 ("webm", "mkv"), ("x-msvideo", "avi"), ("mpeg", "mpg")] {
            XCTAssertEqual(ext(nil, "video/" + type), expected)
        }
        XCTAssertNil(ext(nil, "text/plain"))
    }

    func testUniquePath() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        func path() -> String {
            Naming.uniquePath(directory: directory.path, baseName: "clip", fileExtension: "mov")
        }
        XCTAssertEqual(path(), directory.path + "/clip.mov")
        try Data().write(to: URL(fileURLWithPath: path()))
        XCTAssertEqual(path(), directory.path + "/clip (2).mov")
        try Data().write(to: URL(fileURLWithPath: path() + ".partial"))
        XCTAssertEqual(path(), directory.path + "/clip (3).mov")
    }
}
