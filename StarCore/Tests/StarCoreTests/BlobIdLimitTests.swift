import XCTest
import Foundation
@testable import StarCore

/// `BlobIdLimit.cap`: a frame with more blobs than outlier-group ids keeps the largest.
final class BlobIdLimitTests: XCTestCase {

    private func makeBlobs(count: Int) -> [Int32: Blob] {
        var map: [Int32: Blob] = [:]
        for i in 1...count {
            // the 100 largest are the last ones, so they would be cut by an id-order cap
            let size = i > count - 100 ? 10 : 1 + (i % 3)
            var pixels: Set<SortablePixel> = []
            for p in 0..<size {
                pixels.insert(SortablePixel(x: i % 1000 + p, y: i / 1000, value: .sixteenBit(1000)))
            }
            map[Int32(i)] = Blob(pixels, id: Int32(i), frameIndex: 0)
        }
        return map
    }

    func testSeventyThousandBlobsAreCappedToTheLargest() async {
        let (kept, dropped) = await BlobIdLimit.cap(makeBlobs(count: 70_000))
        XCTAssertEqual(kept.count, 65_534)
        XCTAssertEqual(dropped, 4_466)
        XCTAssertEqual(Set(kept.keys), Set((1...65_534).map { Int32($0) }))
        var largeKept = 0
        for (key, blob) in kept {
            let id = blob.id
            XCTAssertEqual(id, key)
            if await blob.size() == 10 { largeKept += 1 }
        }
        XCTAssertEqual(largeKept, 100)
    }

    func testUnderTheLimitIsUnchanged() async {
        let (kept, dropped) = await BlobIdLimit.cap(makeBlobs(count: 500))
        XCTAssertEqual(kept.count, 500)
        XCTAssertEqual(dropped, 0)
    }

    func testTheCapIsDeterministic() async {
        let a = await BlobIdLimit.cap(makeBlobs(count: 66_000))
        let b = await BlobIdLimit.cap(makeBlobs(count: 66_000))
        XCTAssertEqual(a.dropped, b.dropped)
        XCTAssertEqual(Set(a.kept.keys), Set(b.kept.keys))
        for (id, blobA) in a.kept {
            let pa = await blobA.getPixels()
            let pb = await b.kept[id]!.getPixels()
            XCTAssertEqual(pa, pb, "id \(id)")
        }
    }
}
