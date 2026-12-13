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
}
