import XCTest
import StarCppBridge
@testable import StarCore

/// The `neighborLine*Score` features look along a group's line, past both of its ends, for groups
/// in the frames on either side.  Each group found adds up to 1 to each score.
final class NeighborLineScoresTests: FrameHarnessTestCase {

    private static let width = 500, height = 200

    /// A solid horizontal bar, three pixels high, from `x0` to `x1` on row 100.
    private func bar(frameIndex: Int, from x0: Int, to x1: Int) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: x0, y: 99), max: Coord(x: x1, y: 101))
        var pixelSet: Set<SortablePixel> = []
        for y in bounds.min.y...bounds.max.y {
            for x in x0...x1 {
                pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
            }
        }
        return OutlierGroup(id: 1, size: UInt(pixelSet.count), brightness: 1000, bounds: bounds,
                            frameIndex: frameIndex,
                            imageWidth: Double(Self.width), imageHeight: Double(Self.height),
                            pixels: [UInt16](repeating: 1000, count: bounds.size),
                            pixelSet: pixelSet)
    }

    /// Frames holding one group each, loaded with their neighbours, and the group of frame `index`.
    private func group(inFrame index: Int,
                       of groups: [OutlierGroup],
                       named name: String) async throws -> OutlierGroup
    {
        let h = try await FrameHarness.make(frameCount: groups.count,
                                            width: Self.width, height: Self.height, named: name)
        harness = h
        for (frame, group) in zip(h.frames, groups) {
            let saved = OutlierGroups(frameIndex: frame.frameIndex, config: h.config)
            await saved.add(group)
            try await saved.writeOutliersBinary(to: await frame.outlierProcessor.outliersDirname)
            try await saved.write(to: h.config.outlierOutputDirname)
        }
        await h.frames[index].loadOutliersWithNeighbours()
        let members = await h.frames[index].getOutlierGroups()?.getMembers()
        return try XCTUnwrap(members?[1])
    }

    /// The groups are the same size, so the size score counts the groups that were found.
    func testGroupsPastBothEndsAreBothFound() async throws {
        let middle = try await group(inFrame: 1,
                                     of: [bar(frameIndex: 0, from: 30, to: 129),   // 30px before
                                          bar(frameIndex: 1, from: 159, to: 258),
                                          bar(frameIndex: 2, from: 288, to: 387)], // 30px after
                                     named: "bothends")
        let score = await middle.neighboringSizeScore
        XCTAssertEqual(score, 2, accuracy: 1e-9)
    }

    /// The same with the sides swapped, so neither end is the one that happens to be searched.
    func testGroupsPastBothEndsAreBothFoundTheOtherWayRound() async throws {
        let middle = try await group(inFrame: 1,
                                     of: [bar(frameIndex: 0, from: 288, to: 387),
                                          bar(frameIndex: 1, from: 159, to: 258),
                                          bar(frameIndex: 2, from: 30, to: 129)],
                                     named: "bothendsswapped")
        let score = await middle.neighboringSizeScore
        XCTAssertEqual(score, 2, accuracy: 1e-9)
    }

    func testTheFirstFrameIsScoredAgainstItsOneNeighbour() async throws {
        let first = try await group(inFrame: 0,
                                    of: [bar(frameIndex: 0, from: 30, to: 129),
                                         bar(frameIndex: 1, from: 159, to: 258)],
                                    named: "firstframe")
        let score = await first.neighboringSizeScore
        XCTAssertEqual(score, 1, accuracy: 1e-9)
    }

    func testTheLastFrameIsScoredAgainstItsOneNeighbour() async throws {
        let last = try await group(inFrame: 1,
                                   of: [bar(frameIndex: 0, from: 30, to: 129),
                                        bar(frameIndex: 1, from: 159, to: 258)],
                                   named: "lastframe")
        let score = await last.neighboringSizeScore
        XCTAssertEqual(score, 1, accuracy: 1e-9)
    }
}
