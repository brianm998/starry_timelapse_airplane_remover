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

    /// What `renameReplacingDestination` throws on Windows.
    func testWin32SharingErrorsAreRetried() throws {
        for code in [5, 32] {
            var calls = 0
            try Config.retryingSharingViolation(sleeper: { _ in }) {
                calls += 1
                if calls == 1 { throw NSError(domain: "Win32", code: code) }
            }
            XCTAssertEqual(calls, 2, "code \(code)")
        }
        var calls = 0
        XCTAssertThrowsError(try Config.retryingSharingViolation(sleeper: { _ in }) {
            calls += 1
            throw NSError(domain: "Win32", code: 2)
        })
        XCTAssertEqual(calls, 1)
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
