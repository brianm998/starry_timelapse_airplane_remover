import XCTest
import StarCore
import StarDaemonMessages
import SwiftProtobuf
@testable import StardLib

/// `Dispatcher` is the daemon's routing table: it maps a method string to a handler, runs it in
/// its own Task, and keeps the Task around so `Processing.Cancel` can reach it.  Everything the
/// client can ask for arrives through `dispatch`.
///
/// These tests register their own handlers rather than the real ones, so routing can be checked
/// without standing up a session or touching an image.  The unknown-method error path is covered
/// end to end by `DaemonIntegrationTests.testUnknownMethodReturnsError`, which can observe the
/// error envelope on the wire — this file cannot, since the outbound stream is private to
/// `StdioTransport`, so it stops at what the routing itself decides.
final class DispatcherTests: XCTestCase {

    /// A transport that is constructed but never started: `send` yields into an `AsyncStream`
    /// nobody drains, so nothing is written to any file descriptor.  Calling `startWriter()`
    /// would write real frames to the test process's stdout.
    private func transport() -> StdioTransport { StdioTransport() }

    private func sessions() -> SessionManager {
        SessionManager(scratchRoot: NSTemporaryDirectory())
    }

    private func dispatcher() -> Dispatcher {
        Dispatcher(transport: transport(), sessions: sessions())
    }

    private func envelope(id: UInt64, method: String, payload: Data = Data()) -> Star_V1_Envelope {
        var env = Star_V1_Envelope()
        env.id = id
        env.kind = .request
        env.method = method
        env.payload = payload
        return env
    }

    /// Records what handlers were called with.  The handlers run in detached Tasks, so this is
    /// an actor and the tests poll it.
    private actor Calls {
        private(set) var entries: [(method: String, id: UInt64, payload: Data)] = []
        func record(_ method: String, _ id: UInt64, _ payload: Data) {
            entries.append((method, id, payload))
        }
        var count: Int { entries.count }
        var methods: [String] { entries.map(\.method) }
    }

    /// Handlers are dispatched onto their own Task, so a test has to wait for them rather than
    /// assume they have run by the time `dispatch` returns.
    private func waitForCalls(_ calls: Calls, toReach expected: Int) async throws {
        for _ in 0..<400 {
            if await calls.count >= expected { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let got = await calls.count
        XCTFail("expected \(expected) handler calls, saw \(got)")
    }

    // MARK: - closing a session during a classification of all its frames

    private func sessionPayload(_ id: String) throws -> Data {
        var ref = Star_V1_SessionRef()
        ref.sessionID = id
        return try ref.serializedData()
    }

    /// `Session.Close` waits in line behind the classification, so it has to cancel it; another session's is left alone.
    func testClosingASessionCancelsItsClassificationOfAllFrames() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Outlier.ApplyDecisionTreeAllFrames") { id, payload, _ in
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
            await calls.record("sweep", id, payload)
        }
        await dispatcher.register(method: "Session.Close") { id, payload, _ in
            await calls.record("close", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Outlier.ApplyDecisionTreeAllFrames",
                                                     payload: try sessionPayload("a")))
        await dispatcher.dispatch(envelope: envelope(id: 2, method: "Session.Close", payload: try sessionPayload("b")))
        try await waitForCalls(calls, toReach: 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        let beforeOwnClose = await calls.methods
        XCTAssertEqual(beforeOwnClose, ["close"], "another session's close stopped the classification")

        await dispatcher.dispatch(envelope: envelope(id: 3, method: "Session.Close", payload: try sessionPayload("a")))
        try await waitForCalls(calls, toReach: 3)
        let methods = await calls.methods
        XCTAssertEqual(methods, ["close", "sweep", "close"])
    }

    // MARK: - routing

    func testARegisteredMethodReachesItsHandler() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.One") { id, payload, _ in
            await calls.record("Test.One", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 7, method: "Test.One"))

        try await waitForCalls(calls, toReach: 1)
        let methods = await calls.methods
        XCTAssertEqual(methods, ["Test.One"])
    }

    /// The point of the table: one method must not run another's handler.
    func testEachMethodReachesOnlyItsOwnHandler() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        for name in ["Test.One", "Test.Two", "Test.Three"] {
            await dispatcher.register(method: name) { id, payload, _ in
                await calls.record(name, id, payload)
            }
        }
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Test.Two"))

        try await waitForCalls(calls, toReach: 1)
        let methods = await calls.methods
        XCTAssertEqual(methods, ["Test.Two"], "dispatch ran the wrong handler")
    }

    /// The id has to arrive intact or the response would be attributed to the wrong request, and
    /// the payload is the request body — a handler that got someone else's bytes would decode
    /// garbage.
    func testTheIdAndPayloadArriveVerbatim() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()
        let body = Data([0x00, 0xFF, 0x10, 0x42, 0x00])

        await dispatcher.register(method: "Test.Echo") { id, payload, _ in
            await calls.record("Test.Echo", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 0xDEAD_BEEF,
                                                    method: "Test.Echo",
                                                    payload: body))

        try await waitForCalls(calls, toReach: 1)
        let entries = await calls.entries
        XCTAssertEqual(entries.first?.id, 0xDEAD_BEEF)
        XCTAssertEqual(entries.first?.payload, body, "the payload was altered in transit")
    }

    func testAnEmptyPayloadIsPassedThroughAsEmpty() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.Empty") { id, payload, _ in
            await calls.record("Test.Empty", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Test.Empty"))

        try await waitForCalls(calls, toReach: 1)
        let entries = await calls.entries
        XCTAssertEqual(entries.first?.payload, Data())
    }

    /// Method strings are matched exactly — no trimming, no case folding.  A near miss has to
    /// take the unknown-method path rather than the closest handler.
    func testMethodMatchingIsExact() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Outlier.List") { id, payload, _ in
            await calls.record("Outlier.List", id, payload)
        }
        for nearMiss in ["outlier.list", "Outlier.list", "OutlierList", "Outlier.List ",
                         " Outlier.List", "Outlier.Lis"] {
            await dispatcher.dispatch(envelope: envelope(id: 1, method: nearMiss))
        }

        // give any mistakenly-dispatched handler time to run before asserting nothing did
        try await Task.sleep(nanoseconds: 50_000_000)
        let count = await calls.count
        XCTAssertEqual(count, 0, "a near miss reached the handler")
    }

    /// Registering the same method twice silently replaces, which is worth knowing: it is how a
    /// duplicated line in `registerAll` would lose one of the two without any warning.
    func testRegisteringAMethodTwiceKeepsOnlyTheLater() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.Dup") { id, payload, _ in
            await calls.record("first", id, payload)
        }
        await dispatcher.register(method: "Test.Dup") { id, payload, _ in
            await calls.record("second", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Test.Dup"))

        try await waitForCalls(calls, toReach: 1)
        let methods = await calls.methods
        XCTAssertEqual(methods, ["second"], "the later registration should have won")
    }

    func testTheSameMethodCanBeDispatchedRepeatedly() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.Repeat") { id, payload, _ in
            await calls.record("Test.Repeat", id, payload)
        }
        for id in UInt64(1)...5 {
            await dispatcher.dispatch(envelope: envelope(id: id, method: "Test.Repeat"))
        }

        try await waitForCalls(calls, toReach: 5)
        let entries = await calls.entries
        XCTAssertEqual(entries.map(\.id).sorted(), [1, 2, 3, 4, 5],
                       "every request should have reached the handler with its own id")
    }

    // MARK: - cancellation

    /// `Processing.Cancel` works by cancelling the Task servicing a request id, so cancellation
    /// has to actually reach the running handler.
    func testCancellingAnIdReachesTheRunningHandler() async throws {
        let dispatcher = self.dispatcher()
        let started = Calls()
        let observed = Calls()

        await dispatcher.register(method: "Test.Long") { id, payload, _ in
            await started.record("started", id, payload)
            // run until cancelled
            for _ in 0..<400 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            if Task.isCancelled { await observed.record("cancelled", id, payload) }
        }

        await dispatcher.dispatch(envelope: envelope(id: 99, method: "Test.Long"))
        try await waitForCalls(started, toReach: 1)

        await dispatcher.cancel(id: 99)
        try await waitForCalls(observed, toReach: 1)

        let methods = await observed.methods
        XCTAssertEqual(methods, ["cancelled"], "the handler never saw its Task cancelled")
    }

    /// Cancelling one request must not disturb another that happens to be in flight.
    func testCancellingOneIdLeavesAnotherRunning() async throws {
        let dispatcher = self.dispatcher()
        let started = Calls()
        let cancelled = Calls()
        let finished = Calls()

        await dispatcher.register(method: "Test.Watch") { id, payload, _ in
            await started.record("started", id, payload)
            for _ in 0..<100 {
                if Task.isCancelled { await cancelled.record("cancelled", id, payload); return }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            await finished.record("finished", id, payload)
        }

        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Test.Watch"))
        await dispatcher.dispatch(envelope: envelope(id: 2, method: "Test.Watch"))
        try await waitForCalls(started, toReach: 2)

        await dispatcher.cancel(id: 1)
        try await waitForCalls(cancelled, toReach: 1)

        let cancelledIDs = await cancelled.entries.map(\.id)
        XCTAssertEqual(cancelledIDs, [1], "the wrong request was cancelled")
        let doneIDs = await finished.entries.map(\.id)
        XCTAssertFalse(doneIDs.contains(1))
    }

    /// A `Cancel` can arrive for a request that already finished, or one that was never seen —
    /// neither may trap.
    func testCancellingAnUnknownOrFinishedIdIsHarmless() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.Quick") { id, payload, _ in
            await calls.record("Test.Quick", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 5, method: "Test.Quick"))
        try await waitForCalls(calls, toReach: 1)

        await dispatcher.cancel(id: 5)          // already done
        await dispatcher.cancel(id: 5)          // twice
        await dispatcher.cancel(id: 12345)      // never dispatched
        await dispatcher.taskCompleted(id: 999) // never dispatched

        // still able to serve requests afterwards
        await dispatcher.dispatch(envelope: envelope(id: 6, method: "Test.Quick"))
        try await waitForCalls(calls, toReach: 2)
    }

    /// `taskCompleted` is how a handler drops itself from the registry when it finishes.  A later
    /// cancel for that id then has nothing to do, which must still be safe.
    func testCompletingThenCancellingIsSafe() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()

        await dispatcher.register(method: "Test.Done") { id, payload, t in
            await calls.record("Test.Done", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 3, method: "Test.Done"))
        try await waitForCalls(calls, toReach: 1)

        await dispatcher.taskCompleted(id: 3)
        await dispatcher.cancel(id: 3)
    }

    // MARK: - the real registration table

    /// `registerAll` is a long list of hand-written method strings and `register` overwrites
    /// silently, so a duplicated or mistyped line would go unnoticed.  The table is checked by
    /// reading the source, because `handlers` is private and every real handler needs a session.
    ///
    /// This is the same approach the gui's `SettingsWiringTests` takes for the same reason.
    private func registerAllMethodNames() throws -> [String] {
        // daemon/Tests/StarDaemonTests/DispatcherTests.swift -> daemon/Sources/stard/Dispatcher.swift
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // StarDaemonTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // daemon
            .appendingPathComponent("Sources/stard/Dispatcher.swift")
        let text = try String(contentsOf: source, encoding: .utf8)

        let pattern = #"register\(method:\s*"([^"]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }
    }

    func testTheRegistrationTableParsesAtAll() throws {
        let names = try registerAllMethodNames()
        XCTAssertGreaterThan(names.count, 30,
                             "only found \(names.count) registrations; the pattern has probably "
                             + "stopped matching Dispatcher.swift")
    }

    /// The failure this guards: two lines registering the same method, where the second silently
    /// replaces the first and one handler becomes unreachable.
    func testNoMethodIsRegisteredTwice() throws {
        let names = try registerAllMethodNames()
        let duplicates = Dictionary(grouping: names, by: { $0 }).filter { $0.value.count > 1 }.keys
        XCTAssertTrue(duplicates.isEmpty,
                      "these methods are registered more than once, so the earlier handler is "
                      + "unreachable: \(duplicates.sorted())")
    }

    /// Every method is `Category.Name`.  A missing dot or a stray space would be a method the
    /// client can never successfully call, and nothing else would report it.
    func testEveryMethodNameIsWellFormed() throws {
        for name in try registerAllMethodNames() {
            let parts = name.components(separatedBy: ".")
            XCTAssertEqual(parts.count, 2, "\(name) is not Category.Name")
            for part in parts {
                XCTAssertFalse(part.isEmpty, "\(name) has an empty component")
                XCTAssertEqual(part, part.trimmingCharacters(in: .whitespaces),
                               "\(name) has whitespace around a component")
                XCTAssertTrue(part.first?.isUppercase ?? false,
                              "\(name) does not use UpperCamelCase throughout")
            }
        }
    }

    /// The surface the Kotlin client codes against.  Listed explicitly so that removing or
    /// renaming a method — which would break that client silently, since the method is a plain
    /// string on both sides — has to be a deliberate edit here too.
    func testTheExpectedMethodSurfaceIsRegistered() throws {
        let expected: Set<String> = [
          "Daemon.Hello", "Daemon.Shutdown", "Daemon.SetLogLevel", "Blob.GetSteps", "Blob.SetCustomSteps",
          "Session.OpenSequence", "Session.OpenConfig", "Session.DownloadVideo", "Session.OpenVideo", "Session.ProbeVideo", "Session.GetFreeSpace", "Session.OpenSequenceStream", "Session.OpenConfigStream", "Session.InspectConfig",
          "Session.Close", "Session.List",
          "Sequence.GetConfig", "Sequence.UpdateConfig", "Sequence.GetProgressSurvey", "Sequence.GetKeypointAdvice", "Sequence.PreviewConfigChange",
          "Frame.Get", "Frame.GetPreview", "Frame.GetOutlierLabelImage", "Frame.GetOutlierTrashImage", "Frame.SetCleanMethod", "Frame.SetNeighborOverride",
          "Frame.Prioritize", "Frame.GetEta", "Frame.FindOutliers",
          "Outlier.List", "Outlier.ListTrash", "Outlier.SetDecisions", "Outlier.RenderFrame",
          "Outlier.ApplyDecisionTree", "Outlier.ApplyDecisionTreeAllFrames",
          "Outlier.SetDecisionsInArea", "Outlier.SetDecisionsOverlapping", "Outlier.ApplyAreaTool", "Outlier.SetAll", "Outlier.GetFeatures",
          "Outlier.GetLineCandidates", "Outlier.SetLine", "Debug.GetHoughLineFinderArgs", "Debug.SetHoughLineFinderArgs",
          "Processing.Start", "Processing.Restart", "Processing.StreamProgress", "Processing.Cancel",
          "Processing.Pause", "Processing.Resume", "Processing.ReprocessFrames",
          "Export.RenderSequence", "Export.Video", "Export.GetVideoCapabilities", "Export.GetDefaultVideoPath",
          "Alignment.Get", "Alignment.GetSequence",
          "Horizon.SetReference", "Horizon.GetReference", "Horizon.ClearReference",
          "Horizon.Reprocess", "Horizon.GetOverlay", "Horizon.ComputeInBand", "Horizon.GetBest",
          "Horizon.ReferenceUpdated", "Horizon.DeferRefinement", "Horizon.RunRefinement",
          "Horizon.GetAutomatic", "Horizon.GetRefinementStatus", "Horizon.GetTunedParameters", "Horizon.SetTunedParameters",
          "Horizon.EstimateSubmission", "Horizon.StartSubmission", "Horizon.SubmissionProgress",
          "Horizon.CancelSubmission",
          "Help.GetSystemReport", "Help.Submit", "Help.ListLogs",
          "Cleanup.Estimate", "Cleanup.Run",
        ]
        let actual = Set(try registerAllMethodNames())

        XCTAssertTrue(expected.subtracting(actual).isEmpty,
                      "no longer registered: \(expected.subtracting(actual).sorted())")
        XCTAssertTrue(actual.subtracting(expected).isEmpty,
                      "newly registered and not yet listed here: "
                      + "\(actual.subtracting(expected).sorted())")
    }

    /// `registerAll` on a real dispatcher must not trap — it reads `sessions.scratchRoot` and
    /// builds every closure.
    func testRegisterAllCompletesOnARealDispatcher() async {
        let dispatcher = self.dispatcher()
        await dispatcher.registerAll()
    }

    // MARK: - a cancel that arrives first

    /// A handler that waits to be cancelled and records whether it was.
    private actor Outcome {
        private(set) var cancelled: Bool?
        func set(_ v: Bool) { cancelled = v }
    }

    /// The reader hands a request and its cancel to the dispatcher as two separate tasks, so the
    /// cancel can arrive first. It used to find nothing under the id and do nothing, and the
    /// request then ran to completion.
    func testACancelThatArrivesBeforeItsRequestStillCancelsIt() async throws {
        let dispatcher = self.dispatcher()
        let outcome = Outcome()
        await dispatcher.register(method: "Test.Slow") { _, _, _ in
            // up to 10 s, but only if nobody cancels us
            for _ in 0..<1000 {
                if Task.isCancelled { await outcome.set(true); return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            await outcome.set(false)
        }

        await dispatcher.cancel(id: 77)                       // first
        let pending = await dispatcher.pendingEarlyCancelCount
        XCTAssertEqual(pending, 1)
        await dispatcher.dispatch(envelope: envelope(id: 77, method: "Test.Slow"))   // then the request

        for _ in 0..<400 {
            if await outcome.cancelled != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let cancelled = await outcome.cancelled
        XCTAssertEqual(cancelled, true, "the request ran as if it had never been cancelled")
        let left = await dispatcher.pendingEarlyCancelCount
        XCTAssertEqual(left, 0, "the remembered cancel was not consumed")
    }

    /// A cancel for another id must not touch this request.
    func testAnEarlyCancelForAnotherIdLeavesARequestAlone() async throws {
        let dispatcher = self.dispatcher()
        let outcome = Outcome()
        await dispatcher.register(method: "Test.Quick") { _, _, _ in
            await outcome.set(Task.isCancelled)
        }
        await dispatcher.cancel(id: 5)
        await dispatcher.dispatch(envelope: envelope(id: 6, method: "Test.Quick"))
        for _ in 0..<400 {
            if await outcome.cancelled != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let cancelled = await outcome.cancelled
        XCTAssertEqual(cancelled, false)
    }

    /// Remembering is bounded: cancels for requests that already finished pile up otherwise.
    func testRememberedCancelsAreBounded() async {
        let dispatcher = self.dispatcher()
        for id in 0..<1000 { await dispatcher.cancel(id: UInt64(id)) }
        let pending = await dispatcher.pendingEarlyCancelCount
        XCTAssertLessThanOrEqual(pending, 256)
    }

    // MARK: - frame length cap

    func testTheFrameLengthLimitAcceptsRealRequestsAndRefusesAbsurdOnes() {
        XCTAssertTrue(frameLengthIsAcceptable(0))
        XCTAssertTrue(frameLengthIsAcceptable(4 << 20))
        XCTAssertTrue(frameLengthIsAcceptable(maxFrameBytes))
        XCTAssertFalse(frameLengthIsAcceptable(maxFrameBytes + 1))
        XCTAssertFalse(frameLengthIsAcceptable(Int(UInt32.max)), "a 4 GB length prefix must not be honoured")
        XCTAssertFalse(frameLengthIsAcceptable(-1))
    }

    // MARK: - order

    private func orderingSession(frames: Int, in scratch: String) async throws -> Session {
        try await Session.openSequence(sessionID: "s1", scratchSessionDir: "\(scratch)/s1",
                                       sequenceDir: try makeSequence(in: scratch, frames: frames),
                                       protoConfig: Star_V1_Config())
    }

    private func payload(_ message: some SwiftProtobuf.Message) throws -> Data { try message.serializedData() }

    private func ref(_ session: Session) throws -> Data {
        var ref = Star_V1_SessionRef()
        ref.sessionID = session.sessionID
        return try payload(ref)
    }

    /// One task per callback let a later state overtake an earlier one (8,247 of 100,000 in the audit's sample).
    func testFrameStatesArriveInTheOrderTheyWereReported() async throws {
        let scratch = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let session = try await orderingSession(frames: 2, in: scratch)
        await session.drainEvents()

        let (stream, continuation) = AsyncStream<Star_V1_ProgressEvent>.makeStream()
        _ = await session.addProgressSubscriber(continuation)
        let callbacks = session.makeCallbacks()
        let frames = await session.frames
        let sent: [FrameProcessingState] = (0..<10_000).map { $0 % 2 == 0 ? .starKeypoints : .complete }
        for state in sent { callbacks.frameStateChangeCallback?(frames[0], state) }
        await session.drainEvents()
        continuation.finish()

        var received: [Star_V1_FrameProcessingState] = []
        for await event in stream {
            if case .frameState(let state) = event.kind, state.frameIndex == 0 { received.append(state.state) }
        }
        XCTAssertEqual(received, sent.map { Mapping.frameProcessingState($0) })
        await session.close()
    }

    /// A run's end says where every frame is again, before the event that ends it.
    func testTheEndOfARunResendsEveryFrameState() async throws {
        let scratch = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let session = try await orderingSession(frames: 3, in: scratch)
        await session.drainEvents()

        let (stream, continuation) = AsyncStream<Star_V1_ProgressEvent>.makeStream()
        _ = await session.addProgressSubscriber(continuation)
        await session.cancelProcessing()
        continuation.finish()

        var resent: [Int32] = []
        var ended = false
        for await event in stream {
            switch event.kind {
            case .frameState(let state): XCTAssertFalse(ended); resent.append(state.frameIndex)
            case .sequenceState(let state): XCTAssertEqual(state.state, "cancelled"); ended = true
            default: break
            }
        }
        XCTAssertEqual(resent, [0, 1, 2])
        XCTAssertTrue(ended)
        await session.close()
    }

    /// Requests are taken as the daemon takes them: the reader hands envelopes on without waiting for any.
    func testOfManyQuickConfigUpdatesTheLastWins() async throws {
        let scratch = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let sessions = SessionManager(scratchRoot: scratch)
        let session = try await orderingSession(frames: 2, in: scratch)
        await sessions.add(session: session)
        let dispatcher = Dispatcher(transport: transport(), sessions: sessions)
        await dispatcher.registerAll()

        var frames: [Data] = try (1...1000).map { n -> Data in
            var update = Star_V1_UpdateConfigRequest()
            update.sessionID = session.sessionID
            update.config = Mapping.protoConfig(Config())
            update.config.numberOfFramesToProcessConcurrently = Int32(n)
            return try envelope(id: UInt64(n), method: "Sequence.UpdateConfig", payload: payload(update)).serializedData()
        }.reversed()
        let (envelopes, received) = AsyncStream<Star_V1_Envelope>.makeStream()
        let dispatching = dispatcher.consume(envelopes)
        _ = readLoop(next: { frames.popLast() }) { received.yield($0) }
        received.finish()
        await dispatching.value
        await dispatcher.drainTurns()

        let config = await session.config()
        XCTAssertEqual(config.numberOfFramesToProcessConcurrently, 1000)
        let onDisk = try Config.read(fromJsonFilename: session.configJsonPath)
        XCTAssertEqual(onDisk.numberOfFramesToProcessConcurrently, 1000)
        await session.close()
    }

    /// Stop does not wait in line, and the start that was waiting when it arrived begins nothing.
    func testStopIsAnsweredWhileALongCommandAndQueuedChangesArePending() async throws {
        let scratch = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let sessions = SessionManager(scratchRoot: scratch)
        let session = try await orderingSession(frames: 2, in: scratch)
        await sessions.add(session: session)
        let dispatcher = Dispatcher(transport: transport(), sessions: sessions)
        let calls = Calls()
        let (hold, release) = AsyncStream<Void>.makeStream()

        await dispatcher.register(method: "Frame.FindOutliers") { id, payload, _ in
            await calls.record("long began", id, payload)
            for await _ in hold {}
        }
        await dispatcher.register(method: "Sequence.UpdateConfig") { id, payload, _ in
            await calls.record("change", id, payload)
        }
        await dispatcher.register(method: "Processing.Start") { id, payload, transport in
            await ProcessingHandlers.start(id: id, payload: payload, transport: transport, sessions: sessions)
            await calls.record("start", id, payload)
        }
        await dispatcher.register(method: "Processing.Cancel") { id, payload, transport in
            await ProcessingHandlers.cancel(id: id, payload: payload, transport: transport, sessions: sessions)
            await calls.record("stop", id, payload)
        }

        var start = Star_V1_StartProcessingRequest()
        start.sessionID = session.sessionID
        start.endIndex = -1
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Frame.FindOutliers", payload: try ref(session)))
        await dispatcher.dispatch(envelope: envelope(id: 2, method: "Sequence.UpdateConfig", payload: try ref(session)))
        await dispatcher.dispatch(envelope: envelope(id: 3, method: "Processing.Start", payload: try payload(start)))
        await dispatcher.dispatch(envelope: envelope(id: 4, method: "Processing.Cancel", payload: try ref(session)))

        try await waitForCalls(calls, toReach: 2)
        var methods = await calls.methods
        XCTAssertEqual(methods.sorted(), ["long began", "stop"])
        let afterStop = await session.runNumber

        release.finish()
        try await waitForCalls(calls, toReach: 4)
        methods = await calls.methods
        XCTAssertEqual(Array(methods.suffix(2)), ["change", "start"])
        let afterStart = await session.runNumber
        XCTAssertEqual(afterStart, afterStop, "a start that the stop covered still ran")
        await session.close()
    }

    /// A change still running holds `Daemon.Shutdown` back; the client may kill the daemon meanwhile.
    func testAShutdownIsRecordedBeforeItWaitsForQueuedChanges() async throws {
        let calls = Calls()
        let dispatcher = Dispatcher(transport: transport(), sessions: sessions(),
                                    recordStop: { await calls.record("recorded", 0, Data()) })
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        await dispatcher.register(method: "Sequence.UpdateConfig") { id, payload, _ in
            await calls.record("change", id, payload)
            for await _ in release { break }
        }
        await dispatcher.register(method: "Daemon.Shutdown") { id, payload, _ in
            await calls.record("Daemon.Shutdown", id, payload)
        }

        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Sequence.UpdateConfig"))
        try await waitForCalls(calls, toReach: 1)
        await dispatcher.dispatch(envelope: envelope(id: 2, method: "Daemon.Shutdown"))
        try await waitForCalls(calls, toReach: 2)
        let held = await calls.methods
        XCTAssertEqual(held, ["change", "recorded"])

        releaseContinuation.yield()
        try await waitForCalls(calls, toReach: 3)
        let done = await calls.methods
        XCTAssertEqual(done, ["change", "recorded", "Daemon.Shutdown"])
    }

    /// A handler that has made its change and gives up its turn lets the next one in while it goes on.
    func testAReleasedTurnLetsTheNextChangeRun() async throws {
        let dispatcher = self.dispatcher()
        let calls = Calls()
        let (hold, release) = AsyncStream<Void>.makeStream()

        await dispatcher.register(method: "Outlier.SetDecisions") { id, payload, _ in
            RequestTurn.current?.release()
            for await _ in hold {}
            await calls.record("rendered", id, payload)
        }
        await dispatcher.register(method: "Outlier.SetAll") { id, payload, _ in
            await calls.record("next", id, payload)
        }
        await dispatcher.dispatch(envelope: envelope(id: 1, method: "Outlier.SetDecisions"))
        await dispatcher.dispatch(envelope: envelope(id: 2, method: "Outlier.SetAll"))

        try await waitForCalls(calls, toReach: 1)
        let methods = await calls.methods
        XCTAssertEqual(methods, ["next"])
        release.finish()
        try await waitForCalls(calls, toReach: 2)
    }
}
