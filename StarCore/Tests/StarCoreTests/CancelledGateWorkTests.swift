import XCTest
@testable import StarCore

/// A Stop cancels the queue's operations while they wait for CPU and disk slots: the work
/// they were waiting to do does not run, and none of it is reported as a failed frame.
final class CancelledGateWorkTests: XCTestCase {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    /// Runs `body` in a task that is already cancelled, so every gate refuses it.
    private func cancelled(_ body: @escaping @Sendable () async -> Void) async {
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await body()
        }.value
    }

    private func harness(named name: String) async throws -> FrameHarness {
        let harness = try await FrameHarness.make(frameCount: 3, named: name)
        await harness.updateConfig {
            $0.useGPUForMerge = false
            $0.horizonDetectionEnabled = true
            $0.tripodHeadWasMoving = false
        }
        return harness
    }

    func testCancelledHomographyOpReportsNoError() async throws {
        let harness = try await harness(named: "cancel-homography")
        defer { harness.cleanUp() }
        for forStars in [true, false] {
            let errors = Counter()
            let op = HomographyOp(forStars: forStars,
                                  frame: harness.frame,
                                  mode: forStars ? .starAligned : .earthAligned,
                                  errorClosure: { _ in errors.add() })
            await cancelled { await op.asyncExecute() }
            XCTAssertEqual(errors.value, 0, "forStars \(forStars)")
        }
    }

    func testCancelledHorizonMergeOpReportsNoErrorAndWritesNoMask() async throws {
        let harness = try await harness(named: "cancel-horizon-merge")
        defer { harness.cleanUp() }
        let errors = Counter()
        let op = HorizonMergeOp(frame: harness.frame, errorClosure: { _ in errors.add() })
        await cancelled { await op.asyncExecute() }
        XCTAssertEqual(errors.value, 0)
        XCTAssertFalse(harness.frame.mergedHorizonMaskExistsOnDisk())
    }

    func testCancelledThrowingRunsDoNotRunTheirWork() async {
        let ran = Counter()
        let refused = Counter()
        let path = NSTemporaryDirectory() + "cancelled-run"
        await cancelled {
            do { try await NativeWork.runUnlessCancelled { ran.add() } }
            catch is CancellationError { refused.add() }
            catch {}
            do { try await IOWork.runUnlessCancelled(path: path) { ran.add() } }
            catch is CancellationError { refused.add() }
            catch {}
        }
        XCTAssertEqual(ran.value, 0)
        XCTAssertEqual(refused.value, 2)
    }

    /// The load is shared and runs in its own task, so it has to be told of the cancel.
    func testALoadWaitingForAStreamIsDroppedWhenItsOnlyCallerIsCancelled() async throws {
        let harness = try await harness(named: "cancel-load")
        defer { harness.cleanUp() }
        let path = try XCTUnwrap(harness.imageAccessor.nameForImage(
                                   frameIndex: 1, ofType: .original, atSize: .original))
        let gate = IOWork.gate(forVolume: IOWork.volume(of: path))
        var held = 0
        while gate.inFlight < gate.max { await gate.acquireIgnoringCancellation(); held += 1 }
        defer { for _ in 0..<held { gate.release() } }

        let cache = ImageCache()
        let load = Task { await cache.loadImage(filename: path) == nil }
        while gate.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        load.cancel()
        // returns with every stream still held, so nothing was read
        let empty = await load.value
        XCTAssertTrue(empty)
        XCTAssertEqual(gate.waiting, 0)
    }
}
