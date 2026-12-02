import XCTest
@testable import StarCore

final class ProcessingHeadlineTests: XCTestCase {
    private func step(_ type: OperationType, queued: Int = 0, running: Int = 0, done: Int = 0) -> ProcessingStepProgress {
        ProcessingStepProgress(type: type, queued: queued, running: running, done: done)
    }

    func testRateNeedsOperationsAndTime() {
        let tracker = StepRateTracker()
        let t0 = Date()
        tracker.observe([step(.merge, queued: 8, running: 2, done: 0)], at: t0)
        let later = step(.merge, queued: 6, running: 2, done: 2)
        tracker.observe([later], at: t0.addingTimeInterval(1))
        XCTAssertNil(tracker.secondsRemaining(for: later), "one second is not enough to measure a rate")
        let end = step(.merge, queued: 4, running: 2, done: 4)
        tracker.observe([end], at: t0.addingTimeInterval(8))
        // 4 operations in 8 seconds, 6 left.
        XCTAssertEqual(tracker.secondsRemaining(for: end)!, 12, accuracy: 0.001)
    }
}
