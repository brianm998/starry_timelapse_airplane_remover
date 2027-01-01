import XCTest
@testable import StarCore

private let mb: UInt64 = 1024 * 1024

/// The paths the injected `read` was asked for, in order.
private final class ReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var read: [String] = []
    func add(_ path: String) { lock.withLock { read.append(path) } }
    var paths: [String] { lock.withLock { read } }
}

final class OriginalReadAheadTests: XCTestCase {

    /// A reader over files of 10 bytes each, with a window of `cap` bytes.
    private func reader(_ log: ReadLog, cap: UInt64 = 1000,
                        allowance: UInt64 = 1000) -> OriginalReadAhead
    {
        OriginalReadAhead(capBytes: cap,
                          allowance: { allowance },
                          read: { path, _ in log.add(path); return 10 },
                          fileSize: { _ in 10 },
                          pollInterval: .milliseconds(2))
    }

    /// Waits for `condition`, for up to 5 s.
    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<2500 where !condition() {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(condition())
    }

    /// Long enough for a reader polling every 2 ms to have done more, if it was going to.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

    func testOnlyAPositiveWholeNumberOfMegabytesTurnsItOn() {
        XCTAssertNil(OriginalReadAhead.fromEnvironment([:]))
        for text in ["", "0", "-1", "1.5", "many", "18446744073709551615"] {
            XCTAssertNil(OriginalReadAhead.fromEnvironment(["STAR_READ_AHEAD_MB": text]), text)
        }
        XCTAssertNotNil(OriginalReadAhead.fromEnvironment(["STAR_READ_AHEAD_MB": "4096"]))
    }

    func testItReadsInListOrder() async throws {
        let log = ReadLog()
        let ahead = reader(log)
        ahead.start(paths: ["c", "a", "b"])
        try await wait { log.paths.count == 3 }
        await ahead.finish()
        XCTAssertEqual(log.paths, ["c", "a", "b"])
        XCTAssertEqual(ahead.stats.filesRead, 3)
        XCTAssertEqual(ahead.stats.bytesRead, 30)
    }

    func testTheWindowHoldsNoMoreThanTheCap() async throws {
        let log = ReadLog()
        let ahead = reader(log, cap: 25)
        ahead.start(paths: ["a", "b", "c", "d"])
        try await wait { log.paths.count == 2 }
        try await settle()
        XCTAssertEqual(log.paths, ["a", "b"])
        XCTAssertEqual(ahead.outstandingBytes, 20)
        await ahead.finish()
    }

    func testTheWindowHoldsNoMoreThanTheAllowance() async throws {
        let log = ReadLog()
        let ahead = reader(log, cap: 1000, allowance: 15)
        ahead.start(paths: ["a", "b", "c"])
        try await wait { log.paths.count == 1 }
        try await settle()
        XCTAssertEqual(log.paths, ["a"])
        await ahead.finish()
    }

    func testWithNoAllowanceItReadsNothingAndStillStops() async throws {
        let log = ReadLog()
        let ahead = reader(log, allowance: 0)
        ahead.start(paths: ["a", "b"])
        try await settle()
        let started = Date()
        await ahead.finish()
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(log.paths, [])
    }

    func testADemandFreesRoomInTheWindow() async throws {
        let log = ReadLog()
        let ahead = reader(log, cap: 10)
        ahead.start(paths: ["a", "b", "c"])
        try await wait { log.paths == ["a"] }
        try await settle()
        XCTAssertEqual(log.paths, ["a"])
        OriginalReadAhead.demanded("a")
        try await wait { log.paths == ["a", "b"] }
        await ahead.finish()
        XCTAssertEqual(ahead.stats.readThenDemanded, 1)
    }

    func testAFileDemandedBeforeItIsReachedIsNeverRead() async throws {
        let log = ReadLog()
        let ahead = reader(log, cap: 10)
        ahead.start(paths: ["a", "b", "c"])
        try await wait { log.paths == ["a"] }
        ahead.demanded("b")
        ahead.demanded("a")
        try await wait { log.paths == ["a", "c"] }
        await ahead.finish()
        XCTAssertEqual(ahead.stats.demandedFirst, 1)
    }

    func testStopEndsReading() async throws {
        let log = ReadLog()
        let ahead = reader(log, cap: 10)
        ahead.start(paths: ["a", "b"])
        try await wait { log.paths == ["a"] }
        ahead.stop()
        ahead.stop()
        ahead.demanded("a")
        await ahead.waitUntilFinished()
        XCTAssertEqual(log.paths, ["a"])
    }

    func testStopAllEndsEveryReader() async throws {
        let first = ReadLog(), second = ReadLog()
        let a = reader(first, cap: 10), b = reader(second, cap: 10)
        a.start(paths: ["a", "b"])
        b.start(paths: ["c", "d"])
        try await wait { first.paths == ["a"] && second.paths == ["c"] }
        OriginalReadAhead.stopAll()
        await a.waitUntilFinished()
        await b.waitUntilFinished()
        XCTAssertEqual(first.paths, ["a"])
        XCTAssertEqual(second.paths, ["c"])
    }

    func testTheLiveReadReadsTheWholeFile() async throws {
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("read-ahead-\(UUID().uuidString)")
        let size = 9 * Int(mb)
        try Data(count: size).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let read = try await OriginalReadAhead.readIntoPageCache(url.path, abandon: { false })
        XCTAssertEqual(read, size)
        let abandoned = try await OriginalReadAhead.readIntoPageCache(url.path, abandon: { true })
        XCTAssertEqual(abandoned, 0)
    }

    // MARK: - the allowance

    private func monitor(footprint: UInt64, available: UInt64) async -> MemoryMonitor {
        let m = MemoryMonitor()
        await m.setSystemFloor(bytes: 1000 * mb)
        await m.setRealityProbe(.init(processFootprint: { footprint },
                                     systemAvailable: { available }))
        return m
    }

    func testTheAllowanceIsHalfWhatIsFreeAboveTheFloor() async {
        let m = await monitor(footprint: 100 * mb, available: 5000 * mb)
        let allowance = await m.readAheadAllowance()
        XCTAssertEqual(allowance, 2000 * mb)
    }

    func testTheAllowanceIsZeroWhenAProbeCannotAnswerOrNothingIsSpare() async {
        for (footprint, available) in [(0, 5000 * mb), (100 * mb, 0), (100 * mb, 500 * mb)] {
            let m = await monitor(footprint: footprint, available: available)
            let allowance = await m.readAheadAllowance()
            XCTAssertEqual(allowance, 0, "\(footprint) \(available)")
        }
    }

    func testTheAllowanceLeavesRoomForReservationsNotYetResident() async {
        let m = await monitor(footprint: 100 * mb, available: 5000 * mb)
        let granted = await m.reserve(bytes: 1100 * mb)
        XCTAssertTrue(granted)
        // realized ratio is at most 1, so at least nothing and at most 1000MB is held back
        let allowance = await m.readAheadAllowance()
        XCTAssertLessThan(allowance, 2000 * mb)
        XCTAssertGreaterThanOrEqual(allowance, 1500 * mb)
        await m.release(bytes: 1100 * mb)
        let after = await m.readAheadAllowance()
        XCTAssertEqual(after, 2000 * mb)
    }
}
