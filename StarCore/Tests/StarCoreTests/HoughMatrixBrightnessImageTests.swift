import XCTest
@testable import StarCore

/// The matrix connector scores lines on the blobs' own brightness, and reads blob ids from a
/// separate id image split the same way.
final class HoughMatrixBrightnessImageTests: XCTestCase {

    private func segment(id: Int32, from a: (Int, Int), to b: (Int, Int), value: UInt16) -> Blob {
        var pixels = Set<SortablePixel>()
        let steps = max(abs(b.0 - a.0), abs(b.1 - a.1))
        for s in 0...steps {
            let x = a.0 + (b.0 - a.0) * s / max(steps, 1)
            let y = a.1 + (b.1 - a.1) * s / max(steps, 1)
            pixels.insert(SortablePixel(x: x, y: y, value: .sixteenBit(value)))
        }
        return Blob(pixels, id: id, frameIndex: 0)
    }

    // two collinear pieces of one trail (ids 1 and 3) with a short gap, and an unrelated
    // dim blob far from the line, whose id is huge so id-scoring would favour it
    private func scene() -> [Int32: Blob] {
        [1: segment(id: 1, from: (20, 100), to: (90, 100), value: 40000),
         3: segment(id: 3, from: (100, 100), to: (170, 100), value: 40000),
         40000: segment(id: 40000, from: (60, 20), to: (62, 22), value: 3000)]
    }

    private let args = HoughLineMatrixBlobConnector.Args(
      elementWidth: 200, elementHeight: 150, overlapPercent: 0, maxHoughLines: 20,
      sideIterationPixels: 3, maxBlobDistance: 30)

    func testBrightnessImageMatchesBlobPixels() async throws {
        let blobs = scene()
        let analyzer = await BlobAnalyzer(blobMap: blobs, width: 200, height: 150, frameIndex: 0)
        // XCTest's autoclosures cannot hold an `await`: take each value into a local first
        let brightOrNil = await analyzer.brightnessImage()
        let idsOrNil = await analyzer.pixelatedImage
        let bright = try XCTUnwrap(brightOrNil)
        let ids = try XCTUnwrap(idsOrNil)
        let brightPixels = bright.sortablePixels(baseX: 0, baseY: 0)
        var blobPixelCount = 0
        for blob in blobs.values {
            let pixels = await blob.getPixels()
            blobPixelCount += pixels.count
        }
        XCTAssertEqual(brightPixels.count, blobPixelCount)
        let byPos = Dictionary(uniqueKeysWithValues: brightPixels.map { ("\($0.x),\($0.y)", $0.uInt16Value) })
        XCTAssertEqual(byPos["20,100"], 40000)
        XCTAssertEqual(byPos["60,20"], 3000)
        XCTAssertNil(byPos["0,0"])
        // ids image unchanged: still holds ids
        let idByPos = Dictionary(uniqueKeysWithValues: ids.sortablePixels(baseX: 0, baseY: 0).map { ("\($0.x),\($0.y)", $0.uInt16Value) })
        XCTAssertEqual(idByPos["20,100"], 1)
    }

    func testTrailBlobsJoinAndUnrelatedBlobDoesNot() async throws {
        let blobs = scene()
        let analyzer = await BlobAnalyzer(blobMap: blobs, width: 200, height: 150, frameIndex: 0)
        let brightOrNil = await analyzer.brightnessImage()
        let idsOrNil = await analyzer.pixelatedImage
        let bright = try XCTUnwrap(brightOrNil)
        let ids = try XCTUnwrap(idsOrNil)
        let b = try XCTUnwrap(bright.splitIntoMatrix(maxWidth: 200, maxHeight: 150, overlapPercent: 0).first)
        let i = try XCTUnwrap(ids.splitIntoMatrix(maxWidth: 200, maxHeight: 150, overlapPercent: 0).first)
        let mappings = processSync(element: b, blobElement: i, with: args, frameIndex: 0, blobMap: blobs)
        XCTAssertFalse(mappings.isEmpty, "the two pieces of the trail should be joined")
        XCTAssertTrue(mappings.contains(BlobMapping(1, 3)))
        XCTAssertFalse(mappings.contains { $0.contains(id: 40000) }, "the unrelated blob must not join")
    }

    /// The presets' overlapPercent of 20 now yields tiles, so the pair is joined by the connector.
    func testWithTwentyPercentOverlapTrailJoins() async throws {
        let blobs = scene()
        let connector = await HoughLineMatrixBlobConnector(blobMap: blobs, width: 200, height: 150,
                                                           frameIndex: 0)
        let preset = HoughLineMatrixBlobConnector.Args(
          elementWidth: 200, elementHeight: 150, overlapPercent: 20, maxHoughLines: 20,
          sideIterationPixels: 3, maxBlobDistance: 30)
        await connector.process(preset)
        let after = await connector.blobMap()
        XCTAssertEqual(after.count, blobs.count - 1)
        XCTAssertNotNil(after[40000], "the unrelated blob stays")
    }
}
