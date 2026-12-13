import XCTest
@testable import StarCore

/// A caller whose reservation was not granted (cancelled while parked) must neither do
/// its work nor release bytes it never booked.
final class MemoryReservationCallerTests: XCTestCase {

    private var harness: FrameHarness?

    override func tearDown() {
        harness?.cleanUp()
        harness = nil
        super.tearDown()
    }

    /// A fresh monitor already filled to its admission budget by someone else.
    private func fullMonitor() async -> (MemoryMonitor, UInt64) {
        let m = MemoryMonitor()
        await m.setRealityProbe(.init(processFootprint: { 0 },
                                     systemAvailable: { 64 * 1024 * 1024 * 1024 }))
        let full = await m.snapshot().admissionBudgetBytes
        _ = await m.reserve(bytes: full)
        return (m, full)
    }

    private func waitUntilParked(_ m: MemoryMonitor) async throws {
        for _ in 0..<500 {
            if await m.snapshot().waiting == 1 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the caller never parked")
    }

    private func consensusImageExists(_ h: FrameHarness) async -> Bool {
        let config = await h.configManager.config()
        let path = config.outputPath
        let e = FileManager.default.enumerator(atPath: path)
        while let name = e?.nextObject() as? String {
            // Directories for the image kinds may exist already; only a file counts.
            var isDir: ObjCBool = false
            let full = (path as NSString).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: full, isDirectory: &isDir),
               !isDir.boolValue, name.lowercased().contains("consensus") { return true }
        }
        return false
    }

    func testACancelledConsensusOpReleasesNothing() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "reserve-op")
        harness = h
        let (m, full) = await fullMonitor()
        let op = HorizonConsensusOp(frame: h.frame, build: nil,
                                    rawImageBytes: 1024) { _ in }
        op.memoryMonitor = m
        let task = Task { try await op.run() }
        try await waitUntilParked(m)
        task.cancel()
        do {
            try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {}
        let consensusWritten = await consensusImageExists(h)
        XCTAssertFalse(consensusWritten)
        let reserved = await m.snapshot().reservedBytes
        XCTAssertEqual(reserved, full)
    }

    func testACancelledConsensusBuildReleasesNothing() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "reserve-build")
        harness = h
        let (m, full) = await fullMonitor()
        let errors = ErrorBox()
        let build = HorizonConsensusBuild(
          frames: h.frames, targets: [0], configManager: h.configManager,
          rawImageBytes: 1024 * 1024) { errors.add($0) }
        await build.setMemoryMonitor(m)
        let task = Task { try await build.prepare() }
        try await waitUntilParked(m)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {}
        XCTAssertEqual(errors.count, 0)
        let reserved = await m.snapshot().reservedBytes
        XCTAssertEqual(reserved, full)
    }

    func testACancelledSelfGatedKeypointRunReleasesItsSlotAndNoBytes() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "reserve-kp")
        harness = h
        let (m, full) = await fullMonitor()
        // The harness is not Sendable, so the Task captures the processor (an actor) only.
        let processor = await h.frame.alignmentProcessor
        await processor.setMemoryMonitor(m)
        // `keypointLimiter` is an actor `let`: from outside the module it needs `await`.
        let limiter = await frameGraphBuilder.keypointLimiter
        let before = limiter.inFlight
        let task = Task {
            try await processor.loadOrCreateOCVFeatures(
              of: .starAligned, selfGating: true)
        }
        try await waitUntilParked(m)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {}
        XCTAssertEqual(limiter.inFlight, before)
        let reserved = await m.snapshot().reservedBytes
        XCTAssertEqual(reserved, full)
    }
}

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
}
