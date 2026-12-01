import XCTest
@testable import StarCore

/// `pause()` stops new operations starting while the running ones finish; `resume()` carries on; a cancel clears the pause.
/// Over stub operations, so what is running and what is waiting is the test's to decide.
final class FrameGraphBuilderPauseTests: XCTestCase {

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set() { lock.lock(); on = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    /// An operation that says it started, then runs until it is released.
    private final class StubOp: AsyncOperation, @unchecked Sendable {
        let started = Flag()
        let completed = Flag()
        let release = Flag()

        init(released: Bool = false) {
            super.init(for: .merge)
            if released { release.set() }
        }

        override func asyncExecute() async {
            started.set()
            while !release.value && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            if release.value { completed.set() }
        }
    }

    private func wait(for what: String, _ condition: () -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Long enough for an operation the queue was going to start to have started.
    private func settle() async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    func testNothingStartsWhilePausedAndTheRunFinishesAfterResume() async throws {
        let builder = FrameGraphBuilder()
        let running = StubOp()
        let dependent = StubOp(released: true)
        dependent.addDependency(running)
        // added once paused
        let independent = StubOp(released: true)
        let finished = Flag()
        let completion = GraphCompletionOp { finished.set() }
        completion.addDependency(running)
        completion.addDependency(dependent)
        completion.addDependency(independent)
        for op in [running, dependent, completion] as [Operation] { await builder.add(operation: op) }
        try await wait(for: "the first operation to start") { running.started.value }

        builder.pause()
        XCTAssertTrue(builder.isPaused)
        // ready to run at once, with nothing but the pause to hold it
        await builder.add(operation: independent)

        running.release.set()
        try await wait(for: "the running operation to finish") { running.isFinished }
        XCTAssertTrue(running.completed.value, "the running operation did not run to its end")
        try await settle()
        XCTAssertFalse(dependent.started.value, "a dependent started while paused")
        XCTAssertFalse(independent.started.value, "a new operation started while paused")
        XCTAssertFalse(finished.value, "a paused run was reported finished")

        builder.resume()
        XCTAssertFalse(builder.isPaused)
        try await wait(for: "the run to finish") { finished.value }
        XCTAssertTrue(dependent.completed.value)
        XCTAssertTrue(independent.completed.value)
    }

    func testCancelWhilePausedStopsTheRunAndUnpauses() async throws {
        let builder = FrameGraphBuilder()
        let running = StubOp()
        let waiting = StubOp(released: true)
        waiting.addDependency(running)
        let finished = Flag()
        let completion = GraphCompletionOp { finished.set() }
        completion.addDependency(waiting)
        for op in [running, waiting, completion] as [Operation] { await builder.add(operation: op) }
        try await wait(for: "the first operation to start") { running.started.value }

        builder.pause()
        let drained = await builder.cancelAllOperationsAndWait(timeout: .seconds(30))
        XCTAssertTrue(drained, "the cancelled operations stayed on the paused queue")
        XCTAssertFalse(builder.isPaused)
        XCTAssertFalse(waiting.started.value, "a cancelled operation ran")
        XCTAssertFalse(finished.value, "a cancelled run was reported finished")

        let next = StubOp(released: true)
        await builder.add(operation: next)
        try await wait(for: "the next run's operation") { next.completed.value }
    }

    /// A build with no config manager returns at once, which leaves only what it does to the pause.
    func testANewBuildStartsUnpausedUnlessTheCallerKeepsThePause() async throws {
        let builder = FrameGraphBuilder()

        builder.pause()
        await builder.build(frames: [], closure: { _ in }, errorClosure: { _ in }, resumingPause: false)
        XCTAssertTrue(builder.isPaused)

        await builder.build(frames: [], closure: { _ in }, errorClosure: { _ in })
        XCTAssertFalse(builder.isPaused)
    }
}
