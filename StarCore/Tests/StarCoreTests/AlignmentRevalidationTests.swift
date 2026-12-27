import XCTest
import Foundation
@testable import StarCore

/// A second run over a moving sequence reads back what the first run's validation stored.
/// It has to judge the same measurements again, not the substitutes made from them.
final class AlignmentRevalidationTests: FrameHarnessTestCase {

    private static let frameCount = 14

    /// The sky (or ground) position at frame `i`: a gently accelerating pan, so that donors
    /// differ from one another and good frames still pass the checks.
    private func position(_ i: Int) -> (x: Double, y: Double) {
        (10 * Double(i) + 0.05 * Double(i * i), 2 * Double(i))
    }

    private func warp(_ tx: Double, _ ty: Double, to neighbor: Int) -> AlignmentWarpInfoCodable {
        let h: [Double] = [1, 0, tx, 0, 1, ty, 0, 0, 1]
        return AlignmentWarpInfoCodable(homography: h,
                                        deviation: homographyDeviation(h),
                                        alignmentState: .homographySuccess,
                                        frameIndex: neighbor)
    }

    private enum Measurement { case good, garbage, failed }

    private func measured(_ frame: FrameAirplaneRemover,
                          _ kind: Measurement) async -> HomographyResultsCodable {
        let index = frame.frameIndex
        let neighbors = await frame.getAlignmentFrameIndices()
        XCTAssertGreaterThanOrEqual(neighbors.count, 4)
        let warps = neighbors.enumerated().map { n, neighbor in
            switch kind {
            case .good:
                return warp(position(neighbor).x - position(index).x,
                            position(neighbor).y - position(index).y,
                            to: neighbor)
            case .garbage:
                return warp(400 + 137 * Double(n), -300 - 91 * Double(n * n), to: neighbor)
            case .failed:
                return AlignmentWarpInfoCodable(homography: nil,
                                                alignmentState: .noHomographyFound,
                                                frameIndex: neighbor)
            }
        }
        return HomographyResultsCodable(for: index, with: warps)
    }

    private func makeHarness(_ type: HomographyDatabase.HomographyType,
                             bad: [Int: Measurement]) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: Self.frameCount, named: "revalidation") {
            config, _ in
            config.useGPUForMerge = false
        }
        for frame in h.frames {
            let results = await measured(frame, bad[frame.frameIndex] ?? .good)
            try await h.configManager.homographyDatabase.write(frameIndex: frame.frameIndex,
                                                               type: type,
                                                               results: results)
        }
        return h
    }

    /// One run as a resume or a second Start makes it: the homography ops load the stored
    /// rows, then validation runs over them.
    private func run(_ h: FrameHarness,
                     _ type: HomographyDatabase.HomographyType) async throws {
        for frame in h.frames {
            await frame.alignmentProcessor.clearHomographyCache()
            _ = try await frame.loadOrCreateHomography(of: type == .star ? .starAligned
                                                                        : .earthAligned)
        }
        let op = AlignmentValidationOp(frames: h.frames,
                                       configManager: h.configManager,
                                       errorClosure: { XCTFail($0) })
        if type == .star {
            await op.validateMovingStarAlignment()
        } else {
            await op.validateMovingEarthAlignment()
        }
    }

    /// Everything a reader of the stored rows uses, from a second connection to the file.
    private func stored(_ h: FrameHarness,
                        _ type: HomographyDatabase.HomographyType) async throws -> [Int: [String]] {
        let db = HomographyDatabase(tempOutputPath: h.config.tempOutputPath)
        var ret: [Int: [String]] = [:]
        for frame in h.frames {
            let row = try await db.read(frameIndex: frame.frameIndex, type: type)
            ret[frame.frameIndex] = (row?.neighborHomography ?? []).map {
                "\($0.frameIndex) \($0.alignmentState) \($0.homography ?? [])"
            }
        }
        await db.close()
        return ret
    }

    /// Writes by validation are awaited by it, but give the old unawaited ones time to land,
    /// so that what a test compares does not depend on a race.
    private func settle() async throws {
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    private func states(_ h: FrameHarness,
                        _ type: HomographyDatabase.HomographyType,
                        frame: Int) async throws -> Set<AlignmentState> {
        let db = HomographyDatabase(tempOutputPath: h.config.tempOutputPath)
        let row = try await db.read(frameIndex: frame, type: type)
        await db.close()
        return Set((row?.neighborHomography ?? []).map(\.alignmentState))
    }

    // MARK: - star

    func testSecondPassStoresTheSameStarSets() async throws {
        let h = try await makeHarness(.star, bad: [5: .garbage, 6: .garbage])
        harness = h
        try await run(h, .star)
        try await settle()
        let first = try await stored(h, .star)
        try await run(h, .star)
        try await settle()
        let second = try await stored(h, .star)
        XCTAssertEqual(first, second)

        for repaired in [5, 6] {
            let found = try await states(h, .star, frame: repaired)
            XCTAssertEqual(found, [.usedExistingHomography],
                           "frame \(repaired) holds a substitute, not a measurement")
        }
        let untouched = try await states(h, .star, frame: 4)
        XCTAssertEqual(untouched, [.homographySuccess])
    }

    func testRepairedFrameIsNotADonorInTheSecondPass() async throws {
        let h = try await makeHarness(.star, bad: [5: .garbage, 6: .garbage])
        harness = h
        try await run(h, .star)
        try await settle()
        // frame 4, the donor of pass 1, now measures nothing: the repaired frame 5 is its
        // nearest neighbour with a matrix, and must not stand in for it
        try await h.configManager.homographyDatabase.write(
          frameIndex: 4, type: .star, results: await measured(h.frames[4], .failed))
        try await run(h, .star)
        try await settle()
        let rerun = try await stored(h, .star)

        let fresh = try await makeHarness(.star, bad: [4: .failed, 5: .garbage, 6: .garbage])
        defer { fresh.cleanUp() }
        try await run(fresh, .star)
        try await settle()
        let expected = try await stored(fresh, .star)
        XCTAssertEqual(rerun, expected)
    }

    // MARK: - earth

    func testSecondPassComputesTheGroundFromTheMeasurements() async throws {
        let bad: [Int: Measurement] = [5: .garbage, 6: .garbage, 7: .garbage]
        let h = try await makeHarness(.earth, bad: bad)
        harness = h
        try await run(h, .earth)
        try await settle()
        let first = try await stored(h, .earth)
        try await run(h, .earth)
        try await settle()
        let second = try await stored(h, .earth)
        XCTAssertEqual(first, second)

        try await h.configManager.homographyDatabase.write(
          frameIndex: 4, type: .earth, results: await measured(h.frames[4], .failed))
        try await run(h, .earth)
        try await settle()
        let rerun = try await stored(h, .earth)

        let fresh = try await makeHarness(.earth,
                                          bad: bad.merging([4: .failed]) { a, _ in a })
        defer { fresh.cleanUp() }
        try await run(fresh, .earth)
        try await settle()
        let expected = try await stored(fresh, .earth)
        XCTAssertEqual(rerun, expected)
    }
}
