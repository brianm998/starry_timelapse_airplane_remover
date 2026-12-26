import XCTest
import StarCppBridge
@testable import StarCore

/// `OutlierGroups` is a frame's collection of outliers, split into `members` (still candidates) and
/// `trash` (rejected), plus the row-major id image the overlap features are computed from.  556
/// lines, none of it covered.
///
/// The interesting parts are the boundaries between those three pieces: what happens to an id that
/// is in both, what the id image does when a member and a trashed group overlap, and whether a new
/// group can be handed an id that trash still holds.
final class OutlierGroupsTests: XCTestCase {

    private func config(width: Int = 100, height: Int = 80) -> Config {
        var config = Config()
        config.imageWidth = width
        config.imageHeight = height
        return config
    }

    /// A group whose `pixels` array, `pixelSet` and `bounds` all agree — see the note in
    /// OutlierGroupFeatureTests about that being one unchecked invariant.
    private func group(id: UInt16, x: Int, y: Int, width: Int = 4, height: Int = 4) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: x, y: y),
                                 max: Coord(x: x + width - 1, y: y + height - 1))
        var pixelSet: Set<SortablePixel> = []
        var pixels = [UInt16](repeating: 0, count: width * height)
        for localY in 0..<height {
            for localX in 0..<width {
                pixels[localY * width + localX] = 1000
                pixelSet.insert(SortablePixel(x: x + localX, y: y + localY,
                                              value: .sixteenBit(1000)))
            }
        }
        return OutlierGroup(id: id, size: UInt(width * height), brightness: 1000,
                            bounds: bounds, frameIndex: 0,
                            imageWidth: 1000, imageHeight: 500,
                            pixels: pixels, pixelSet: pixelSet)
    }

    private func groups(_ config: Config? = nil) -> OutlierGroups {
        OutlierGroups(frameIndex: 0, config: config ?? self.config())
    }

    // MARK: - decision changes

    /// The returned flag is what marks a frame edited, so it has to be true whenever the stored
    /// decision changes, not only when what gets removed does.
    func testAKeepIsAChangeUnlessTheUserAlreadyKeptIt() async {
        let undecided = group(id: 1, x: 10, y: 10)
        let fromUndecided = await undecided.shouldRemove(.userSelected(false))
        XCTAssertTrue(fromUndecided, "undecided to keep")
        let again = await undecided.shouldRemove(.userSelected(false))
        XCTAssertFalse(again, "user keep to user keep")

        let classified = group(id: 2, x: 20, y: 20)
        let first = await classified.shouldRemove(.fromClassifier(-1))
        XCTAssertTrue(first, "undecided to classifier keep")
        let rescored = await classified.shouldRemove(.fromClassifier(-0.5))
        XCTAssertFalse(rescored, "still the classifier's keep")
        let taken = await classified.shouldRemove(.userSelected(false))
        XCTAssertTrue(taken, "classifier keep to user keep")
        let flipped = await classified.shouldRemove(.userSelected(true))
        XCTAssertTrue(flipped, "user keep to user remove")
    }

    // MARK: - lines

    /// Every caller gets the line, however many ask at once: a second caller used to be told
    /// there was none while the first was still finding it.  Many fresh groups, since a group
    /// only races on its first answer.
    func testConcurrentCallersAllGetTheLine() async {
        for round in 0..<50 {
            let asked = group(id: 1, x: 10, y: 10, width: 40, height: 2)
            let missing = await withTaskGroup(of: Bool.self) { tasks in
                for caller in 0..<20 {
                    // every way of asking for something that depends on the line
                    tasks.addTask {
                        switch caller % 4 {
                        case 0: return await asked.line() == nil
                        case 1: return await asked.originZeroLine == nil
                        case 2: return await asked.getLineIntensityScore() == nil
                        default: return await asked.averageLineVariance() == 0xFFFFFFFF
                        }
                    }
                }
                return await tasks.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            XCTAssertEqual(missing, 0, "round \(round)")
            let searches = await asked.lineSearches
            XCTAssertEqual(searches, 1, "round \(round)")
            if missing != 0 || searches != 1 { return }
        }
    }

    func testAGroupWithNoLineAnswersNilAndOnlyLooksOnce() async {
        let dust = group(id: 1, x: 10, y: 10, width: 3, height: 3) // too small to have a line
        for _ in 0..<3 {
            let line = await dust.line()
            XCTAssertNil(line)
            let originZeroLine = await dust.originZeroLine
            XCTAssertNil(originZeroLine)
            let score = await dust.getLineIntensityScore()
            XCTAssertNil(score)
        }
        let searches = await dust.lineSearches
        XCTAssertEqual(searches, 1)
    }

    // MARK: - membership


    func testAFreshCollectionIsEmpty() async {
        let outliers = groups()
        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertTrue(members.isEmpty)
        XCTAssertTrue(trash.isEmpty)
    }

    func testAnAddedGroupIsFoundByItsId() async {
        let outliers = groups()
        await outliers.add(group(id: 7, x: 10, y: 10))

        let found = await outliers.get(with: 7)
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.id, 7)
        let absent = await outliers.get(with: 8)
        XCTAssertNil(absent)
    }

    func testAddingManyGroupsKeepsThemAllApart() async {
        let outliers = groups()
        await outliers.add((1...5).map { group(id: UInt16($0), x: $0 * 10, y: 10) })

        let members = await outliers.getMembers()
        XCTAssertEqual(members.count, 5)
        for id in UInt16(1)...5 { XCTAssertEqual(members[id]?.id, id) }
    }

    /// Keyed by id, so re-adding an id replaces rather than accumulating.
    func testAddingTheSameIdTwiceReplaces() async {
        let outliers = groups()
        await outliers.add(group(id: 3, x: 10, y: 10))
        await outliers.add(group(id: 3, x: 50, y: 50))

        let members = await outliers.getMembers()
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(members[3]?.bounds.min, Coord(x: 50, y: 50),
                       "the later group should have won")
    }

    // MARK: - trash

    func testTrashingAGroupMovesItOutOfTheMembers() async {
        let outliers = groups()
        let doomed = group(id: 4, x: 10, y: 10)
        await outliers.add(doomed)
        await outliers.dumpInTrash([doomed])

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertTrue(members.isEmpty, "a trashed group should leave the members")
        XCTAssertEqual(trash[4]?.id, 4)
        let gone = await outliers.get(with: 4)
        XCTAssertNil(gone, "get only looks at members")
    }

    func testPromotingFromTrashMovesItBack() async {
        let outliers = groups()
        let group = group(id: 4, x: 10, y: 10)
        await outliers.dumpInTrash([group])
        await outliers.promoteFromTrash(group)

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertEqual(members[4]?.id, 4)
        XCTAssertTrue(trash.isEmpty, "promoting should take it out of the trash")
    }

    func testTrashingAndPromotingRoundTrips() async {
        let outliers = groups()
        let group = group(id: 9, x: 20, y: 20)
        await outliers.add(group)

        for _ in 0..<3 {
            await outliers.dumpInTrash([group])
            await outliers.promoteFromTrash(group)
        }

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertEqual(members.count, 1)
        XCTAssertTrue(trash.isEmpty)
    }

    /// Adding the array form takes the id back out of the trash, so a group cannot be in both.
    func testTheArrayAddTakesAnIdBackOutOfTheTrash() async {
        let outliers = groups()
        let group = group(id: 5, x: 10, y: 10)
        await outliers.dumpInTrash([group])
        await outliers.add([group])

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertEqual(members[5]?.id, 5)
        XCTAssertTrue(trash.isEmpty)
    }

    /// The single-group `add` matches the array form: the id leaves the trash.
    func testTheSingleAddTakesAnIdBackOutOfTheTrash() async {
        let outliers = groups()
        let group = group(id: 5, x: 10, y: 10)
        await outliers.dumpInTrash([group])
        await outliers.add(group)               // the single-group overload

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertEqual(members[5]?.id, 5)
        XCTAssertTrue(trash.isEmpty)
    }

    /// Adding an untrashed group singly leaves other trash entries alone.
    func testTheSingleAddLeavesOtherTrashAlone() async {
        let outliers = groups()
        await outliers.dumpInTrash([group(id: 7, x: 30, y: 10)])
        await outliers.add(group(id: 5, x: 10, y: 10))

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertEqual(Set(members.keys), [5])
        XCTAssertEqual(Set(trash.keys), [7])
    }

    // MARK: - maxID

    func testMaxIdIsTheLargestMemberId() async {
        let outliers = groups()
        await outliers.add([group(id: 3, x: 10, y: 10),
                            group(id: 17, x: 20, y: 10),
                            group(id: 9, x: 30, y: 10)])
        let max = await outliers.maxID
        XCTAssertEqual(max, 17)
    }

    func testMaxIdOfAnEmptyCollectionIsZero() async {
        let max = await groups().maxID
        XCTAssertEqual(max, 0)
    }

    /// `maxID` scans only the members, so an id that trash still holds is not counted.  Anything
    /// allocating new ids from `maxID + 1` can therefore hand out an id trash is using, which would
    /// then collide in the id image below.  Pinned rather than endorsed.
    func testMaxIdIgnoresIdsHeldByTheTrash() async {
        let outliers = groups()
        await outliers.add([group(id: 3, x: 10, y: 10)])
        await outliers.dumpInTrash([group(id: 99, x: 50, y: 50)])

        let max = await outliers.maxID
        XCTAssertEqual(max, 3, "if this is now 99, maxID was made to include the trash")
    }

    // MARK: - the razor

    /// The right half of a 4x4 group at x 10, y 10.
    private let rightHalf = BoundingBox(min: Coord(x: 12, y: 0), max: Coord(x: 40, y: 40))

    func testTheRazorDoesNotReuseATrashedId() async {
        let outliers = groups()
        await outliers.add(group(id: 1, x: 10, y: 10))
        let trashed = group(id: 2, x: 60, y: 60)
        await outliers.dumpInTrash([trashed])

        let cut = await outliers.applyRazor(in: rightHalf, includingTrash: false)
        XCTAssertTrue(cut)
        await outliers.promoteFromTrash(trashed)

        let members = await outliers.getMembers()
        XCTAssertEqual(members.count, 3, "the remainder, the piece and the promoted group")
        XCTAssertEqual(members[2]?.bounds.min, Coord(x: 60, y: 60))
        XCTAssertEqual(members[3]?.bounds.min, Coord(x: 12, y: 10))
    }

    func testTheRazorKeepsTheDecisionOnBothPieces() async {
        let reasons: [RemoveReason?] = [.userSelected(true), .userSelected(false), .fromClassifier(-0.5), nil]
        for reason in reasons {
            let outliers = groups()
            let original = group(id: 1, x: 10, y: 10)
            if let reason { _ = await original.shouldRemove(reason) }
            await outliers.add(original)

            _ = await outliers.applyRazor(in: rightHalf, includingTrash: false)

            let members = await outliers.getMembers()
            XCTAssertEqual(members.count, 2)
            for piece in members.values {
                let decision = await piece.shouldRemove()
                XCTAssertEqual(decision?.name, reason?.name, "group \(piece.id)")
            }
        }
    }

    func testTheRazorKeepsDifferingDecisionsApart() async {
        let outliers = groups()
        let removed = group(id: 1, x: 10, y: 10)
        let kept = group(id: 2, x: 10, y: 20)
        _ = await removed.shouldRemove(.userSelected(true))
        _ = await kept.shouldRemove(.userSelected(false))
        await outliers.add([removed, kept])

        _ = await outliers.applyRazor(in: rightHalf, includingTrash: false)

        let members = await outliers.getMembers()
        XCTAssertEqual(members.count, 4)
        for piece in members.values {
            let decision = await piece.shouldRemove()
            XCTAssertEqual(decision?.willRemove, piece.bounds.min.y == 10, "group \(piece.id)")
        }
    }

    func testAGroupWhollyInsideTheRazorLeavesNoEmptyMember() async {
        let outliers = groups()
        await outliers.add(group(id: 1, x: 20, y: 10))

        let cut = await outliers.applyRazor(in: rightHalf, includingTrash: false)
        XCTAssertTrue(cut)

        let members = await outliers.getMembers()
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(members.values.first?.size, 16)
    }

    func testTheRazorUsesTheFirstFreeIdAtTheCap() async {
        let outliers = groups()
        await outliers.add([group(id: 65_534, x: 10, y: 10), group(id: 1, x: 60, y: 60)])

        _ = await outliers.applyRazor(in: BoundingBox(min: Coord(x: 12, y: 0), max: Coord(x: 20, y: 20)), includingTrash: false)

        let members = await outliers.getMembers()
        XCTAssertEqual(Set(members.keys), [1, 2, 65_534])
    }

    // MARK: - the id image

    /// The id image is row-major and holds each pixel's outlier id, which is what the overlap
    /// features are computed from.  Zero means no outlier there.
    func testTheIdImageLabelsEachGroupsPixelsWithItsId() async {
        let outliers = groups()
        await outliers.add([group(id: 11, x: 10, y: 10, width: 3, height: 3)])
        await outliers.calculateOutlierImageData()

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data.count, 100 * 80)

        for y in 10..<13 {
            for x in 10..<13 {
                XCTAssertEqual(data[y * 100 + x], 11, "pixel [\(x), \(y)]")
            }
        }
        XCTAssertEqual(data[0], 0, "a pixel no group covers stays zero")
        XCTAssertEqual(data[9 * 100 + 9], 0)
    }

    func testTwoGroupsGetTheirOwnLabels() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 5, y: 5, width: 2, height: 2),
                            group(id: 2, x: 50, y: 40, width: 2, height: 2)])
        await outliers.calculateOutlierImageData()

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[5 * 100 + 5], 1)
        XCTAssertEqual(data[40 * 100 + 50], 2)
    }

    /// Trashed groups are labelled too, and they are written *after* the members — so where a
    /// trashed group overlaps a member, the trash id is what the image reports.  That matters for
    /// `groups(overlapping:)` below.
    func testTrashedGroupsAreAlsoLabelledAndWinAnyOverlap() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10, width: 4, height: 4)])
        await outliers.dumpInTrash([group(id: 2, x: 10, y: 10, width: 4, height: 4)])
        await outliers.calculateOutlierImageData()

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[10 * 100 + 10], 2,
                       "the trashed group is written last, so its id wins the overlap")
    }

    /// The id image is only as big as the frame, and a group's pixels outside it are skipped rather
    /// than trapping — the bounds check in `calculateOutlierImageData` exists for that.
    func testPixelsOutsideTheFrameAreSkippedRatherThanTrapping() async {
        let outliers = groups(config(width: 20, height: 20))
        // a group hanging off the bottom right corner
        await outliers.add([group(id: 1, x: 18, y: 18, width: 5, height: 5)])
        await outliers.calculateOutlierImageData()

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data.count, 400)
        XCTAssertEqual(data[18 * 20 + 18], 1, "the part inside the frame is still labelled")
    }

    /// Outliers saved for a larger image: the ones outside this one are dropped on load, and lookups with them do not trap.
    func testLoadingDropsOutliersOutsideTheImage() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("star-outside-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let size = config(width: 20, height: 20)
        let saved = groups(size)
        let atTheWidth = group(id: 2, x: 20, y: 19, width: 1, height: 1)
        let below = group(id: 3, x: 5, y: 20, width: 2, height: 2)
        await saved.add([group(id: 1, x: 2, y: 2), atTheWidth, below])
        await saved.dumpInTrash(group(id: 4, x: 30, y: 30))
        try await saved.writeOutliersBinary(to: dir)

        let loaded = try await OutlierGroups(at: 0, fromOutlierDir: dir, config: size)
        let members = await loaded.getMembers()
        let trash = await loaded.getTrash()
        XCTAssertEqual(Array(members.keys), [1])
        XCTAssertTrue(trash.isEmpty)

        // a group from another frame that is outside this image finds nothing
        let overlapping = await loaded.groups(overlapping: atTheWidth)
        XCTAssertTrue(overlapping.isEmpty)
        let nearby = await loaded.groups(nearby: group(id: 9, x: 40, y: 5), within: 3)
        XCTAssertTrue(nearby.isEmpty)
    }

    func testReleasingTheIdImageFreesIt() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10)])
        await outliers.calculateOutlierImageData()
        await outliers.releaseOutlierImageData()

        let data = await outliers.outlierImageData
        XCTAssertTrue(data.isEmpty, "releasing should drop the buffer")
    }

    func testSettingTheIdImageDirectlyReplacesIt() async {
        let outliers = groups()
        var supplied = [UInt16](repeating: 0, count: 100 * 80)
        supplied[500] = 42
        await outliers.set(outlierImageData: supplied)

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[500], 42)
    }

    // MARK: - the id image follows the groups

    func testTheOverlapQueriesSeeARazorCutMadeAfterTheImageWasBuilt() async {
        let outliers = groups()
        await outliers.add(group(id: 1, x: 10, y: 10))
        await outliers.calculateOutlierImageData()

        _ = await outliers.applyRazor(in: rightHalf, includingTrash: false)

        let onThePiece = group(id: 99, x: 12, y: 10, width: 2, height: 2)
        let overlapping = await outliers.groups(overlapping: onThePiece)
        XCTAssertEqual(overlapping.map(\.id), [2])
        let beside = group(id: 99, x: 15, y: 10, width: 2, height: 2)
        let nearby = await outliers.groups(nearby: beside, within: 6)
        XCTAssertEqual(nearby.map(\.id).sorted(), [1, 2])
    }

    func testTheIdImageFollowsARedetectWithinBounds() async {
        let outliers = groups()
        await outliers.add(group(id: 1, x: 10, y: 10))
        await outliers.calculateOutlierImageData()

        let blob = Blob([SortablePixel(x: 20, y: 20, value: .sixteenBit(1000))], id: 1, frameIndex: 0)
        await outliers.add(blobs: [1: blob],
                           within: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 30, y: 30)))

        let data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[20 * 100 + 20], 2)
        XCTAssertEqual(data[10 * 100 + 10], 0, "group 1 was wholly inside the bounds")
    }

    func testTheIdImageFollowsAddsDeletesAndClear() async {
        let outliers = groups()
        await outliers.add(group(id: 1, x: 10, y: 10))
        await outliers.calculateOutlierImageData()

        await outliers.add(group(id: 2, x: 30, y: 10))
        var data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[10 * 100 + 30], 2, "a new group")

        await outliers.add(group(id: 2, x: 50, y: 10))
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[10 * 100 + 30], 0, "the replaced instance")
        XCTAssertEqual(data[10 * 100 + 50], 2, "its replacement")

        await outliers.add([group(id: 3, x: 70, y: 10)])
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[10 * 100 + 70], 3, "a new group in an array")

        await outliers.dumpInTrash(group(id: 4, x: 10, y: 40))
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[40 * 100 + 10], 4, "a new group in the trash")

        await outliers.dumpInTrash([group(id: 5, x: 30, y: 40)])
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[40 * 100 + 30], 5, "a new group in an array for the trash")

        await outliers.promoteFromTrash(group(id: 6, x: 50, y: 40))
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[40 * 100 + 50], 6, "a new group promoted")

        await outliers.deleteOutliers(in: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 20, y: 20)))
        data = await outliers.outlierImageDataFunc()
        XCTAssertEqual(data[10 * 100 + 10], 0, "a deleted group")

        await outliers.clear()
        data = await outliers.outlierImageDataFunc()
        XCTAssertTrue(data.allSatisfy { $0 == 0 }, "cleared")
    }

    /// Bulk loops move groups one at a time and query in between, so a move must not cost a rebuild.
    func testMovesAndNoOpEditsKeepTheIdImage() async {
        let outliers = groups()
        let held = group(id: 1, x: 10, y: 10)
        await outliers.add(held)
        await outliers.calculateOutlierImageData()

        func assertKept(_ step: String, line: UInt = #line) async {
            let data = await outliers.outlierImageData
            XCTAssertFalse(data.isEmpty, step, line: line)
        }

        let elsewhere = BoundingBox(min: Coord(x: 60, y: 60), max: Coord(x: 70, y: 70))
        await outliers.dumpInTrash(held)
        await assertKept("dumpInTrash")
        await outliers.promoteFromTrash(held)
        await assertKept("promoteFromTrash")
        await outliers.dumpInTrash([held])
        await assertKept("dumpInTrash of an array")
        await outliers.add(held)
        await assertKept("add")
        await outliers.dumpInTrash([held])
        await outliers.add([held])
        await assertKept("add of an array")
        await outliers.dumpInTrash([held])
        _ = await outliers.promoteDust(in: BoundingBox(min: Coord(x: 0, y: 0), max: Coord(x: 40, y: 40)))
        await assertKept("promoteDust")
        _ = await outliers.applyRazor(in: elsewhere, includingTrash: true)
        await assertKept("a razor that cuts nothing")
        await outliers.deleteOutliers(in: elsewhere)
        await assertKept("a delete that removes nothing")
    }

    // MARK: - overlap queries

    /// `groups(overlapping:)` is how the inter-frame features find what a group sits on top of.
    func testAGroupOverlappingAMemberFindsIt() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10, width: 6, height: 6)])

        // a probe sitting squarely on top of it
        let probe = group(id: 99, x: 12, y: 12, width: 2, height: 2)
        let found = await outliers.groups(overlapping: probe)

        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.id, 1)
    }

    func testAGroupOverlappingNothingFindsNothing() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10, width: 4, height: 4)])

        let probe = group(id: 99, x: 60, y: 60, width: 2, height: 2)
        let found = await outliers.groups(overlapping: probe)
        XCTAssertTrue(found.isEmpty)
    }

    func testAGroupOverlappingSeveralMembersFindsThemAll() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10, width: 2, height: 2),
                            group(id: 2, x: 12, y: 10, width: 2, height: 2)])

        // a probe spanning both
        let probe = group(id: 99, x: 10, y: 10, width: 4, height: 2)
        let found = await outliers.groups(overlapping: probe)

        XCTAssertEqual(Set(found.map(\.id)), [1, 2])
    }

    /// The consequence of trash being labelled: where a trashed group covers a member, the id image
    /// reports the trashed id, and `groups(overlapping:)` looks that up in `members` — finding
    /// nothing.  So the member underneath is not reported as overlapping.  Pinned because it is
    /// silent: the assignment of a nil simply removes the key.
    func testAMemberHiddenUnderATrashedGroupIsNotReportedAsOverlapping() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10, width: 4, height: 4)])
        await outliers.dumpInTrash([group(id: 2, x: 10, y: 10, width: 4, height: 4)])

        let probe = group(id: 99, x: 11, y: 11, width: 2, height: 2)
        let found = await outliers.groups(overlapping: probe)

        XCTAssertTrue(found.isEmpty,
                      "the member is masked by the trashed group's label — if this now finds "
                      + "group 1, the id image or the lookup was changed")
    }

    /// `groups(nearby:within:)` widens the search to a radius, which is what
    /// `numberOfNearbyOutliersInSameFrame` counts.
    func testNearbyFindsAGroupWithinTheSearchDistance() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 30, y: 30, width: 2, height: 2)])

        let probe = group(id: 99, x: 36, y: 30, width: 2, height: 2)
        let near = await outliers.groups(nearby: probe, within: 20)
        XCTAssertEqual(near.map(\.id), [1])

        let far = await outliers.groups(nearby: probe, within: 1)
        XCTAssertTrue(far.isEmpty, "a one pixel radius should not reach six pixels away")
    }

    func testNearbyWidensMonotonically() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 30, y: 30, width: 2, height: 2),
                            group(id: 2, x: 45, y: 30, width: 2, height: 2),
                            group(id: 3, x: 70, y: 30, width: 2, height: 2)])

        let probe = group(id: 99, x: 32, y: 30, width: 2, height: 2)
        var previous = 0
        for distance in [1.0, 10.0, 25.0, 60.0] {
            let count = await outliers.groups(nearby: probe, within: distance).count
            XCTAssertGreaterThanOrEqual(count, previous,
                                        "a wider search found fewer at \(distance)")
            previous = count
        }
        XCTAssertGreaterThan(previous, 1)
    }

    // MARK: - the nearby search against the plain scan

    /// A sparse group of random pixels in a random box, which may hang over the frame's edges; its bounds are its pixels'.
    private func scattered(id: UInt16, width: Int, height: Int, random: inout Seeded) -> OutlierGroup {
        let left = Int.random(in: -6 ..< width, using: &random)
        let top = Int.random(in: -6 ..< height, using: &random)
        let across = Int.random(in: 1...40, using: &random)
        let down = Int.random(in: 1...40, using: &random)
        var pixelSet: Set<SortablePixel> = []
        for _ in 0 ..< Int.random(in: 1...30, using: &random) {
            pixelSet.insert(SortablePixel(x: left + Int.random(in: 0 ..< across, using: &random),
                                          y: top + Int.random(in: 0 ..< down, using: &random),
                                          value: .sixteenBit(1000)))
        }
        let xs = pixelSet.map(\.x), ys = pixelSet.map(\.y)
        let bounds = BoundingBox(min: Coord(x: xs.min()!, y: ys.min()!), max: Coord(x: xs.max()!, y: ys.max()!))
        return OutlierGroup(id: id, size: UInt(pixelSet.count), brightness: 1000,
                            bounds: bounds, frameIndex: 0, imageWidth: Double(width), imageHeight: Double(height),
                            pixels: [UInt16](repeating: 1000, count: bounds.size), pixelSet: pixelSet)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func assertSearchMatchesScan(_ outliers: OutlierGroups, _ probes: [OutlierGroup], _ stage: String,
                                         file: StaticString = #filePath, line: UInt = #line) async -> Int
    {
        var found = 0
        for probe in probes {
            for distance in [-1.0, 0, 0.5, 1, 7.5, 33, 80, 250, 10_000] {
                let search = await outliers.groups(nearby: probe, within: distance)
                let scan = await outliers.nearbyByScan(probe, within: distance)
                XCTAssertEqual(search.map(\.id).sorted(), scan.map(\.id).sorted(),
                               "\(stage): group \(probe.id) within \(distance)", file: file, line: line)
                found += search.count
            }
        }
        return found
    }

    func testNearbyMatchesAScanOfTheIdImage() async {
        let width = 640, height = 480
        for seed in 1...4 {
            var random = Seeded(state: UInt64(seed))
            // enough groups for the centre grid to be used, and overlapping, so members hide each other
            let members = (1...300).map { scattered(id: UInt16($0), width: width, height: height, random: &random) }
            let trashed = (301...380).map { scattered(id: UInt16($0), width: width, height: height, random: &random) }
            let outliers = groups(config(width: width, height: height))
            await outliers.add(members)
            await outliers.dumpInTrash(trashed)
            // probes of this frame, and one that is not in it
            let probes = Array(members.prefix(40)) + [group(id: 999, x: width - 3, y: height - 3)]

            let found = await assertSearchMatchesScan(outliers, probes, "seed \(seed)")
            XCTAssertGreaterThan(found, 100, "the fixture finds too little to compare anything")

            // the adds drop the id image and the moves keep it: after either, search and scan must agree
            let late = (381...420).map { scattered(id: UInt16($0), width: width, height: height, random: &random) }
            await outliers.add(late)
            await outliers.dumpInTrash(Array(members[40 ..< 90]))
            await outliers.promoteFromTrash(trashed[0])
            await outliers.add([scattered(id: 100, width: width, height: height, random: &random)])
            _ = await assertSearchMatchesScan(outliers, probes, "seed \(seed), changed")

            await outliers.releaseOutlierImageData()
            _ = await assertSearchMatchesScan(outliers, probes, "seed \(seed), rebuilt")

            // an image supplied from outside has no known extents
            let supplied = await outliers.outlierImageDataFunc()
            await outliers.set(outlierImageData: supplied.reversed())
            _ = await assertSearchMatchesScan(outliers, probes, "seed \(seed), supplied")
        }
    }

    // MARK: - clear

    func testClearingEmptiesBothCollections() async {
        let outliers = groups()
        await outliers.add([group(id: 1, x: 10, y: 10)])
        await outliers.dumpInTrash([group(id: 2, x: 50, y: 50)])
        await outliers.calculateOutlierImageData()

        await outliers.clear()

        let members = await outliers.getMembers()
        let trash = await outliers.getTrash()
        XCTAssertTrue(members.isEmpty)
        XCTAssertTrue(trash.isEmpty)
    }

    // MARK: - the paint data filename

    /// The filename is part of the on-disk layout a resume reads back, so it is worth pinning.
    func testThePaintDataFilenameIsStable() {
        XCTAssertEqual(OutlierGroups.outlierGroupPaintJsonFilename, "OutlierGroupPaintData.json")
    }

    func testLoadingPaintDataFromAMissingFileDoesNotThrow() async throws {
        let missing = NSTemporaryDirectory() + "/definitely-not-here-\(UUID().uuidString).json"
        let loaded = try await OutlierGroups.loadOutlierGroupPaintData(from: missing)
        XCTAssertNil(loaded)
    }

    /// A full disk used to delete the previous decisions file and then fail to create the new one.
    func testAFailedDecisionSaveKeepsThePreviousFile() async throws {
        let dir = NSTemporaryDirectory() + "og-save-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/0/\(OutlierGroups.outlierGroupPaintJsonFilename)"

        let og = groups()
        let first = group(id: 1, x: 0, y: 0)
        _ = await first.shouldRemove(.userSelected(true))
        await og.add(first)
        try await og.write(to: dir)
        let old = try Data(contentsOf: URL(fileURLWithPath: path))

        for id in 2...40 {
            let g = group(id: UInt16(id), x: id, y: 10)
            _ = await g.shouldRemove(.userSelected(true))
            await og.add(g)
        }
        let limit = rlim_t(old.count + 1)
        var threw = false
        do {
            try await withFileSizeLimit(limit) { try await og.write(to: dir) }
        } catch { threw = true }
        XCTAssertTrue(threw)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), old)
    }
}
