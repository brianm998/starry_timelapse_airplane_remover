import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// `OutlierGroups.add(blobs:within:)` must not overflow `UInt16` ids on a crowded frame.
final class OutlierGroupsAddTests: XCTestCase {

    private func blob(x: Int, id: Int32) -> Blob {
        Blob([SortablePixel(x: x, y: 5, value: .sixteenBit(1000))], id: id, frameIndex: 0)
    }

    private func group(x: Int, id: UInt16, config: Config) async -> OutlierGroup {
        await blob(x: x, id: Int32(id)).outlierGroup(at: 0, withId: id,
                                                     imageWidth: 10_000, imageHeight: 100)
    }

    /// Bounds far from every pixel used here, so existing groups are all kept.
    private let bounds = BoundingBox(min: Coord(x: 9_000, y: 50), max: Coord(x: 9_010, y: 60))

    func testAddingPastTheLastIdReusesFreeIdsAndDoesNotTrap() async {
        var config = Config()
        config.imageWidth = 10_000
        config.imageHeight = 100
        let groups = OutlierGroups(frameIndex: 0, config: config)
        await groups.add(await group(x: 1, id: 65_534, config: config))
        for id in UInt16(1)...UInt16(5) { await groups.add(await group(x: Int(id) + 10, id: id, config: config)) }

        var new: [Int32: Blob] = [:]
        for i in 0..<3 { new[Int32(i + 1)] = blob(x: 100 + i, id: Int32(i + 1)) }
        await groups.add(blobs: new, within: bounds)

        let members = await groups.members
        XCTAssertEqual(members.count, 9)
        XCTAssertNotNil(members[65_534])
        XCTAssertTrue(members.keys.allSatisfy { $0 >= 1 && $0 <= 65_534 })
    }

    func testNoFreeIdDropsTheLeftovers() async {
        var config = Config()
        config.imageWidth = 10_000
        config.imageHeight = 100
        let groups = OutlierGroups(frameIndex: 0, config: config)
        var all: [OutlierGroup] = []
        for id in UInt16(1)...UInt16(65_533) { all.append(await group(x: Int(id % 5000), id: id, config: config)) }
        await groups.add(all)

        var new: [Int32: Blob] = [:]
        new[1] = blob(x: 100, id: 1)
        new[2] = Blob([SortablePixel(x: 101, y: 5, value: .sixteenBit(1000)),
                       SortablePixel(x: 102, y: 5, value: .sixteenBit(1000))], id: 2, frameIndex: 0)
        await groups.add(blobs: new, within: bounds)

        let members = await groups.members
        XCTAssertEqual(members.count, 65_534)
        // the larger blob got the last free id
        XCTAssertEqual(members[65_534]?.size, 2)
    }

    // MARK: - groups cut by the box keep their decision

    /// A box over the right half of `straddling`'s group.
    private let cut = BoundingBox(min: Coord(x: 15, y: 0), max: Coord(x: 30, y: 10))

    private var straddleConfig: Config {
        var config = Config()
        config.useGPUForMerge = false
        config.imageWidth = 100
        config.imageHeight = 100
        return config
    }

    /// A group with one pixel outside `cut` and one inside it.
    private func straddling(id: UInt16) async -> OutlierGroup {
        await Blob([SortablePixel(x: 10, y: 5, value: .sixteenBit(1000)),
                    SortablePixel(x: 20, y: 5, value: .sixteenBit(1000))], id: Int32(id), frameIndex: 0)
          .outlierGroup(at: 0, withId: id, imageWidth: 100, imageHeight: 100)
    }

    /// Cuts a member and a trashed group, each decided as `reason`, and checks what is left.
    private func assertCutKeeps(_ reason: RemoveReason?, file: StaticString = #filePath, line: UInt = #line) async {
        let groups = OutlierGroups(frameIndex: 0, config: straddleConfig)
        let member = await straddling(id: 1)
        let trashed = await straddling(id: 2)
        if let reason {
            _ = await member.shouldRemove(reason)
            _ = await trashed.shouldRemove(reason)
        }
        await groups.add(member)
        await groups.dumpInTrash(trashed)

        await groups.add(blobs: [:], within: cut)

        let newMember = await groups.members[1]
        let newTrashed = await groups.trash[2]
        for group in [newMember, newTrashed] {
            XCTAssertEqual(group?.size, 1, file: file, line: line)
            let kept = await group?.shouldRemove()
            XCTAssertEqual(kept, reason, file: file, line: line)
        }
    }

    func testCutGroupStaysMarkedRemove() async {
        await assertCutKeeps(.userSelected(true))
        await assertCutKeeps(.fromClassifier(0.75))
    }

    func testCutGroupStaysMarkedKeep() async {
        await assertCutKeeps(.userSelected(false))
        await assertCutKeeps(.fromClassifier(-0.75))
    }

    func testCutUndecidedGroupStaysUndecided() async {
        await assertCutKeeps(nil)
    }

    func testCutGroupDecisionSurvivesSaveAndLoad() async throws {
        let dir = FileManager.default.temporaryDirectory
          .appendingPathComponent("OutlierGroupsAddTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let frameDir = dir.appendingPathComponent("0").path

        let config = straddleConfig
        let groups = OutlierGroups(frameIndex: 0, config: config)
        let removed = await straddling(id: 1)
        _ = await removed.shouldRemove(.userSelected(true))
        let keptGroup = await straddling(id: 2)
        _ = await keptGroup.shouldRemove(.userSelected(false))
        await groups.add([removed, keptGroup])

        await groups.add(blobs: [:], within: cut)
        try await groups.writeOutliersBinary(to: frameDir)
        try await groups.write(to: dir.path)

        let loaded = try await OutlierGroups(at: 0, fromOutlierDir: frameDir, config: config)
        let first = await loaded.members[1]?.shouldRemove()
        let second = await loaded.members[2]?.shouldRemove()
        XCTAssertEqual(first, .userSelected(true))
        XCTAssertEqual(second, .userSelected(false))
    }
}
