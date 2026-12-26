import XCTest
import Foundation
@testable import StarCppBridge

/// A durable write whose flush fails must not replace the file that is there.
final class DurableWriteFlushTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DurableWriteFlushTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        mat_wrapper_debug_fail_fsync(0)
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private var image: MatWrapper {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
        data.initialize(repeating: 7, count: 16)
        return MatWrapper(width: 4, height: 4,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                          bytesPerRow: 4,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    /// A destination that holds something recognisable.
    private func existingFile() throws -> URL {
        let url = scratch.appendingPathComponent("out.tiff")
        try Data("old".utf8).write(to: url)
        return url
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: scratch.path)
    }

    func testAFailedFlushLeavesTheOldFileAndNoTemporary() throws {
        let url = try existingFile()
        mat_wrapper_debug_fail_fsync(EIO)

        XCTAssertFalse(image.write(to: url.path))

        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
        XCTAssertEqual(try names(), ["out.tiff"])
    }

    func testAFileSystemWithoutFsyncStillWrites() throws {
        for error in [EINVAL, ENOTSUP] {
            let url = try existingFile()
            mat_wrapper_debug_fail_fsync(error)

            XCTAssertTrue(image.write(to: url.path), "errno \(error)")

            XCTAssertNotEqual(try Data(contentsOf: url), Data("old".utf8))
        }
    }
}
