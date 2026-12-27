import XCTest
import Foundation
@testable import StarCppBridge

/// A wrapper that cannot make its result says so with nil. It must never hand a null ref
/// to `MatWrapper(ref:)`, which ends the process.
final class EmptyMatTests: XCTestCase {

    /// Cropping away every row is how the C side makes a real empty mat.
    private func emptyMat() throws -> MatWrapper {
        var pixels = [UInt8](repeating: 1, count: 16)
        let source = pixels.withUnsafeMutableBytes { raw in
            MatWrapper(width: 4, height: 4, cvType: 0 /* CV_8UC1 */, bytesPerRow: 4,
                       data: raw.baseAddress!, takeOwnership: true)
        }
        let empty = try XCTUnwrap(source.bottomCrop(4))
        XCTAssertTrue(empty.isEmpty)
        return empty
    }

    func testEveryDerivedMatOfAnEmptyMatIsNil() throws {
        let empty = try emptyMat()
        XCTAssertNil(empty.clone())
        XCTAssertNil(empty.ensureEightBit(stretched: true))
        XCTAssertNil(empty.ensureEightBit(stretched: false))
        XCTAssertNil(empty.ensureGray8U())
        XCTAssertNil(empty.addWhiteRows(onTop: 3))
        XCTAssertNil(empty.ensure8Bits())
    }

    func testAHomographyWithTheWrongNumberOfValuesIsNil() {
        XCTAssertNil(MatWrapper.fromHomographyValues([]))
        XCTAssertNil(MatWrapper.fromHomographyValues([1, 0, 0]))
        XCTAssertNil(MatWrapper(homographyValues: []))
    }
}
