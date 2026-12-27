import XCTest
import Foundation
@testable import StarCppBridge

/// What the GPU pools keep, over fake sizes: the rule is the same with or without a GPU.
final class SizedFreeListTests: XCTestCase {

    /// Gives a build of `sizes` (bytes, which are also the keys), capped as the texture pool caps it.
    private func give(_ sizes: [Int], to list: inout SizedFreeList<Int>) {
        let cap = 2 * sizes.reduce(0, +)
        for size in sizes {
            list.give(size, key: size, bytes: size, building: Set(sizes), cap: cap)
        }
    }

    func testASmallerBuildAfterALargerOneIsPooled() {
        var list = SizedFreeList<Int>()
        give([4000, 4000, 1000], to: &list)
        give([400, 400, 100], to: &list)

        XCTAssertEqual(list.count(of: 400), 2)
        XCTAssertEqual(list.count(of: 100), 1)
        XCTAssertLessThanOrEqual(list.heldBytes, 1800)
    }

    func testOtherSizesStayWhileThereIsRoom() {
        var list = SizedFreeList<Int>()
        give([100], to: &list)
        give([400, 400], to: &list)

        XCTAssertEqual(list.count(of: 100), 1)
        XCTAssertEqual(list.count(of: 400), 2)
        XCTAssertEqual(list.heldBytes, 900)
    }

    func testTheReturningBuildsOwnSizesAreNotEvicted() {
        var list = SizedFreeList<Int>()
        XCTAssertTrue(list.give(1, key: 100, bytes: 100, building: [100], cap: 150))
        XCTAssertFalse(list.give(2, key: 100, bytes: 100, building: [100], cap: 150))
        XCTAssertEqual(list.take(100), 1)
        XCTAssertEqual(list.heldBytes, 0)
        XCTAssertNil(list.take(100))
    }

    func testAnItemThatCanNeverFitEvictsNothing() {
        var list = SizedFreeList<Int>()
        list.give(1, key: 100, bytes: 100, building: [100], cap: 200)
        XCTAssertFalse(list.give(2, key: 300, bytes: 300, building: [300], cap: 200))
        XCTAssertEqual(list.count(of: 100), 1)
    }

    func testPerKeyLimitAndRemoveAll() {
        var list = SizedFreeList<Int>()
        for item in 0..<3 {
            list.give(item, key: 10, bytes: 10, building: [10], cap: 1000, perKey: 2)
        }
        XCTAssertEqual(list.count(of: 10), 2)
        list.removeAll()
        XCTAssertEqual(list.heldBytes, 0)
        XCTAssertEqual(list.count(of: 10), 0)
    }
}
