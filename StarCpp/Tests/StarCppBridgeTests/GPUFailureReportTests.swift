import XCTest
import Foundation
@testable import StarCppBridge

final class GPUFailureReportTests: XCTestCase {

    /// No GPU work: only the throttle. `reportFailure` remembers for the life of the process.
    func testEachKindOfOperationIsReportedOnce() {
        XCTAssertTrue(GPUOps.reportFailure(of: .akazePyramid, error: nil))
        XCTAssertFalse(GPUOps.reportFailure(of: .akazePyramid, error: nil))
        XCTAssertTrue(GPUOps.reportFailure(of: .siftPyramid, error: nil))
        XCTAssertFalse(GPUOps.reportFailure(of: .siftPyramid, error: nil))
    }
}
