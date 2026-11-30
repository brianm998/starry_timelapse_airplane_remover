import XCTest
import Foundation
@testable import StarCore

/// The path helpers answer as `NSString` does on Darwin, and answer one-character paths at all on Linux, where
/// asking `NSString` kills the process.
final class PathStringsTests: XCTestCase {

    private typealias Answers = (last: String, parent: String, ext: String, stem: String)

    private let short: [(String, Answers)] = [
        ("",    ("",  "",  "", "")),
        ("/",   ("/", "/", "", "/")),
        ("//",  ("/", "/", "", "/")),
        ("a",   ("a", "",  "", "a")),
        ("a/",  ("a", "",  "", "a")),
        ("a//", ("a", "",  "", "a")),
        (".",   (".", "",  "", ".")),
        ("é",   ("é", "",  "", "é")),
    ]

    func testShortPaths() {
        for (path, expected) in short {
            XCTAssertEqual(path.pathLastComponent, expected.last, "last of '\(path)'")
            XCTAssertEqual(path.pathDeletingLastComponent, expected.parent, "parent of '\(path)'")
            XCTAssertEqual(path.pathFileExtension, expected.ext, "extension of '\(path)'")
            XCTAssertEqual(path.pathDeletingExtension, expected.stem, "stem of '\(path)'")
        }
    }

    func testLongerPaths() {
        XCTAssertEqual("/a".pathLastComponent, "a")
        XCTAssertEqual("/a".pathDeletingLastComponent, "/")
        XCTAssertEqual("a/b".pathDeletingLastComponent, "a")
        XCTAssertEqual("a/b/".pathLastComponent, "b")
        XCTAssertEqual("dir/image.tif".pathFileExtension, "tif")
        XCTAssertEqual("dir/image.tif".pathDeletingExtension, "dir/image")
        XCTAssertEqual("ab".pathDeletingLastComponent, "")
    }

#if canImport(Darwin)
    /// The expectations above for short strings are Darwin's own answers.
    func testShortPathsMatchDarwin() {
        for (path, expected) in short {
            let ns = path as NSString
            XCTAssertEqual(ns.lastPathComponent, expected.last, "last of '\(path)'")
            XCTAssertEqual(ns.deletingLastPathComponent, expected.parent, "parent of '\(path)'")
            XCTAssertEqual(ns.pathExtension, expected.ext, "extension of '\(path)'")
            XCTAssertEqual(ns.deletingPathExtension, expected.stem, "stem of '\(path)'")
        }
    }
#endif
}
