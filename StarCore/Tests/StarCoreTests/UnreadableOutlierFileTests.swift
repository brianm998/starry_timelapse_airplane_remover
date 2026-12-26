import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// A saved outlier file that is there but cannot be read fails its frame, and is never detected over.
/// A frame with no file is detected as before (docs/decisions/3815).
final class UnreadableOutlierFileTests: FrameHarnessTestCase {

    private func group(id: UInt16, at origin: Int) -> OutlierGroup {
        var pixelSet: Set<SortablePixel> = []
        for y in origin..<origin+4 { for x in origin..<origin+4 {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        return OutlierGroup(id: id, size: 16, brightness: 1000,
                            bounds: BoundingBox(min: Coord(x: origin, y: origin), max: Coord(x: origin+3, y: origin+3)),
                            frameIndex: 0, imageWidth: 128, imageHeight: 96,
                            pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
    }

    private func harness(named name: String) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: 1, named: name) { config, _ in
            config.horizonDetectionEnabled = false
            config.cleanMethod = .selective
            config.useGPUForMerge = false
        }
        harness = h
        return h
    }

    /// Two members and a trashed group, saved, and the directory they are in.
    private func save(_ h: FrameHarness) async throws -> String {
        let dir = await h.frame.outliersDirname
        let groups = OutlierGroups(frameIndex: 0, config: h.config)
        await groups.add(group(id: 1, at: 10))
        await groups.add(group(id: 2, at: 30))
        await groups.dumpInTrash(group(id: 3, at: 50))
        try await groups.writeOutliersBinary(to: dir)
        return dir
    }

    private func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

    private func write(_ data: Data, to path: String) throws { try data.write(to: URL(fileURLWithPath: path)) }

    private func assertRunFails(_ h: FrameHarness, naming path: String,
                                file: StaticString = #filePath, line: UInt = #line) async {
        let errors = FrameErrorLog()
        await OutlierOp(frame: h.frame) { errors.append($0) }.asyncExecute()
        XCTAssertTrue(errors.elements().contains { $0.contains(path) },
                      "the outlier op must fail: \(errors.elements())", file: file, line: line)
        let groups = await h.frame.getOutlierGroups()
        XCTAssertNil(groups, "nothing may stand in for the saved groups", file: file, line: line)

        let mergeErrors = FrameErrorLog()
        await MergeOp(frame: h.frame) { mergeErrors.append($0) }.asyncExecute()
        XCTAssertFalse(mergeErrors.elements().isEmpty, "the merge must fail", file: file, line: line)
        XCTAssertFalse(h.frame.outputFileExistsOnDisk(), file: file, line: line)
    }

    func testARunFailsADamagedFrameAndLeavesTheFileAsItWas() async throws {
        let h = try await harness(named: "unreadable")
        let dir = try await save(h)
        let path = "\(dir)/\(BlobBinarySaver.outlierBinaryFilename)"
        let damaged = try bytes(path).dropLast(5)
        try write(Data(damaged), to: path)
        // what a detection would need, so that only the refusal keeps it from writing
        try h.plantImage(FrameHarness.grayImage(width: 128, height: 96, rows: [:]), ofType: .subtraction)

        await assertRunFails(h, naming: path)
        XCTAssertEqual(try bytes(path), Data(damaged))

        do {
            try await h.frame.findOutliers(within: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 9, y: 9)))
            XCTFail("the shovel must not write over the file")
        } catch {}
        XCTAssertEqual(try bytes(path), Data(damaged))
    }

    func testADamagedTrashFileFailsTheFrameToo() async throws {
        let h = try await harness(named: "unreadabletrash")
        let dir = try await save(h)
        let path = "\(dir)/\(BlobBinarySaver.trashBinaryFilename)"
        let damaged = Data(try bytes(path).dropLast(2))
        try write(damaged, to: path)

        await assertRunFails(h, naming: path)
        XCTAssertEqual(try bytes(path), damaged)
    }

    func testAFrameWithNoFileIsStillDetected() async throws {
        let h = try await harness(named: "nofile")
        try h.plantImage(FrameHarness.grayImage(width: 128, height: 96, rows: [:]), ofType: .subtraction)
        let dir = await h.frame.outliersDirname

        let errors = FrameErrorLog()
        await OutlierOp(frame: h.frame) { errors.append($0) }.asyncExecute()
        XCTAssertEqual(errors.elements(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(dir)/\(BlobBinarySaver.outlierBinaryFilename)"),
                      "detection writes the file")
    }

    func testAFileCutAtAnyByteThrows() async throws {
        let h = try await harness(named: "cut")
        let dir = try await save(h)
        for (name, members) in [(BlobBinarySaver.outlierBinaryFilename, 2),
                                (BlobBinarySaver.trashBinaryFilename, 1)] {
            let path = "\(dir)/\(name)"
            let whole = try bytes(path)
            for length in 0..<whole.count {
                try write(Data(whole.prefix(length)), to: path)
                do {
                    _ = try await OutlierGroups(at: 0, fromOutlierDir: dir, config: h.config)
                    XCTFail("\(name) cut to \(length) of \(whole.count) bytes loaded")
                } catch let error as OutlierFileUnreadable {
                    XCTAssertEqual(error.path, path)
                }
            }
            try write(whole, to: path)
            let loaded = try await OutlierGroups(at: 0, fromOutlierDir: dir, config: h.config)
            let count = name == BlobBinarySaver.outlierBinaryFilename
              ? await loaded.getMembers().count : await loaded.getTrash().count
            XCTAssertEqual(count, members)
        }
    }
}
