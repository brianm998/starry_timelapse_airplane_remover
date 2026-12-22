import XCTest
import Foundation
@testable import StarCore

/// An edit made while its frame is being saved has to reach the finished image.
final class FrameSaveQueueTests: FrameHarnessTestCase {

    /// Stands in for `loadOutliers()` + `finish()`: each save reads the decision, waits to be
    /// released, then writes what it read and marks the frame complete, as `finish()` does.
    private actor HeldWrites {
        var decision = "old"
        var image = ""
        var started = 0
        var ended = 0
        private var released = 0

        func edit(_ newDecision: String) { decision = newDecision }
        func release(_ count: Int) { released = count }

        func write(_ frame: FrameAirplaneRemover) async throws {
            started += 1
            let number = started
            let read = decision
            while released < number { try await Task.sleep(nanoseconds: 10_000_000) }
            image = read
            await frame.set(state: .writingOutputFile)
            await frame.set(state: .complete)
        }

        func saveDone() { ended += 1 }
    }

    private func setUpQueue() async throws -> (FrameSaveQueue, FrameAirplaneRemover, HeldWrites) {
        let h = try await FrameHarness.make(frameCount: 1, named: "savequeue") { config, _ in
            config.useGPUForMerge = false
        }
        harness = h
        let writes = HeldWrites()
        let queue = await MainActor.run {
            let queue = FrameSaveQueue()
            queue.writeFrame = { try await writes.write($0) }
            return queue
        }
        return (queue, h.frame, writes)
    }

    private func eventually(_ what: String,
                      file: StaticString = #filePath,
                      line: UInt = #line,
                      until condition: () async -> Bool) async throws
    {
        let deadline = Date().addingTimeInterval(30)
        while !(await condition()) {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func save(_ frame: FrameAirplaneRemover, on queue: FrameSaveQueue,
                      writes: HeldWrites) async throws
    {
        try await queue.saveNow(frame: frame) { await writes.saveDone() }
        try await eventually("the first save to start") { await writes.started == 1 }
    }

    private func edit(_ frame: FrameAirplaneRemover, writes: HeldWrites) async {
        await writes.edit("new")
        await frame.markAsChanged()
    }

    private func assertSaved(_ frame: FrameAirplaneRemover, writes: HeldWrites, image expected: String,
                             file: StaticString = #filePath, line: UInt = #line) async
    {
        let image = await writes.image
        let state = await frame.processingState()
        let saving = await frame.savingState()
        XCTAssertEqual(image, expected, file: file, line: line)
        XCTAssertEqual(state, .complete, file: file, line: line)
        XCTAssertEqual(saving, .notSaving, file: file, line: line)
    }

    private func assertStillModified(_ frame: FrameAirplaneRemover,
                                     file: StaticString = #filePath, line: UInt = #line) async
    {
        let state = await frame.processingState()
        XCTAssertEqual(state, .userModified, file: file, line: line)
    }

    func testASaveWithNoEditDuringItEndsComplete() async throws {
        let (queue, frame, writes) = try await setUpQueue()
        await edit(frame, writes: writes)
        try await save(frame, on: queue, writes: writes)
        await writes.release(1)
        try await eventually("the save to end") { await writes.ended == 1 }
        await assertSaved(frame, writes: writes, image: "new")
    }

    func testAnEditDuringASaveThatEndsBeforeTheTimerIsSavedAgain() async throws {
        let (queue, frame, writes) = try await setUpQueue()
        try await save(frame, on: queue, writes: writes)
        await edit(frame, writes: writes)
        await queue.readyToSave(frame: frame, waitTime: 1) { await writes.saveDone() }
        try await eventually("the edit to be queued") { await frame.savingState() == .inPurgatory }

        await writes.release(1)
        try await eventually("the first save to end") { await writes.ended == 1 }
        await assertStillModified(frame)
        let queued = await frame.savingState()
        XCTAssertEqual(queued, .inPurgatory)

        try await eventually("the second save to start") { await writes.started == 2 }
        await assertStillModified(frame)
        await writes.release(2)
        try await eventually("the second save to end") { await writes.ended == 2 }
        await assertSaved(frame, writes: writes, image: "new")
    }

    func testATimerFiringDuringASaveWaitsForItAndThenSaves() async throws {
        let (queue, frame, writes) = try await setUpQueue()
        try await save(frame, on: queue, writes: writes)
        await edit(frame, writes: writes)
        await queue.readyToSave(frame: frame, waitTime: 0.1) { await writes.saveDone() }
        try await eventually("the second save to be pending") { await frame.savingState() == .savePending }
        try await Task.sleep(nanoseconds: 200_000_000)
        let concurrent = await writes.started
        XCTAssertEqual(concurrent, 1, "two saves of one frame must not run at once")

        await writes.release(1)
        try await eventually("the second save to start") { await writes.started == 2 }
        await assertStillModified(frame)
        await writes.release(2)
        try await eventually("the second save to end") { await writes.ended == 2 }
        await assertSaved(frame, writes: writes, image: "new")
    }

    func testFlushSavesAFrameAgainThatWasEditedWhileItWasBeingSaved() async throws {
        let (queue, frame, writes) = try await setUpQueue()
        try await save(frame, on: queue, writes: writes)
        await edit(frame, writes: writes)
        await queue.readyToSave(frame: frame, waitTime: 60) { }
        try await eventually("the edit to be queued") { await frame.savingState() == .inPurgatory }

        let flush = Task { await queue.flush(frames: [frame], timeout: 30) }
        await writes.release(2)
        await flush.value
        await assertSaved(frame, writes: writes, image: "new")
    }

    func testFlushSavesAFrameEditedDuringTheSaveItWaitedFor() async throws {
        let (queue, frame, writes) = try await setUpQueue()
        try await save(frame, on: queue, writes: writes)

        let flush = Task { await queue.flush(frames: [frame], timeout: 30) }
        try await Task.sleep(nanoseconds: 200_000_000) // flush is now waiting on the held save
        await edit(frame, writes: writes)
        await writes.release(2)
        await flush.value
        await assertSaved(frame, writes: writes, image: "new")
    }
}
