import XCTest
import Foundation
@testable import StarCppBridge

/// The majority vote over horizon mask files, where a mask of another size is left out.
final class HorizonMaskAccumulationTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("HorizonMaskAccumulationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// An 8-bit mask file, white in its first `skyColumns` columns.
    private func mask(_ name: String, width: Int = 8, height: Int = 4, skyColumns: Int) -> String {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
        for i in 0..<(width * height) { data[i] = i % width < skyColumns ? 255 : 0 }
        let wrapper = MatWrapper(width: width, height: height,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                                 bytesPerRow: width,
                                 data: UnsafeMutableRawPointer(data),
                                 takeOwnership: true)
        let path = scratch.appendingPathComponent("\(name).tiff").path
        XCTAssertTrue(wrapper.write(to: path))
        return path
    }

    private func assertMajorityOfTheTwo(_ files: [String], odd: Int,
                                        file: StaticString = #filePath, line: UInt = #line) throws
    {
        let outcome = ImageAligner.accumulateFromFiles(nil, filenames: files)
        XCTAssertEqual(outcome.loaded, files.indices.map { $0 != odd }, file: file, line: line)
        let total = try XCTUnwrap(outcome.total, file: file, line: line)
        let vote = try XCTUnwrap(ImageAligner.finalizeHorizonAccumulation(total, totalCount: 2),
                                 file: file, line: line)
        XCTAssertEqual(vote.cols, 8, file: file, line: line)
        XCTAssertEqual(vote.rows, 4, file: file, line: line)
        // Two of two is sky and one of two is not, so only the columns both call sky survive.
        let pixels = try XCTUnwrap(vote.dataPtr, file: file, line: line).assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual((0..<8).map { pixels[$0] }, [255, 255, 255, 0, 0, 0, 0, 0],
                       file: file, line: line)
    }

    func testAMaskOfAnotherSizeIsNotInTheVoteWhereverItComes() throws {
        let a = mask("a", skyColumns: 3)
        let b = mask("b", skyColumns: 5)
        let odd = mask("odd", width: 6, height: 5, skyColumns: 6)
        try assertMajorityOfTheTwo([a, odd, b], odd: 1)
        try assertMajorityOfTheTwo([odd, a, b], odd: 0)
        try assertMajorityOfTheTwo([a, b, odd], odd: 2)
    }

    private func values(_ total: MatWrapper) throws -> [Int32] {
        let pixels = try XCTUnwrap(total.dataPtr).assumingMemoryBound(to: Int32.self)
        return (0..<(total.cols * total.rows)).map { pixels[$0] }
    }

    func testASizeMismatchLeavesTheRunningTotalUntouched() throws {
        let first = ImageAligner.accumulateFromFiles(nil, filenames: [mask("a", skyColumns: 3)])
        let running = try XCTUnwrap(first.total)
        let before = try values(running)

        let outcome = ImageAligner.accumulateFromFiles(
          running, filenames: [mask("odd", width: 6, height: 5, skyColumns: 6)])

        XCTAssertEqual(outcome.loaded, [false])
        XCTAssertEqual(try values(running), before)
        XCTAssertEqual(try values(try XCTUnwrap(outcome.total)), before)
    }

    func testARunningTotalIsAddedToInPlace() throws {
        let first = ImageAligner.accumulateFromFiles(nil, filenames: [mask("a", skyColumns: 3)])
        let running = try XCTUnwrap(first.total)

        let outcome = ImageAligner.accumulateFromFiles(
          running, filenames: [mask("b", skyColumns: 5),
                               mask("odd", width: 6, skyColumns: 6),
                               mask("c", skyColumns: 1)])

        XCTAssertEqual(outcome.loaded, [true, false, true])
        let row: [Int32] = [3, 2, 2, 1, 1, 0, 0, 0]
        let expected = Array([[Int32]](repeating: row, count: 4).joined())
        XCTAssertEqual(try values(try XCTUnwrap(outcome.total)), expected)
        XCTAssertEqual(try values(running), expected)
    }

    func testARunningTotalSettlesTheSize() throws {
        let first = ImageAligner.accumulateFromFiles(nil, filenames: [mask("a", skyColumns: 3)])
        let odd = [mask("o1", width: 6, skyColumns: 6), mask("o2", width: 6, skyColumns: 6)]
        let outcome = ImageAligner.accumulateFromFiles(first.total, filenames: odd)
        XCTAssertEqual(outcome.loaded, [false, false])
        XCTAssertEqual(outcome.total?.cols, 8)
    }
}
