import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

final class HomographyShapeTests: FrameHarnessTestCase {

    private func decode(_ values: String, state: Int = AlignmentState.homographySuccess.rawValue) throws -> AlignmentWarpInfoCodable {
        let json = "{\"homography\":\(values),\"deviation\":3.5,\"alignmentState\":\(state),\"frameIndex\":4}"
        return try JSONDecoder().decode(AlignmentWarpInfoCodable.self, from: Data(json.utf8))
    }

    func testAnEightValueHomographyIsTreatedAsNone() throws {
        let row = try decode("[1,0,0,0,1,0,0,0]")
        XCTAssertNil(row.homography)
        XCTAssertEqual(row.deviation, 0)
        XCTAssertEqual(row.alignmentState, .noHomographyFound)

        let results = HomographyResultsCodable(for: 3, with: [row])
        XCTAssertNil(results.mappedHomography()[1])

        let good = try decode("[1,0,0,0,1,0,0,0,1]")
        XCTAssertEqual(good.homography?.count, 9)
        XCTAssertEqual(good.deviation, 3.5)
        XCTAssertEqual(good.alignmentState, .homographySuccess)
    }

    func testAMalformedStoredHomographyDoesNotTrapTheSkyMask() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: 128, height: 200, named: "shape-mask")
        harness = h
        let good = AlignmentWarpInfoCodable(homography: [1, 0, 0, 0, 1, -40, 0, 0, 1],
                                            deviation: 0, alignmentState: .homographySuccess, frameIndex: 1)
        let bad = AlignmentWarpInfoCodable(homography: [Double](repeating: 1, count: 10),
                                           deviation: 0, alignmentState: .homographySuccess, frameIndex: 2)
        let manager = h.configManager
        let database = await MainActor.run { manager.homographyDatabase }
        try await database.write(frameIndex: 0, type: .star,
                                 results: HomographyResultsCodable(for: 0, with: [good, bad]))
        await h.frame.alignmentProcessor.clearHomographyCache()
        let base = try XCTUnwrap(PixelatedImage.fromHorizonColumnY(
            width: 128, height: 200, columnY: [Int?](repeating: 120, count: 128)))
        let mask = await h.frame.alignmentProcessor.starAlignedHorizonMask(from: base)
        let y = try XCTUnwrap(HorizonScoring.extractHorizonYPerColumn(from: mask)[30])
        XCTAssertLessThan(y, 120)

        // the in-memory path, with the malformed entry never having been through the database
        await h.frame.alignmentProcessor.set(neighborStarHomography: HomographyResultsCodable(for: 0, with: [good, bad]))
        _ = await h.frame.alignmentProcessor.starAlignedHorizonMask(from: base)
    }

    func testANonFiniteResultIsStoredAsNone() async throws {
        var values: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        values[4] = .nan
        let info = AlignmentWarpInfo(homography: MatWrapper(homographyValues: values)!, deviation: .nan,
                                     alignmentState: .homographySuccess, frameIndex: 2)
        let codable = info.toCodable()
        XCTAssertNil(codable.homography)
        XCTAssertEqual(codable.alignmentState, .noHomographyFound)

        let dir = NSTemporaryDirectory() + "hshape-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let db = HomographyDatabase(tempOutputPath: dir)
        try await db.write(frameIndex: 1, type: .star, results: HomographyResultsCodable(for: 1, with: [codable]))
        let back = try await db.read(frameIndex: 1, type: .star)
        XCTAssertNil(back?.neighborHomography.first?.homography)
        await db.close()
    }
}
