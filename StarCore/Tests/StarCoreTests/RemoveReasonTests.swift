import XCTest
@testable import StarCore

final class RemoveReasonTests: XCTestCase {

    private let all: [RemoveReason] = [
        .userSelected(true), .userSelected(false),
        .fromClassifier(-1), .fromClassifier(-0.5), .fromClassifier(0),
        .fromClassifier(0.2), .fromClassifier(1),
    ]

    private func isUser(_ reason: RemoveReason) -> Bool {
        if case .userSelected = reason { return true }
        return false
    }

    /// Every pair, each reason with itself included: equal exactly when the same kind of
    /// decision agrees on `willRemove`.
    func testEqualWhenSameDeciderAgrees() {
        for a in all {
            for b in all {
                let expected = isUser(a) == isUser(b) && a.willRemove == b.willRemove
                XCTAssertEqual(a == b, expected, "\(a) == \(b)")
            }
        }
        XCTAssertEqual(RemoveReason.fromClassifier(-1), .fromClassifier(-1))
        XCTAssertEqual(RemoveReason.fromClassifier(-1), .fromClassifier(0))
        XCTAssertNotEqual(RemoveReason.fromClassifier(1), .fromClassifier(-1))
        XCTAssertNotEqual(RemoveReason.userSelected(false), .fromClassifier(-1))
    }

    func testHashingAgreesWithEquality() {
        for a in all {
            for b in all where a == b {
                XCTAssertEqual(a.hashValue, b.hashValue, "\(a) and \(b)")
            }
        }
        XCTAssertEqual(Set<RemoveReason>([.fromClassifier(-1), .fromClassifier(-0.5)]).count, 1)
        // one for each of user/classifier by remove/keep
        XCTAssertEqual(Set(all).count, 4)
    }
}
