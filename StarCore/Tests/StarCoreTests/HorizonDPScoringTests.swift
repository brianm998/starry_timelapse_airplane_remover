import XCTest
import StarCppBridge
@testable import StarCore

/// `runDP` ranks its grid candidates by the edge they run along, not by how flat they are
/// (decision 4747).
final class HorizonDPScoringTests: XCTestCase {
    private let width = 256
    private let height = 200

    /// A zigzag ridge, 84...116, that climbs or falls 0.8 rows per column: steep enough that the
    /// grid's weak edge weights do better going straight through it than following it.
    private func ridge(_ x: Int) -> Int {
        let phase = x % 80
        return 84 + (phase < 40 ? phase : 80 - phase) * 4 / 5
    }

    /// 16-bit grey: bright sky above `ridge`, dark ground from it down.
    private func ridgeImage() -> PixelatedImage {
        let count = width * height
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        for y in 0..<height {
            for x in 0..<width { data[y * width + x] = y < ridge(x) ? 20000 : 4000 }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                       componentsPerPixel: 1),
                             bytesPerRow: width * 2,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private func meanError(_ line: [Int?]) -> Double {
        let errors = line.enumerated().compactMap { x, y in y.map { abs($0 - ridge(x)) } }
        return Double(errors.reduce(0, +)) / Double(max(1, errors.count))
    }

    func testAPathOnTheRidgeHasMoreSupportThanAFlatLineBelowIt() throws {
        let prepared = try XCTUnwrap(ridgeImage().dpHorizonPrepare())
        let onRidge: [Int?] = (0..<width).map { ridge($0) }
        let below: [Int?] = Array(repeating: 150, count: width)

        XCTAssertGreaterThan(prepared.edgeSupport(onRidge), 0.8)
        XCTAssertLessThan(prepared.edgeSupport(below), 0.01)
    }

    func testTheScoreRanksTheRidgeAboveTheFlatterLine() throws {
        let prepared = try XCTUnwrap(ridgeImage().dpHorizonPrepare())
        let onRidge: [Int?] = (0..<width).map { ridge($0) }
        let below: [Int?] = Array(repeating: 150, count: width)
        func score(_ line: [Int?], bySupport: Bool) -> Double {
            CombinedHorizonDetector.dpCandidateScore(
                line, edgeSupport: bySupport ? prepared.edgeSupport(line) : nil)
        }

        XCTAssertGreaterThan(score(onRidge, bySupport: true), score(below, bySupport: true))
        // smoothness alone had it the other way round
        XCTAssertLessThan(score(onRidge, bySupport: false), score(below, bySupport: false))
    }

    func testNilColumnsAreSkippedBySupportAndCountedByCoverage() throws {
        let prepared = try XCTUnwrap(ridgeImage().dpHorizonPrepare())
        let full: [Int?] = (0..<width).map { ridge($0) }
        let half: [Int?] = (0..<width).map { $0 < width / 2 ? ridge($0) : nil }
        let none: [Int?] = Array(repeating: nil, count: width)

        XCTAssertEqual(prepared.edgeSupport(half), prepared.edgeSupport(full), accuracy: 0.05)
        XCTAssertEqual(prepared.edgeSupport(none), 0)
        XCTAssertEqual(CombinedHorizonDetector.dpCandidateScore(half, edgeSupport: 0.8), 0.4,
                       accuracy: 1e-9)
        XCTAssertEqual(CombinedHorizonDetector.dpCandidateScore(none, edgeSupport: 0), 0)
    }

    func testRunDPFollowsTheRidgeWhereSmoothnessPickedAFlatLine() throws {
        let image = ridgeImage()
        let params = CombinedHorizonDetector.Params()
        func run(byEdgeSupport: Bool) throws -> [Int?] {
            try XCTUnwrap(CombinedHorizonDetector.runDP(scaled: image, image: image, params: params,
                                                        byEdgeSupport: byEdgeSupport))
        }

        XCTAssertGreaterThan(meanError(try run(byEdgeSupport: false)), 5)
        XCTAssertLessThan(meanError(try run(byEdgeSupport: true)), 2)
    }
}
