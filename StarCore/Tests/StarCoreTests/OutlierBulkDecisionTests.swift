import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// A decision made over many frames reaches a frame whose groups are not in memory, and leaves its
/// other saved decisions alone.
final class OutlierBulkDecisionTests: FrameHarnessTestCase {

    private func makeGroup(id: UInt16, at origin: Int, frameIndex: Int = 0) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: origin, y: origin), max: Coord(x: origin + 3, y: origin + 3))
        var pixelSet: Set<SortablePixel> = []
        for y in origin..<(origin + 4) { for x in origin..<(origin + 4) {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        return OutlierGroup(id: id, size: 16, brightness: 1000, bounds: bounds, frameIndex: frameIndex,
                            imageWidth: 128, imageHeight: 128,
                            pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
    }

    /// Groups 1 (remove), 2 (keep) and 3 (undecided) saved, loaded once and released again.
    private func releasedFrame(named name: String) async throws -> FrameOutlierProcessor {
        let h = try await FrameHarness.make(frameCount: 1, width: 128, height: 128, named: name)
        harness = h
        let outlier = await h.frames[0].outlierProcessor
        let saved = OutlierGroups(frameIndex: 0, config: h.config)
        let a = makeGroup(id: 1, at: 10), b = makeGroup(id: 2, at: 30), c = makeGroup(id: 3, at: 50)
        _ = await a.shouldRemove(.userSelected(true))
        _ = await b.shouldRemove(.userSelected(false))
        await saved.add(a); await saved.add(b); await saved.add(c)
        try await saved.writeOutliersBinary(to: await outlier.outliersDirname)
        try await saved.write(to: h.config.outlierOutputDirname)

        try await outlier.loadOutliers(loadOnly: true)
        let released = await outlier.releaseOutlierGroups()
        XCTAssertTrue(released)
        return outlier
    }

    /// The decisions as a reopened sequence would read them.
    private func decisionsOnDisk(_ outlier: FrameOutlierProcessor) async throws -> [UInt16: RemoveReason?] {
        let loaded = try await outlier.loadOutliersFromBinaryFile()
        let groups = try XCTUnwrap(loaded)
        var ret: [UInt16: RemoveReason?] = [:]
        for (id, group) in await groups.getMembers() { ret[id] = await group.shouldRemove() }
        return ret
    }

    func testAnOverlappingDecisionOnAReleasedFrameKeepsTheOtherDecisions() async throws {
        let outlier = try await releasedFrame(named: "bulkoverlap")

        let changed = await outlier.userSelectAllOutliers(toShouldRemove: true,
                                                          overlapping: makeGroup(id: 9, at: 50, frameIndex: 1))
        XCTAssertTrue(changed)
        await outlier.writeOutliersRemoveReasons()

        let decisions = try await decisionsOnDisk(outlier)
        XCTAssertEqual(decisions, [1: .userSelected(true), 2: .userSelected(false), 3: .userSelected(true)])
    }

    func testAnUnsavedOverlappingDecisionKeepsTheGroupsLoaded() async throws {
        let outlier = try await releasedFrame(named: "bulkoverlapheld")

        _ = await outlier.userSelectAllOutliers(toShouldRemove: true,
                                                overlapping: makeGroup(id: 9, at: 50, frameIndex: 1))
        let released = await outlier.releaseOutlierGroups()
        XCTAssertFalse(released, "the decision is not saved yet")
    }

    func testABetweenDecisionActsOnAReleasedFrame() async throws {
        let outlier = try await releasedFrame(named: "bulkbetween")

        try await outlier.userSelectAllOutliers(toShouldRemove: false,
                                                between: CGPoint(x: 45, y: 45),
                                                and: CGPoint(x: 60, y: 60),
                                                includingTrash: false)
        await outlier.writeOutliersRemoveReasons()

        let decisions = try await decisionsOnDisk(outlier)
        XCTAssertEqual(decisions, [1: .userSelected(true), 2: .userSelected(false), 3: .userSelected(false)])
    }

    func testPromotingDustOnAReleasedFrameKeepsItsGroups() async throws {
        let outlier = try await releasedFrame(named: "bulkdust")

        _ = try await outlier.promoteDust(in: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 127, y: 127)))

        let decisions = try await decisionsOnDisk(outlier)
        XCTAssertEqual(decisions, [1: .userSelected(true), 2: .userSelected(false), 3: nil])
    }

    func testAnUnreadableFileIsNotWrittenOver() async throws {
        let outlier = try await releasedFrame(named: "bulkdamaged")
        let dir = await outlier.outliersDirname
        let binary = URL(fileURLWithPath: "\(dir)/\(BlobBinarySaver.outlierBinaryFilename)")
        let paint = URL(fileURLWithPath: "\(dir)/\(OutlierGroups.outlierGroupPaintJsonFilename)")
        let damaged = Data(try Data(contentsOf: binary).dropLast(5))
        try damaged.write(to: binary)
        let paintBefore = try Data(contentsOf: paint)

        let changed = await outlier.userSelectAllOutliers(toShouldRemove: false,
                                                          overlapping: makeGroup(id: 9, at: 10, frameIndex: 1))
        XCTAssertFalse(changed)
        await outlier.writeOutliersRemoveReasons()
        do {
            _ = try await outlier.promoteDust(in: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 9, y: 9)))
            XCTFail("promoting must not write over the file")
        } catch {}

        XCTAssertEqual(try Data(contentsOf: binary), damaged)
        XCTAssertEqual(try Data(contentsOf: paint), paintBefore)
    }
}
