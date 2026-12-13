import XCTest
@testable import StarCore

final class ConfigWriteRetryTests: XCTestCase {
    struct Sharing: Error, CustomStringConvertible {
        var description: String { "Win32Error(code: 32)" }
    }
    struct Other: Error {}

    func testSucceedsAfterFailures() throws {
        var calls = 0
        var slept = [Double]()
        try Config.retryingSharingViolation(sleeper: { slept.append($0) }) {
            calls += 1
            if calls <= 3 { throw Sharing() }
        }
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(slept.count, 3)
    }

    func testGivesUpAfterBudget() {
        var calls = 0
        XCTAssertThrowsError(try Config.retryingSharingViolation(sleeper: { _ in }) {
            calls += 1
            throw Sharing()
        }) { XCTAssertTrue($0 is Sharing) }
        XCTAssertGreaterThan(calls, 1)
        XCTAssertLessThan(calls, 20)
    }

    func testOtherErrorNotRetried() {
        var calls = 0
        XCTAssertThrowsError(try Config.retryingSharingViolation(sleeper: { _ in }) {
            calls += 1
            throw Other()
        }) { XCTAssertTrue($0 is Other) }
        XCTAssertEqual(calls, 1)
    }
}
