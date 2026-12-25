import XCTest
@testable import StarCore

/// `FrameGraphBuilder.build` suspends many times before it enqueues anything.  A cancel that
/// landed in that window found an empty queue to cancel, and the build then enqueued the
/// whole graph anyway.
final class FrameGraphBuilderCancelTests: FrameHarnessTestCase {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// Start a build, cancel straight away, and make sure nothing is queued or completes later.
    /// The window is racy by nature, so this is repeated; the old code left operations queued
    /// whenever the cancel won the race.
    func testACancelDuringBuildLeavesNothingQueued() async throws {
        let h = try await FrameHarness.make(frameCount: 6, named: "cancelbuild")
        harness = h

        let frames = h.frames

        for attempt in 0..<8 {
            let builder = FrameGraphBuilder()
            await builder.set(configManager: h.configManager)
            let completed = Counter()
            let cancelled = Counter()

            let build = Task {
                await builder.build(frames: frames,
                                    closure: { _ in completed.bump() },
                                    errorClosure: { _ in },
                                    cancelledClosure: { cancelled.bump() })
            }
            // wait until the build has entered, then cancel while it is still constructing.
            // (A cancel that precedes the build's entry is a different, legitimate order:
            // that build starts after the cancel and is meant to run.)
            while await builder.buildsInProgress == 0 { await Task.yield() }
            let drained = await builder.cancelAllOperationsAndWait()
            await build.value
            XCTAssertTrue(drained, "attempt \(attempt): the cancel-and-wait timed out")

            try await Task.sleep(nanoseconds: 100_000_000)
            let queued = await builder.queue.operationCount
            XCTAssertEqual(queued, 0, "attempt \(attempt): operations were enqueued after the cancel")
            XCTAssertEqual(completed.value, 0, "attempt \(attempt): a cancelled build completed")
            XCTAssertEqual(cancelled.value, 1, "attempt \(attempt): the dropped build did not report a cancel")
        }
    }

    /// A refinement held on a frame actor, then stopped and released: the stop waits for it, and it queues nothing.
    func testACancelDuringRefinementSetUpLeavesNothingQueued() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "cancelrefine")
        harness = h
        let frames = h.frames
        let builder = FrameGraphBuilder()
        await builder.set(configManager: h.configManager)
        let completed = Counter()
        let cancelled = Counter()

        let hold = ActorHold()
        await hold.take(frames[1])
        defer { hold.release() }

        let refinement = Task {
            await builder.enqueueHorizonRefinement(refinementFrames: frames,
                                                   mergeFrames: frames,
                                                   errorClosure: { _ in },
                                                   completion: { _ in completed.bump() },
                                                   cancelledClosure: { cancelled.bump() })
        }
        try await assertStopWaits(builder, holding: hold)
        await refinement.value

        let queued = await builder.queue.operationCount
        XCTAssertEqual(queued, 0, "the refinement was enqueued after the cancel")
        XCTAssertEqual(completed.value, 0)
        XCTAssertEqual(cancelled.value, 1)
    }

    /// The same for a build held in its last pass over the frames, after everything else is built.
    func testACancelDuringTheLastLoopOfABuildLeavesNothingQueued() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "cancellastloop")
        harness = h
        let frames = h.frames
        let builder = FrameGraphBuilder()
        await builder.set(configManager: h.configManager)
        let completed = Counter()
        let cancelled = Counter()

        let hold = ActorHold()
        let held = Counter()
        await builder.set(beforeFrameGates: {
            await hold.take(frames[2])
            held.bump()
        })
        defer { hold.release() }

        let build = Task {
            await builder.build(frames: frames,
                                closure: { _ in completed.bump() },
                                errorClosure: { _ in },
                                cancelledClosure: { cancelled.bump() })
        }
        try await waitUntil("the build to reach its last loop") { held.value == 1 }
        try await assertStopWaits(builder, holding: hold)
        await build.value

        let queued = await builder.queue.operationCount
        XCTAssertEqual(queued, 0, "operations were enqueued after the cancel")
        XCTAssertEqual(completed.value, 0)
        XCTAssertEqual(cancelled.value, 1)
    }

    /// A cancel between the caller reading its mark and `build` being entered drops the build; a fresh mark does not.
    func testACancelBeforeABuildIsEnteredDropsItOnlyWithAnOlderMark() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "cancelbeforebuild")
        harness = h
        let builder = FrameGraphBuilder()
        await builder.set(configManager: h.configManager)
        let completed = Counter()
        let cancelled = Counter()

        let mark = await builder.cancelMark
        await builder.cancelAllOperations()
        await builder.build(frames: h.frames,
                            closure: { _ in completed.bump() },
                            errorClosure: { _ in },
                            cancelledClosure: { cancelled.bump() },
                            cancelledSince: mark)

        let queued = await builder.queue.operationCount
        XCTAssertEqual(queued, 0, "the build was enqueued after the cancel")
        XCTAssertEqual(completed.value, 0)
        XCTAssertEqual(cancelled.value, 1)

        // Suspended, so that nothing runs and the operations can be counted.
        builder.pause()
        let fresh = await builder.cancelMark
        await builder.build(frames: h.frames,
                            closure: { _ in completed.bump() },
                            errorClosure: { _ in },
                            cancelledClosure: { cancelled.bump() },
                            cancelledSince: fresh,
                            resumingPause: false)
        let kept = await builder.queue.operationCount
        XCTAssertGreaterThan(kept, 0, "a build with a current mark was dropped")
        XCTAssertEqual(cancelled.value, 1)
        let drained = await builder.cancelAllOperationsAndWait()
        XCTAssertTrue(drained)
    }

    /// Cancel while `hold` keeps the set-up from finishing: the cancel-and-wait must not return until it is let go.
    private func assertStopWaits(_ builder: FrameGraphBuilder, holding hold: ActorHold) async throws {
        try await waitUntil("the set-up to begin") { await builder.buildsInProgress > 0 }
        let before = await builder.cancelMark
        let returned = Counter()
        let stop = Task {
            let drained = await builder.cancelAllOperationsAndWait()
            returned.bump()
            return drained
        }
        try await waitUntil("the cancel") { await builder.cancelMark != before }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(returned.value, 0, "the stop returned while the set-up was still going")
        hold.release()
        let drained = await stop.value
        XCTAssertTrue(drained, "the cancel-and-wait timed out")
    }

    private func waitUntil(_ what: String, _ condition: () async -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !(await condition()) {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

/// Keeps a frame actor busy until `release`, so that every hop into it waits.
private final class ActorHold: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var released = false

    /// Returns once the actor is held.
    func take(_ frame: FrameAirplaneRemover) async {
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            Task { await frame.block(on: semaphore, entered: entered) }
        }
    }

    func release() {
        lock.lock(); defer { lock.unlock() }
        guard !released else { return }
        released = true
        semaphore.signal()
    }
}

private extension FrameAirplaneRemover {
    func block(on semaphore: DispatchSemaphore, entered: CheckedContinuation<Void, Never>) {
        entered.resume()
        semaphore.wait()
    }
}
