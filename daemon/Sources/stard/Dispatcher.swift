import Foundation
import StarDaemonMessages
import SwiftProtobuf
import logging

// A handler is a closure that runs in its own Task and receives the raw request payload.
// It sends responses/items via the transport and returns when complete.
typealias Handler = @Sendable (UInt64, Data, StdioTransport) async -> Void

/// One queued request's place in line.  Requests that change the same thing run one after another, in the order they arrived: each waits
/// for the gate of the one before it, which opens when that one's handler releases its turn (at the latest when it returns).  A handler
/// releases early once its change is made and only long work that others need not wait for is left.
final class RequestTurn: @unchecked Sendable {
    @TaskLocal static var current: RequestTurn?

    /// Whether a Stop has arrived since the current request did: it must start no run.
    static var isStopped: Bool { current?.stopped ?? false }

    let gate: Task<Void, Never>
    private let open: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private var stopRequested = false

    init() {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        open = continuation
        gate = Task.detached { for await _ in stream {} }
    }

    /// Safe to call more than once.
    func release() { open.finish() }

    var stopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopRequested
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopRequested = true
    }
}

/// Which line a method waits in.  Methods not named here (reads, streams, opens, exports and above all `Processing.Cancel`) never wait.
enum RequestLane: Hashable {
    /// Changes to one session.
    case changes
    /// Pause and resume of one session, which must not wait behind a long change.
    case pause
    /// Changes to settings of the whole daemon.
    case process

    init?(method: String) {
        switch method {
        case "Sequence.UpdateConfig",
             "Frame.SetCleanMethod", "Frame.SetNeighborOverride", "Frame.FindOutliers",
             "Outlier.SetDecisions", "Outlier.ApplyDecisionTree", "Outlier.ApplyDecisionTreeAllFrames", "Outlier.SetDecisionsInArea",
             "Outlier.SetDecisionsOverlapping", "Outlier.SetAll", "Outlier.ApplyAreaTool", "Outlier.SetLine", "Outlier.RenderFrame",
             "Horizon.SetReference", "Horizon.ClearReference", "Horizon.ReferenceUpdated", "Horizon.DeferRefinement",
             "Horizon.RunRefinement", "Horizon.Reprocess", "Horizon.SetTunedParameters",
             "Processing.Start", "Processing.Restart", "Processing.ReprocessFrames",
             "Session.Close", "Cleanup.Run":
            self = .changes
        case "Processing.Pause", "Processing.Resume":
            self = .pause
        case "Blob.SetCustomSteps", "Debug.SetHoughLineFinderArgs", "Daemon.SetLogLevel":
            self = .process
        default:
            return nil
        }
    }
}

// Dispatcher routes method strings to registered handlers and tracks active Tasks by id
// for cancellation support (§5.4).
actor Dispatcher {
    private var handlers: [String: Handler] = [:]
    private var activeTasks: [UInt64: Task<Void, Never>] = [:]

    private struct Line: Hashable {
        let session: String
        let lane: RequestLane
    }
    /// The last turn taken in each line.
    private var tails: [Line: RequestTurn] = [:]
    /// The turns whose handlers have not returned, with their session.
    private var unfinished: [ObjectIdentifier: (session: String, turn: RequestTurn)] = [:]
    /// The all-frames classifications whose handlers have not returned, by turn.  Closing their session cancels them:
    /// `Session.Close` waits in the same line, and would otherwise wait for every remaining frame.
    private var sweeps: [ObjectIdentifier: (session: String, task: Task<Void, Never>)] = [:]

    /// Cancels that arrived before their request. A cancel that reaches the dispatcher first with nothing registered under its
    /// id it used to do nothing, and the request then ran to completion. Remembered here and
    /// applied when the request shows up. Bounded: a cancel for a request that already finished
    /// also lands here, and ids are never reused, so the oldest are simply forgotten.
    private var earlyCancels: [UInt64] = []
    private static let earlyCancelLimit = 256
    private let transport: StdioTransport
    private let sessions: SessionManager
    private let recordStop: @Sendable () async -> Void

    init(transport: StdioTransport, sessions: SessionManager,
         recordStop: @escaping @Sendable () async -> Void = { await DeliberateStop.record() }) {
        self.transport = transport
        self.sessions = sessions
        self.recordStop = recordStop
    }

    func register(method: String, handler: @escaping Handler) {
        handlers[method] = handler
    }

    // Dispatch an incoming REQUEST envelope.
    func dispatch(envelope: Star_V1_Envelope) {
        let id = envelope.id
        let method = envelope.method
        let payload = envelope.payload

        guard let handler = handlers[method] else {
            Task { [transport] in
                await transport.sendError(id: id, message: "unknown method: \(method)", code: 404)
            }
            return
        }

        // Every session request has its session_id in field 1, which is all SessionRef reads.
        let sessionID = (try? Star_V1_SessionRef(serializedBytes: payload))?.sessionID ?? ""

        // A Stop reaches the requests that came before it: what they have not started yet, they do not start.
        if method == "Processing.Cancel" {
            for entry in unfinished.values where entry.session == sessionID { entry.turn.stop() }
        }

        if method == "Session.Close" || method == "Daemon.Shutdown" {
            for entry in sweeps.values where method == "Daemon.Shutdown" || entry.session == sessionID { entry.task.cancel() }
        }

        var previous: [Task<Void, Never>] = []
        var turn: RequestTurn?
        var first: (@Sendable () async -> Void)?
        if let lane = RequestLane(method: method) {
            let line = Line(session: lane == .process ? "" : sessionID, lane: lane)
            if let tail = tails[line] { previous = [tail.gate] }
            let mine = RequestTurn()
            tails[line] = mine
            unfinished[ObjectIdentifier(mine)] = (line.session, mine)
            turn = mine
        } else if method == "Daemon.Shutdown" {
            previous = stopAndCollectGates()
            // Shutdown waits for the changes queued before it, which the client may not: record it as deliberate before that wait.
            first = recordStop
        }

        // A cancelled request keeps its place: waiting for the gate does not notice cancellation.
        let t = Task { [transport, previous, turn, first] in
            await first?()
            for gate in previous { await gate.value }
            await RequestTurn.$current.withValue(turn) { await handler(id, payload, transport) }
            if let turn {
                turn.release()
                self.turnFinished(turn)
            }
        }
        activeTasks[id] = t
        // recorded before the task can finish: its `turnFinished` waits for this actor
        if method == "Outlier.ApplyDecisionTreeAllFrames", let turn {
            sweeps[ObjectIdentifier(turn)] = (sessionID, t)
        }
        if let early = earlyCancels.firstIndex(of: id) {
            earlyCancels.remove(at: early)
            t.cancel()
            activeTasks.removeValue(forKey: id)
        }
    }

    private func turnFinished(_ turn: RequestTurn) {
        unfinished.removeValue(forKey: ObjectIdentifier(turn))
        sweeps.removeValue(forKey: ObjectIdentifier(turn))
        for (line, tail) in tails where tail === turn { tails.removeValue(forKey: line) }
    }

    private func stopAndCollectGates() -> [Task<Void, Never>] {
        for entry in unfinished.values { entry.turn.stop() }
        return tails.values.map(\.gate)
    }

    /// The client is gone: let the changes already asked for be made, starting no run, before the sessions close.
    func drainTurns() async {
        for gate in stopAndCollectGates() { await gate.value }
    }

    /// One consumer for everything the reader hands over, so requests and cancels are taken in the order they arrived.
    nonisolated func consume(_ envelopes: AsyncStream<Star_V1_Envelope>) -> Task<Void, Never> {
        Task.detached {
            for await envelope in envelopes {
                switch envelope.kind {
                case .request: await self.dispatch(envelope: envelope)
                case .cancel:  await self.cancel(id: envelope.id)
                default:       Log.w("stard: unexpected envelope kind from client — ignoring")
                }
            }
        }
    }

    // Cancel the Task servicing the given request id.
    func cancel(id: UInt64) {
        if let task = activeTasks[id] {
            task.cancel()
            activeTasks.removeValue(forKey: id)
        } else {
            // not registered (yet): remember it for when the request arrives
            earlyCancels.append(id)
            if earlyCancels.count > Self.earlyCancelLimit {
                earlyCancels.removeFirst(earlyCancels.count - Self.earlyCancelLimit)
            }
        }
    }

    /// For tests: how many cancels are waiting for a request that has not arrived.
    var pendingEarlyCancelCount: Int { earlyCancels.count }

    // Remove completed task from registry (called by handlers on completion).
    func taskCompleted(id: UInt64) {
        activeTasks.removeValue(forKey: id)
    }
}

// MARK: - Registration helper

extension Dispatcher {
    // Register all method handlers.
    func registerAll() async {
        let t = self
        let s = sessions

        let scratchRoot = s.scratchRoot

        // Daemon
        register(method: "Daemon.Hello")    { id, payload, transport in await DaemonHandlers.hello(id: id, payload: payload, transport: transport, scratchRoot: scratchRoot); await t.taskCompleted(id: id) }
        register(method: "Daemon.SetLogLevel") { id, payload, transport in await DaemonHandlers.setLogLevel(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Daemon.Shutdown") { id, payload, transport in await DaemonHandlers.shutdown(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Blob processing (the developer window)
        register(method: "Blob.GetSteps")       { id, payload, transport in await BlobHandlers.getSteps(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Blob.SetCustomSteps") { id, payload, transport in await BlobHandlers.setCustomSteps(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }

        // Session
        register(method: "Session.ProbeVideo")   { id, payload, transport in await SessionHandlers.probeVideo(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Session.GetFreeSpace")   { id, payload, transport in await SessionHandlers.freeSpace(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Session.OpenSequence") { id, payload, transport in await SessionHandlers.openSequence(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.OpenConfig")   { id, payload, transport in await SessionHandlers.openConfig(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.InspectConfig") { id, payload, transport in await CleanupHandlers.inspectConfig(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Session.DownloadVideo") { id, payload, transport in await SessionHandlers.downloadVideo(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Session.OpenVideo")    { id, payload, transport in await SessionHandlers.openVideo(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.OpenSequenceStream") { id, payload, transport in await SessionHandlers.openSequenceStream(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.OpenConfigStream")   { id, payload, transport in await SessionHandlers.openConfigStream(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.Close")        { id, payload, transport in await SessionHandlers.close(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Session.List")         { id, payload, transport in await SessionHandlers.list(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Cleanup after a render
        register(method: "Cleanup.Estimate") { id, payload, transport in await CleanupHandlers.estimate(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Cleanup.Run")      { id, payload, transport in await CleanupHandlers.run(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Sequence
        register(method: "Sequence.GetConfig")    { id, payload, transport in await SequenceHandlers.getConfig(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Sequence.UpdateConfig") { id, payload, transport in await SequenceHandlers.updateConfig(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Sequence.GetProgressSurvey") { id, payload, transport in await SequenceHandlers.getProgressSurvey(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Sequence.GetKeypointAdvice") { id, payload, transport in await SequenceHandlers.getKeypointAdvice(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Sequence.PreviewConfigChange") { id, payload, transport in await SequenceHandlers.previewConfigChange(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Frame
        register(method: "Frame.Get")                 { id, payload, transport in await FrameHandlers.get(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.GetPreview")          { id, payload, transport in await FrameHandlers.getPreview(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.Prioritize")          { id, payload, transport in await FrameHandlers.prioritize(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.GetEta")              { id, payload, transport in await FrameHandlers.eta(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.GetOutlierLabelImage"){ id, payload, transport in await FrameHandlers.getOutlierLabelImage(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.GetOutlierTrashImage"){ id, payload, transport in await FrameHandlers.getOutlierTrashImage(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.SetNeighborOverride") { id, payload, transport in await FrameHandlers.setNeighborOverride(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.SetCleanMethod")      { id, payload, transport in await FrameHandlers.setCleanMethod(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Frame.FindOutliers")      { id, payload, transport in await FrameHandlers.findOutliers(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Outlier
        register(method: "Outlier.List")         { id, payload, transport in await OutlierHandlers.list(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.ListTrash")    { id, payload, transport in await OutlierHandlers.listTrash(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.SetDecisions") { id, payload, transport in await OutlierHandlers.setDecisions(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.RenderFrame")  { id, payload, transport in await OutlierHandlers.renderFrame(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.ApplyDecisionTree")          { id, payload, transport in await OutlierHandlers.applyDecisionTree(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.ApplyDecisionTreeAllFrames") { id, payload, transport in await OutlierHandlers.applyDecisionTreeAllFrames(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.SetDecisionsInArea")         { id, payload, transport in await OutlierHandlers.setDecisionsInArea(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.SetDecisionsOverlapping")    { id, payload, transport in await OutlierHandlers.setDecisionsOverlapping(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.SetAll")                     { id, payload, transport in await OutlierHandlers.setAll(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.ApplyAreaTool")              { id, payload, transport in await OutlierHandlers.applyAreaTool(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.GetFeatures")                { id, payload, transport in await OutlierHandlers.getFeatures(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.GetLineCandidates")          { id, payload, transport in await LineHandlers.getCandidates(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Outlier.SetLine")                    { id, payload, transport in await LineHandlers.setLine(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Debug.GetHoughLineFinderArgs")       { id, payload, transport in await LineHandlers.getArgs(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Debug.SetHoughLineFinderArgs")       { id, payload, transport in await LineHandlers.setArg(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }

        // Processing
        register(method: "Processing.Start")          { id, payload, transport in await ProcessingHandlers.start(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.StreamProgress") { id, payload, transport in await ProcessingHandlers.streamProgress(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.Restart")        { id, payload, transport in await ProcessingHandlers.restart(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.Cancel")         { id, payload, transport in await ProcessingHandlers.cancel(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.Pause")          { id, payload, transport in await ProcessingHandlers.pause(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.Resume")         { id, payload, transport in await ProcessingHandlers.resume(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Processing.ReprocessFrames"){ id, payload, transport in await ProcessingHandlers.reprocessFrames(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Export
        register(method: "Export.RenderSequence")       { id, payload, transport in await ExportHandlers.renderSequence(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Export.Video")                { id, payload, transport in await ExportHandlers.video(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Export.GetVideoCapabilities") { id, payload, transport in await ExportHandlers.getVideoCapabilities(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Export.GetDefaultVideoPath") { id, payload, transport in await ExportHandlers.getDefaultVideoPath(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Alignment
        register(method: "Alignment.Get")         { id, payload, transport in await AlignmentHandlers.get(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Alignment.GetSequence") { id, payload, transport in await AlignmentHandlers.getSequence(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Horizon
        register(method: "Horizon.SetReference")   { id, payload, transport in await HorizonHandlers.setReference(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetReference")   { id, payload, transport in await HorizonHandlers.getReference(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.ClearReference") { id, payload, transport in await HorizonHandlers.clearReference(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.ReferenceUpdated") { id, payload, transport in await HorizonHandlers.referenceUpdated(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetTunedParameters") { id, payload, transport in await HorizonHandlers.getTunedParameters(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.SetTunedParameters") { id, payload, transport in await HorizonHandlers.setTunedParameters(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetAutomatic")   { id, payload, transport in await HorizonHandlers.getAutomatic(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetRefinementStatus") { id, payload, transport in await HorizonHandlers.refinementStatus(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.DeferRefinement") { id, payload, transport in await HorizonHandlers.deferRefinement(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.RunRefinement")   { id, payload, transport in await HorizonHandlers.runRefinement(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.Reprocess")      { id, payload, transport in await HorizonHandlers.reprocess(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetOverlay")     { id, payload, transport in await HorizonHandlers.getOverlay(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.ComputeInBand")  { id, payload, transport in await HorizonHandlers.computeInBand(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.GetBest")        { id, payload, transport in await HorizonHandlers.getBest(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }

        // Horizon submissions
        register(method: "Horizon.EstimateSubmission") { id, payload, transport in await HorizonHandlers.estimateSubmission(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.StartSubmission")    { id, payload, transport in await HorizonHandlers.startSubmission(id: id, payload: payload, transport: transport, sessions: s); await t.taskCompleted(id: id) }
        register(method: "Horizon.SubmissionProgress") { id, payload, transport in await HorizonHandlers.submissionProgress(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Horizon.CancelSubmission")   { id, payload, transport in await HorizonHandlers.cancelSubmission(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }

        // In-app help
        register(method: "Help.GetSystemReport") { id, payload, transport in await HelpHandlers.getSystemReport(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Help.Submit")          { id, payload, transport in await HelpHandlers.submit(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
        register(method: "Help.ListLogs")        { id, payload, transport in await HelpHandlers.listLogs(id: id, payload: payload, transport: transport); await t.taskCompleted(id: id) }
    }
}
