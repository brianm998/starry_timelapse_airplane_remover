import XCTest
@testable import StarCore
import StarCppBridge

/// A run empties the GPU pools when it is over, and not while anything is still using them.
final class GPUPoolTrimTests: FrameHarnessTestCase {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private final class ErrorList: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func append(_ error: String) { lock.lock(); all.append(error); lock.unlock() }
        func elements() -> [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    /// Runs until released, whether or not it has been cancelled, as an operation in the middle
    /// of a GPU call does.
    private final class StubOp: AsyncOperation, @unchecked Sendable {
        let started = Counter()
        let release = Counter()

        init(name: String) {
            super.init(for: .merge)
            self.name = name
        }

        override func asyncExecute() async {
            started.bump()
            while release.value == 0 {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) { c.resume() }
                }
            }
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(120)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Big enough, with a fixed star field, to align: smaller frames abort the run.
    private func alignableHarness(named name: String) async throws -> FrameHarness {
        try await FrameHarness.make(frameCount: 3, width: 640, height: 480,
                                    staticStars: true, named: name) { config, _ in
            config.useGPUForMerge = false
        }
    }

    /// The texture pool is one per process, so what it holds by the time a run reports says
    /// nothing about that run: other work in the test process may have used it since. Whether
    /// the trim emptied it is checked inside the trim; these only record it for a failure message.
    private final class PoolLog: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        func record(_ when: String) {
            let s = GPUOps.texturePoolStats
            lock.lock(); defer { lock.unlock() }
            lines.append("\(when): hits \(s.hits), misses \(s.misses), heldBytes \(s.heldBytes)")
        }

        var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "; ") }
    }

    private struct TrimRecord: Sendable {
        let trims = Counter()
        /// Trims that left the texture pool empty.
        let emptied = Counter()
        let pool = PoolLog()
        let errors = ErrorList()

        func builder() -> FrameGraphBuilder {
            FrameGraphBuilder(trimGPUPools: { [trims, emptied, pool] in
                GPUOps.trimTexturePool()
                if GPUOps.texturePoolStats.heldBytes == 0 { emptied.bump() }
                pool.record("trim")
                trims.bump()
            })
        }

        var diagnostics: String {
            "errors: \(errors.elements()); trims: \(trims.value), emptied: \(emptied.value); \(pool.text)"
        }
    }

    func testAFinishedRunHasEmptiedThePoolsWhenItReports() async throws {
        let h = try await alignableHarness(named: "pooltrim")
        harness = h
        let record = TrimRecord()
        let builder = record.builder()
        await builder.set(configManager: h.configManager)

        let completed = Counter()
        let trimsAtReport = Counter()
        await builder.build(frames: h.frames,
                            closure: { _ in
                                if record.trims.value > 0 { trimsAtReport.bump() }
                                record.pool.record("report")
                                completed.bump()
                            },
                            errorClosure: { record.errors.append($0) })
        try await waitUntil("the run to finish (\(record.diagnostics))") { completed.value == 1 }
        XCTAssertEqual(record.errors.elements(), [], record.diagnostics)

        XCTAssertEqual(trimsAtReport.value, 1,
                       "the run reported without emptying the GPU pools; \(record.diagnostics)")
        XCTAssertGreaterThan(record.emptied.value, 0,
                             "the trim left the texture pool full; \(record.diagnostics)")
    }

    /// A very short graph can report before `build` has returned.
    func testARunThatReportsBeforeBuildReturnsHasEmptiedThePools() async throws {
        let h = try await alignableHarness(named: "pooltrimearly")
        harness = h
        let record = TrimRecord()
        let builder = record.builder()
        await builder.set(configManager: h.configManager)

        let completed = Counter()
        let trimsAtReport = Counter()
        // holds `build` after the enqueue until the run has reported
        await builder.set(afterEnqueue: {
            let deadline = Date().addingTimeInterval(120)
            while completed.value == 0 && Date() < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        })
        await builder.build(frames: h.frames,
                            closure: { _ in
                                if record.trims.value > 0 { trimsAtReport.bump() }
                                record.pool.record("report")
                                completed.bump()
                            },
                            errorClosure: { record.errors.append($0) })

        XCTAssertEqual(record.errors.elements(), [], record.diagnostics)
        XCTAssertEqual(completed.value, 1,
                       "the run did not report while `build` was held; \(record.diagnostics)")
        XCTAssertEqual(trimsAtReport.value, 1,
                       "the run reported without emptying the GPU pools; \(record.diagnostics)")
        XCTAssertGreaterThan(record.emptied.value, 0,
                             "the trim left the texture pool full; \(record.diagnostics)")
    }

    /// An aborted run asks for its report from inside the validation op, which is still unfinished.
    func testAnAbortedRunHasEmptiedThePoolsWhenItReports() async throws {
        // too small to align
        let h = try await FrameHarness.make(frameCount: 3, named: "pooltrimabort") { config, _ in
            config.useGPUForMerge = false
        }
        harness = h
        let trims = Counter()
        let builder = FrameGraphBuilder(trimGPUPools: {
            GPUOps.trimTexturePool()
            trims.bump()
        })
        await builder.set(configManager: h.configManager)
        // holds the validation op unfinished while the report is made
        await builder.set(afterAbort: { Thread.sleep(forTimeInterval: 0.5) })

        let completed = Counter()
        let trimsAtReport = Counter()
        let errors = ErrorList()
        await builder.build(frames: h.frames,
                            closure: { _ in
                                if trims.value > 0 { trimsAtReport.bump() }
                                completed.bump()
                            },
                            errorClosure: { errors.append($0) })
        try await waitUntil("the run to report") { completed.value == 1 }

        XCTAssertFalse(errors.elements().isEmpty, "the run did not abort")
        XCTAssertEqual(trimsAtReport.value, 1, "the aborted run reported without emptying the GPU pools")
    }

    func testACancelledRunEmptiesThePoolsOnceItsOperationsStop() async throws {
        let trims = Counter()
        let builder = FrameGraphBuilder(trimGPUPools: { trims.bump() })
        let op = StubOp(name: "held")
        await builder.add(operation: op)
        try await waitUntil("the operation to start") { op.started.value == 1 }

        await builder.cancelAllOperations()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(trims.value, 0, "trimmed while a cancelled operation was still running")

        op.release.bump()
        try await waitUntil("the trim") { trims.value == 1 }
    }

    func testThePoolsAreNotTrimmedWhileARunIsActive() async throws {
        let trims = Counter()
        let builder = FrameGraphBuilder(trimGPUPools: { trims.bump() })
        let op = StubOp(name: "held")
        await builder.add(operation: op)
        try await waitUntil("the operation to start") { op.started.value == 1 }

        await builder.trimGPUPoolsWhenIdle()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(trims.value, 0)

        op.release.bump()
        try await waitUntil("the trim") { trims.value == 1 }
    }
}
