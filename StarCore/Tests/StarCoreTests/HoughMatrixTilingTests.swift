import XCTest
@testable import StarCore

/// The presets pass overlapPercent 20; `mat_wrapper_split` wants a fraction, so the split used
/// to return no tiles and the matrix Hough step mapped nothing.
final class HoughMatrixTilingTests: XCTestCase {

    private func args(_ overlap: Double, w: Int = 200, h: Int = 150) -> HoughLineMatrixBlobConnector.Args {
        .init(elementWidth: w, elementHeight: h, overlapPercent: overlap, maxHoughLines: 20,
              sideIterationPixels: 3, maxBlobDistance: 30)
    }

    private func image(width: Int, height: Int) async throws -> PixelatedImage {
        let analyzer = await BlobAnalyzer(blobMap: [:], width: width, height: height, frameIndex: 0)
        let img = await analyzer.pixelatedImage
        return try XCTUnwrap(img)
    }

    func testOverlapFractionNormalises() {
        XCTAssertEqual(args(0.2).overlapFraction, 0.2, accuracy: 1e-12)
        XCTAssertEqual(args(20).overlapFraction, 0.2, accuracy: 1e-12)
        XCTAssertEqual(args(0).overlapFraction, 0)
    }

    func testSplitWithPresetOverlapYieldsTiles() async throws {
        let img = try await image(width: 400, height: 300)
        for overlap in [20.0, 0.2] {
            let tiles = HoughLineMatrixBlobConnector.tiles(of: img, args: args(overlap))
            // step 160 x 120: x in 0,160,320 and y in 0,120,240
            XCTAssertEqual(tiles.count, 9, "overlap \(overlap)")
            XCTAssertEqual(Set(tiles.map { $0.x }), [0, 160, 320])
            XCTAssertEqual(Set(tiles.map { $0.y }), [0, 120, 240])
            // 200 wide tiles at step 160 overlap their neighbor by 40 px, 20%
            let first = try XCTUnwrap(tiles.first { $0.x == 0 && $0.y == 0 })
            let second = try XCTUnwrap(tiles.first { $0.x == 160 && $0.y == 0 })
            XCTAssertEqual(first.width, 200)
            XCTAssertEqual(first.x + first.width - second.x, 40)
        }
    }

    func testTwoCollinearBlobsInDifferentTilesAreMerged() async throws {
        func seg(_ id: Int32, _ x0: Int, _ x1: Int) -> Blob {
            var px = Set<SortablePixel>()
            for x in x0...x1 { px.insert(SortablePixel(x: x, y: 100, value: .sixteenBit(40000))) }
            return Blob(px, id: id, frameIndex: 0)
        }
        // blob 1 (20...150) lies in tile x=0 only; blob 2 (165...260) starts in tile x=0 and
        // ends in tile x=160. The 15 px gap is under maxBlobDistance, and the split must yield tiles
        let blobs: [Int32: Blob] = [1: seg(1, 20, 150), 2: seg(2, 165, 260)]
        let connector = await HoughLineMatrixBlobConnector(blobMap: blobs, width: 400, height: 300,
                                                           frameIndex: 0)
        let a = args(20, w: 200, h: 150)
        let img = try await image(width: 400, height: 300)
        XCTAssertGreaterThan(HoughLineMatrixBlobConnector.tiles(of: img, args: a).count, 0)
        await connector.process(a)
        let after = await connector.blobMap()
        XCTAssertEqual(after.count, 1)
    }
}
