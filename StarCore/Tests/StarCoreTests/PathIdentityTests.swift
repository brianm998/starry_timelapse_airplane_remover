import XCTest
import Foundation
@testable import StarCore

final class PathIdentityTests: XCTestCase {
    func testSpellingsOfOneFolderAreTheSameAndOthersAreNot() throws {
        let root = FileManager.default.temporaryDirectory
          .appendingPathComponent("PathIdentity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a").path
        let b = root.appendingPathComponent("b").path
        try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: b, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: a)

        XCTAssertTrue(isSameFileSystemItem(a, a))
        XCTAssertTrue(isSameFileSystemItem(a, link))
        XCTAssertTrue(isSameFileSystemItem(a, "\(root.path)/b/../a"))
        XCTAssertFalse(isSameFileSystemItem(a, b))
        XCTAssertFalse(isSameFileSystemItem(a, "\(root.path)/missing"))
        XCTAssertFalse(isSameFileSystemItem("\(root.path)/missing", a))

        let upper = "\(root.path)/A"
        if FileManager.default.fileExists(atPath: upper) {   // case-insensitive volume
            XCTAssertTrue(isSameFileSystemItem(a, upper))
        }
    }
}
