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

    func testChangedValueIsShownAndPollingStopsOnCancel() async throws {
        let source = Source()
        let shown = await Shown()
        let task = Task {
            await FreeSpacePoller.poll(interval: .milliseconds(20),
                                       read: { await source.read() },
                                       update: { shown.values.append($0) })
        }
        try await Task.sleep(for: .milliseconds(5))
        await source.set(500)
        try await Task.sleep(for: .milliseconds(150))
        let seen = await shown.values
        XCTAssertEqual(seen.first ?? nil, 100)
        XCTAssertEqual(seen.last ?? nil, 500)
        task.cancel()
        await task.value
        let readsAtClose = await source.reads
        try await Task.sleep(for: .milliseconds(100))
        let readsLater = await source.reads
        XCTAssertEqual(readsAtClose, readsLater)
    }
}
