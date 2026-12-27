import XCTest
@testable import StarCore

/// `HorizonMask.yPerColumn(from:)`: the horizon row of each column of a binary mask.
final class HorizonMaskColumnTests: XCTestCase {

    func testTheHorizonIsTheTopmostGroundPixelInEachColumn() {
        let mask = FrameHarness.syntheticMask(width: 32, height: 32) { x in 6 + x / 8 }
        let horizonY = HorizonMask.yPerColumn(from: mask)
        XCTAssertEqual(horizonY.count, 32)
        for x in 0..<32 {
            XCTAssertEqual(horizonY[x], 6 + x / 8, "column \(x)")
        }
    }

    /// An all-sky column has no ground pixel, so it is nil — the only genuinely undefined case.
    func testAnAllSkyColumnIsNil() {
        let mask = FrameHarness.syntheticMask(width: 8, height: 16) { x in
            x == 3 ? 16 : 8      // column 3 is sky all the way down
        }
        let horizonY = HorizonMask.yPerColumn(from: mask)
        XCTAssertNil(horizonY[3])
        XCTAssertEqual(horizonY[0], 8)
    }

    /// The crop step of `horizonMask` fills the top of the frame white, so real masks have no
    /// such column.
    func testAnAllGroundColumnIsZeroNotNil() {
        let mask = FrameHarness.syntheticMask(width: 8, height: 16) { x in
            x == 5 ? 0 : 8       // column 5 is ground all the way up
        }
        let horizonY = HorizonMask.yPerColumn(from: mask)
        XCTAssertEqual(horizonY[5], 0, "the scan finds ground at row 0")
        XCTAssertNotNil(horizonY[5])
    }

    func testAnEntirelySkyMaskGivesAllNils() {
        let mask = FrameHarness.flatMask(width: 16, height: 16, at: 16)
        let horizonY = HorizonMask.yPerColumn(from: mask)
        XCTAssertEqual(horizonY.compactMap { $0 }.count, 0)
    }
}
