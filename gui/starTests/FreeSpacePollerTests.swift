import XCTest
@testable import Star

/// `FreeSpacePoller`: the free space shown in the location section follows the volume, and stops when the dialog closes.
final class FreeSpacePollerTests: XCTestCase {
    private actor Source {
        var value: UInt64? = 100
        var reads = 0
        func read() -> UInt64? { reads += 1; return value }
        func set(_ v: UInt64?) { value = v }
    }
    @MainActor private final class Shown { var values: [UInt64?] = [] }

    /// Waits (up to 10 s) until `cond` holds; the poller runs on a loaded CI machine, so no fixed sleep decides the outcome.
    @MainActor private func waitUntil(_ cond: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @MainActor
    func testChangedValueIsShownAndPollingStopsOnCancel() async throws {
        let source = Source()
        let shown = Shown()
        let task = Task {
            await FreeSpacePoller.poll(interval: .milliseconds(20),
                                       read: { await source.read() },
                                       update: { shown.values.append($0) })
        }
        let first = await waitUntil { !shown.values.isEmpty }
        XCTAssertTrue(first)
        XCTAssertEqual(shown.values.first ?? nil, 100)
        await source.set(500)
        let changed = await waitUntil { (shown.values.last ?? nil) == 500 }
        XCTAssertTrue(changed)
        task.cancel()
        await task.value
        let readsAtClose = await source.reads
        try await Task.sleep(for: .milliseconds(100))
        let readsLater = await source.reads
        XCTAssertEqual(readsAtClose, readsLater)
    }
}
