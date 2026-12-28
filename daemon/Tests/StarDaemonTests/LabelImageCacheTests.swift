import XCTest
import StarCore
import StarCppBridge
@testable import StardLib
#if os(Windows)
import WinSDK
#endif

/// The label image is kept while a frame's outlier groups are the same ones, and written atomically.
final class LabelImageCacheTests: XCTestCase {

    private func box(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> BoundingBox {
        BoundingBox(min: Coord(x: x0, y: y0), max: Coord(x: x1, y: y1))
    }

    func testTheVersionIsStableAndIgnoresOrder() {
        let a: [(UInt16, BoundingBox, Int)] = [(1, box(0, 0, 4, 4), 10), (2, box(10, 10, 14, 14), 7), (3, box(30, 5, 33, 9), 3)]
        let shuffled = [a[2], a[0], a[1]]
        XCTAssertEqual(LabelImageCache.version(of: a, width: 100, height: 50),
                       LabelImageCache.version(of: shuffled, width: 100, height: 50))
    }

    func testAnyChangeToTheGroupsChangesTheVersion() {
        let base: [(UInt16, BoundingBox, Int)] = [(1, box(0, 0, 4, 4), 10), (2, box(10, 10, 14, 14), 7)]
        let v = LabelImageCache.version(of: base, width: 100, height: 50)
        XCTAssertNotEqual(v, LabelImageCache.version(of: Array(base.dropLast()), width: 100, height: 50), "a group was removed")
        XCTAssertNotEqual(v, LabelImageCache.version(of: base + [(3, box(1, 1, 2, 2), 1)], width: 100, height: 50), "a group was added")
        XCTAssertNotEqual(v, LabelImageCache.version(of: [(1, box(0, 0, 4, 4), 10), (2, box(10, 10, 14, 15), 7)], width: 100, height: 50), "bounds moved")
        XCTAssertNotEqual(v, LabelImageCache.version(of: [(1, box(0, 0, 4, 4), 10), (2, box(10, 10, 14, 14), 8)], width: 100, height: 50), "size changed")
        XCTAssertNotEqual(v, LabelImageCache.version(of: [(1, box(0, 0, 4, 4), 10), (9, box(10, 10, 14, 14), 7)], width: 100, height: 50), "id changed")
        XCTAssertNotEqual(v, LabelImageCache.version(of: base, width: 101, height: 50), "frame size changed")
    }

    func testTheCacheIsCurrentOnlyForTheRecordedVersionWhileTheFileExists() throws {
        let dir = NSTemporaryDirectory() + "labelcache-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/frame_0_label.png"
        let cache = LabelImageCache()

        XCTAssertFalse(cache.isCurrent(key: "s/0", version: 5, path: path), "nothing recorded yet")
        cache.record(key: "s/0", version: 5)
        XCTAssertFalse(cache.isCurrent(key: "s/0", version: 5, path: path), "the file is not there")
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1])))
        XCTAssertTrue(cache.isCurrent(key: "s/0", version: 5, path: path))
        XCTAssertFalse(cache.isCurrent(key: "s/0", version: 6, path: path), "the groups changed")
        XCTAssertFalse(cache.isCurrent(key: "s/1", version: 5, path: path), "another frame")
    }

    /// The loop that left out each box's last row and column hashed these groups to 0x488852a90b458d4.
    func testAnImageCachedByTheOldPaintingLoopIsNotReused() throws {
        let dir = try temporaryDirectory("labelold")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/frame_0_label.png"
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1])))
        let cache = LabelImageCache()
        cache.record(key: "s/0", version: 0x488852a90b458d4)

        let version = LabelImageCache.version(of: [(1, box(0, 0, 4, 4), 10)], width: 100, height: 50)
        XCTAssertFalse(cache.isCurrent(key: "s/0", version: version, path: path))
    }

    func testAtomicWriteLeavesOnlyTheFinalFile() throws {
        let dir = NSTemporaryDirectory() + "labelwrite-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/frame_3_label.png"
        var pixels = [UInt16](repeating: 0, count: 16 * 8)
        pixels[5] = 7
        try pixels.withUnsafeMutableBytes { raw in
            let mat = MatWrapper(width: 16, height: 8, cvType: 2, bytesPerRow: 32, data: raw.baseAddress!, takeOwnership: false)
            try LabelImageCache.writeAtomically(mat, to: path)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["frame_3_label.png"], "a temp file was left behind")
        let loaded = try XCTUnwrap(MatWrapper.load(fromFilename: path))
        XCTAssertEqual(loaded.cols, 16)
        XCTAssertEqual(loaded.rows, 8)
    }

    /// Writes a `width` x 4 label image in which every pixel is `id`.
    private func writeLabel(width: Int, id: UInt16, to path: String) throws {
        var pixels = [UInt16](repeating: id, count: width * 4)
        try pixels.withUnsafeMutableBytes { raw in
            let mat = MatWrapper(width: width, height: 4, cvType: 2, bytesPerRow: width * 2, data: raw.baseAddress!, takeOwnership: false)
            try LabelImageCache.writeAtomically(mat, to: path)
        }
    }

    private func temporaryDirectory(_ name: String) throws -> String {
        let dir = NSTemporaryDirectory() + "\(name)-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    #if os(Windows)
    /// The desktop client may be reading the label image as it is replaced, and Windows refuses
    /// the replace until the reader closes it.
    func testAtomicWriteWaitsForAReaderToCloseTheFile() throws {
        let dir = try temporaryDirectory("labelheld")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/frame_0_label.png"
        try writeLabel(width: 8, id: 1, to: path)

        // no FILE_SHARE_DELETE, like Java's file streams
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let handle = try XCTUnwrap(opened)
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        let reader = OpenHandle(handle)
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            CloseHandle(reader.handle)
            closed.signal()
        }
        defer { closed.wait() }

        try writeLabel(width: 16, id: 2, to: path)
        let loaded = try XCTUnwrap(MatWrapper.load(fromFilename: path))
        XCTAssertEqual(loaded.cols, 16)
    }

    private struct OpenHandle: @unchecked Sendable {
        let handle: HANDLE
        init(_ handle: HANDLE) { self.handle = handle }
    }
    #endif

    /// Rewriting over an existing file replaces it in one step: what is read back is the second image.
    func testAtomicWriteReplacesAnExistingFile() throws {
        let dir = try temporaryDirectory("labelreplace")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/x_label.png"
        try writeLabel(width: 8, id: 1, to: path)
        try writeLabel(width: 12, id: 2, to: path)
        let loaded = try XCTUnwrap(MatWrapper.load(fromFilename: path))
        XCTAssertEqual(loaded.cols, 12)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["x_label.png"])
    }

    /// The handlers answer with an error when the write throws.  A folder that is really a file cannot be written on any platform.
    func testAWriteIntoAFolderThatCannotHoldItThrows() throws {
        let dir = try temporaryDirectory("labelnofolder")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let notAFolder = "\(dir)/labels"
        XCTAssertTrue(FileManager.default.createFile(atPath: notAFolder, contents: Data([1])))
        XCTAssertThrowsError(try writeLabel(width: 8, id: 1, to: "\(notAFolder)/x_label.png"))
    }

    /// The image is written but cannot be put in place: that throws too, and the temporary file does not stay behind.
    func testAFailedReplaceThrowsAndLeavesNoTemporaryFile() throws {
        let dir = try temporaryDirectory("labelnoreplace")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/x_label.png"
        try FileManager.default.createDirectory(atPath: "\(path)/occupied", withIntermediateDirectories: true)
        XCTAssertThrowsError(try writeLabel(width: 8, id: 1, to: path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["x_label.png"])
    }

    #if !os(Windows)
    /// A folder without write permission: the earlier image stays, and the new write throws so it is not passed off as current.
    func testAWriteIntoAnUnwritableFolderThrows() throws {
        try XCTSkipIf(getuid() == 0, "root can write to a read-only folder")
        let dir = try temporaryDirectory("labelreadonly")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir)
            try? FileManager.default.removeItem(atPath: dir)
        }
        let path = "\(dir)/x_label.png"
        try writeLabel(width: 8, id: 1, to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir)
        XCTAssertThrowsError(try writeLabel(width: 12, id: 2, to: path))
    }
    #endif
}
