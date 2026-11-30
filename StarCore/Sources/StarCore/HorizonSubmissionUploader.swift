import Foundation
import logging
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
#if os(Windows)
import WinSDK
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// Sends packaged horizon submissions (`HorizonSubmissionBuilder`) to the relay, in the
// background, one at a time, and picks them up again after a relaunch.
//
//   <root>/staging/<upload id>/       the packaged submission; deleted once sent or cancelled
//   <root>/queue/<upload id>.json     where its upload stands
//   <root>/queue/<upload id>.lock     held by the process working on it
//   <root>/queue/<upload id>.cancel   asks that process to cancel it
//
// The gui and the daemon share `<root>`, so only the holder of an upload's lock sends it or
// changes its record.

public enum HorizonUploadState: String, Codable, Sendable, CaseIterable {
    case queued
    case uploading
    /// Everything is sent; the relay is opening the review.
    case completing
    /// The relay's limits say not yet.
    case waiting
    case complete
    case failed
    /// Cancelled here, with the relay still to be told.
    case cancelling
    case cancelled

    public var isTerminal: Bool { self == .complete || self == .failed || self == .cancelled }
}

public struct HorizonUploadSnapshot: Sendable, Equatable {
    /// The id of the packaged submission (`HorizonSubmission.id`).
    public let uploadID: String
    public let state: HorizonUploadState
    public let bytesSent: Int
    public let bytesTotal: Int
    /// The id the relay gave it, which names it in the corpus.
    public let submissionID: String?
    /// The review issue, once complete.
    public let issueURL: String?
    /// The relay's error code, `network`, or `local_file`.
    public let errorCode: String?
    public let errorMessage: String?
    /// A failure that the next `resumePending` tries again.
    public let retryable: Bool
}

public enum HorizonUploadError: Error, Equatable, Sendable {
    case relayNotConfigured
    /// The submission does not say whether its mask is exact or approximate.
    case missingPrecision
    /// Not a folder of this uploader's `stagingDirectory`.
    case notStaged
    case unreadable(String)
    case unknownUpload(String)
}

/// How patient the uploader is.  Times are in seconds.
public struct HorizonUploadPolicy: Sendable {
    /// Failures in a row, with no part getting through, before an upload gives up for now.
    public var maxAttempts = 8
    public var firstDelay: TimeInterval = 2
    public var maxDelay: TimeInterval = 120
    public var completingPoll: TimeInterval = 15
    public var completingLimit: TimeInterval = 300
    /// The wait after the relay says a limit is reached.
    public var limitDelay: TimeInterval = 900
    /// How often to look for what another process did.
    public var pollDelay: TimeInterval = 5
    /// How often an expired submission is started again.
    public var maxRestarts = 2
    public var deleteAttempts = 3
    public var progressInterval: TimeInterval = 0.25

    public init() {}

    func backoff(_ failures: Int) -> TimeInterval {
        min(maxDelay, firstDelay * pow(2, Double(max(0, failures - 1))))
    }
}

public actor HorizonSubmissionUploader {

    public static let shared = HorizonSubmissionUploader()

    /// Replaces the folder the queue lives in, for tests.
    public static let directoryEnvironmentKey = "STAR_HORIZON_UPLOAD_DIR"
    static let keepFinished: TimeInterval = 30 * 24 * 3600
    static let orphanedStagingAge: TimeInterval = 24 * 3600
    private static let thumbnail = "thumbnail.jpg"
    private static let overlay = "overlay.jpg"

    /// `<application support>/star/horizon-uploads`.
    public static func defaultDirectory(
      environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment[directoryEnvironmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first
        let base = support ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("star", isDirectory: true)
                   .appendingPathComponent("horizon-uploads", isDirectory: true)
    }

    private struct Entry: Codable, Sendable {
        /// The name the relay knows the file by.
        let path: String
        /// Its name in the staging folder.
        let source: String
        let size: Int
        let sha256: String
    }

    private struct Record: Codable, Sendable {
        let uploadID: String
        let created: Date
        var finished: Date?
        var state: HorizonUploadState
        let files: [Entry]
        var relayID: String?
        /// Bytes the relay is known to hold.
        var bytesSent = 0
        var issueURL: String?
        var errorCode: String?
        var errorMessage: String?
        /// A failure that `resumePending` tries again.
        var retryable = false
        var restarts = 0

        var resumable: Bool { !state.isTerminal || (state == .failed && retryable) }
    }

    private struct Failure: Error {
        let code: String
        let message: String?
        let retryable: Bool
    }

    /// Another upload holds the relay's one slot: let it go first.
    private struct GiveWay: Error {}

    private struct Subscriber {
        /// nil: every upload.
        let uploadID: String?
        let continuation: AsyncStream<HorizonUploadSnapshot>.Continuation
    }

    /// The folder holding `staging/` and `queue/`.
    public nonisolated let root: URL
    private let client: HorizonRelayClient?
    private let policy: HorizonUploadPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// What this process last saw of each upload.
    private var records: [String: Record] = [:]
    /// Bytes gone of the part being sent.
    private var inFlight: [String: Int] = [:]
    private var pending: Set<String> = []
    private var current: (id: String, task: Task<Void, Never>)?
    private var cancels: [String: Task<Void, Never>] = [:]
    /// Uploads whose locks this process holds.
    private var held: Set<String> = []
    /// Unfinished uploads that nothing here is going to move.
    private var idle: Set<String> = []
    private var subscribers: [UUID: Subscriber] = [:]

    public init(directory: URL? = nil,
                relayURL: URL? = HorizonRelay.baseURL(),
                session: URLSession = URLSession(configuration: .ephemeral),
                policy: HorizonUploadPolicy = HorizonUploadPolicy(),
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                })
    {
        self.root = directory ?? Self.defaultDirectory()
        self.client = relayURL.map { HorizonRelayClient(baseURL: $0, session: session) }
        self.policy = policy
        self.sleep = sleep
    }

    /// Where `HorizonSubmissionBuilder.write` must put what is to be uploaded.
    public nonisolated var stagingDirectory: URL {
        root.appendingPathComponent("staging", isDirectory: true)
    }

    /// False when there is no relay to send to.
    public nonisolated var isConfigured: Bool { client != nil }

    private nonisolated var queueDirectory: URL {
        root.appendingPathComponent("queue", isDirectory: true)
    }

    private nonisolated func recordURL(_ id: String) -> URL {
        queueDirectory.appendingPathComponent("\(id).json")
    }

    private nonisolated func lockURL(_ id: String) -> URL {
        queueDirectory.appendingPathComponent("\(id).lock")
    }

    private nonisolated func markerURL(_ id: String) -> URL {
        queueDirectory.appendingPathComponent("\(id).cancel")
    }

    private nonisolated func staging(_ id: String) -> URL {
        stagingDirectory.appendingPathComponent(id, isDirectory: true)
    }

    // MARK: - API

    /// Queue a packaged submission and start sending it.
    @discardableResult
    public func enqueue(_ submission: HorizonSubmission) async throws -> HorizonUploadSnapshot {
        guard client != nil else { throw HorizonUploadError.relayNotConfigured }
        let id = submission.id
        guard UUID(uuidString: id) != nil,
              submission.directory.resolvingSymlinksInPath().path
                == staging(id).resolvingSymlinksInPath().path
        else { throw HorizonUploadError.notStaged }
        if refresh(id) == nil {
            let files = try await Self.manifest(of: staging(id))
            // another caller may have got here during that
            if refresh(id) == nil {
                try FileManager.default.createDirectory(at: queueDirectory,
                                                        withIntermediateDirectories: true)
                let record = Record(uploadID: id, created: Date(), state: .queued, files: files)
                try write(record)
                records[id] = record
            }
        }
        if let record = refresh(id), record.resumable, cancels[id] == nil, current?.id != id {
            idle.remove(id)
            pending.insert(id)
        }
        publish(id)
        pump()
        guard let snapshot = snapshot(id) else { throw HorizonUploadError.unknownUpload(id) }
        return snapshot
    }

    /// Carry on with whatever is unfinished, an earlier launch's uploads included, and tidy
    /// away old ones.  Returns without waiting for any of it.
    public func resumePending() {
        purge()
        for id in queuedIDs() where current?.id != id && cancels[id] == nil {
            guard let record = refresh(id) else { continue }
            if record.state == .complete {
                try? FileManager.default.removeItem(at: staging(id))
            } else if record.state == .cancelling {
                if client != nil { _ = startCancel(id) }
            } else if record.resumable {
                if client == nil {
                    idle.insert(id)
                } else {
                    idle.remove(id)
                    pending.insert(id)
                    publish(id)
                }
            }
        }
        pump()
    }

    /// Stop an upload, delete its staging folder and tell the relay.  The result is
    /// `cancelling` when the relay could not be told yet (`resumePending` tries again), and
    /// `complete` when the upload had already finished.
    @discardableResult
    public func cancel(_ uploadID: String) async throws -> HorizonUploadSnapshot {
        if cancels[uploadID] == nil {
            guard UUID(uuidString: uploadID) != nil, let record = refresh(uploadID) else {
                throw HorizonUploadError.unknownUpload(uploadID)
            }
            if record.state == .complete || record.state == .cancelled {
                return snapshot(record)
            }
        }
        await (cancels[uploadID] ?? startCancel(uploadID)).value
        guard let snapshot = snapshot(uploadID) else {
            throw HorizonUploadError.unknownUpload(uploadID)
        }
        return snapshot
    }

    public func snapshot(_ uploadID: String) -> HorizonUploadSnapshot? {
        guard UUID(uuidString: uploadID) != nil, let record = refresh(uploadID) else { return nil }
        return snapshot(record)
    }

    /// Every upload known, oldest first.
    public func snapshots() -> [HorizonUploadSnapshot] {
        Set(queuedIDs()).union(records.keys)
          .compactMap { refresh($0) }
          .sorted { ($0.created, $0.uploadID) < ($1.created, $1.uploadID) }
          .map { snapshot($0) }
    }

    /// An upload as it is now and then each change, ending when it is finished or nothing here
    /// can move it.  nil for an unknown upload.
    public func updates(_ uploadID: String) -> AsyncStream<HorizonUploadSnapshot>? {
        guard let now = snapshot(uploadID) else { return nil }
        return subscribe(uploadID, first: [now],
                         done: now.state.isTerminal || idle.contains(uploadID))
    }

    /// The same for every upload, ending when none is active.
    public func updates() -> AsyncStream<HorizonUploadSnapshot> {
        let now = snapshots()
        return subscribe(nil, first: now, done: noneActive(now))
    }

    // MARK: - Subscribers

    private func subscribe(_ uploadID: String?, first: [HorizonUploadSnapshot],
                           done: Bool) -> AsyncStream<HorizonUploadSnapshot>
    {
        let (stream, continuation) = AsyncStream<HorizonUploadSnapshot>.makeStream()
        for snapshot in first { continuation.yield(snapshot) }
        if done {
            continuation.finish()
        } else {
            let token = UUID()
            subscribers[token] = Subscriber(uploadID: uploadID, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.unsubscribe(token) }
            }
        }
        return stream
    }

    private func unsubscribe(_ token: UUID) {
        subscribers[token] = nil
    }

    private func noneActive(_ snapshots: [HorizonUploadSnapshot]) -> Bool {
        snapshots.allSatisfy { $0.state.isTerminal || idle.contains($0.uploadID) }
    }

    private func publish(_ id: String) {
        guard !subscribers.isEmpty, let record = records[id] else { return }
        let now = snapshot(record)
        let done = now.state.isTerminal || idle.contains(id)
        for (token, subscriber) in subscribers
        where subscriber.uploadID == nil || subscriber.uploadID == id {
            subscriber.continuation.yield(now)
            let finished = subscriber.uploadID == nil
              ? done && noneActive(records.values.map { snapshot($0) })
              : done
            if finished {
                subscriber.continuation.finish()
                subscribers[token] = nil
            }
        }
    }

    private func snapshot(_ record: Record) -> HorizonUploadSnapshot {
        let total = record.files.reduce(0) { $0 + $1.size }
        return HorizonUploadSnapshot(
          uploadID: record.uploadID,
          state: record.state,
          bytesSent: min(total, record.bytesSent + (inFlight[record.uploadID] ?? 0)),
          bytesTotal: total,
          submissionID: record.relayID,
          issueURL: record.issueURL,
          errorCode: record.errorCode,
          errorMessage: record.errorMessage,
          retryable: record.state == .failed && record.retryable)
    }

    // MARK: - Records

    private func queuedIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: queueDirectory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }
          .map { String($0.dropLast(5)) }
          .filter { UUID(uuidString: $0) != nil }
    }

    private func load(_ id: String) -> Record? {
        guard let data = try? Data(contentsOf: recordURL(id)) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func write(_ record: Record) throws {
        try JSONEncoder().encode(record).write(to: recordURL(record.uploadID), options: .atomic)
    }

    private func marked(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: markerURL(id).path)
    }

    /// The upload as it stands: from memory while this process is changing it, else from disk,
    /// where another process may have.
    private func refresh(_ id: String) -> Record? {
        if held.contains(id) || cancels[id] != nil { return records[id] }
        guard var record = load(id) else {
            // gone from disk: cancelled, here or elsewhere
            if var last = records[id], !last.state.isTerminal {
                last.state = .cancelled
                records[id] = last
            }
            return records[id]
        }
        if !record.state.isTerminal, marked(id) { record.state = .cancelling }
        if pending.contains(id), record.state == .failed, record.retryable {
            record.state = .queued
            record.errorCode = nil
            record.errorMessage = nil
        }
        records[id] = record
        return record
    }

    /// Change a record whose lock is held, save it and tell the subscribers.
    private func update(_ id: String, _ change: (inout Record) -> Void) {
        guard var record = records[id] else { return }
        change(&record)
        records[id] = record
        do {
            try write(record)
        } catch {
            Log.w("could not save the state of horizon upload \(id): \(error)")
        }
        publish(id)
    }

    /// Like `update`, but never undoes a cancel.
    private func setState(_ id: String, _ state: HorizonUploadState,
                          error: HorizonRelayError? = nil)
    {
        guard let record = records[id], record.state != .cancelling,
              record.state != state || record.errorCode != error?.code
        else { return }
        update(id) {
            $0.state = state
            $0.errorCode = error?.code
            $0.errorMessage = error?.message
        }
    }

    private func forget(_ id: String) {
        for url in [staging(id), recordURL(id), markerURL(id)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Drop finished uploads after a month, and staging folders no upload ever claimed.
    private func purge() {
        let now = Date()
        for id in queuedIDs() where current?.id != id && cancels[id] == nil {
            guard let record = load(id), record.state == .complete || record.state == .failed,
                  now.timeIntervalSince(record.finished ?? record.created) > Self.keepFinished,
                  let lock = HorizonUploadLock(path: lockURL(id).path)
            else { continue }
            forget(id)
            lock.release()
            try? FileManager.default.removeItem(at: lockURL(id))
            records[id] = nil
            pending.remove(id)
        }
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: stagingDirectory.path))
          ?? []
        for name in folders where UUID(uuidString: name) != nil {
            let folder = staging(name)
            guard !FileManager.default.fileExists(atPath: recordURL(name).path),
                  let modified = try? FileManager.default
                    .attributesOfItem(atPath: folder.path)[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > Self.orphanedStagingAge
            else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Running

    /// Start the next upload, those the relay already has open first, then the oldest.
    private func pump() {
        guard client != nil, current == nil, cancels.isEmpty else { return }
        let ready = Array(pending).compactMap { id -> Record? in
            guard let record = refresh(id), record.resumable else {
                pending.remove(id)
                return nil
            }
            return record
        }
        let next = ready.min {
            ($0.relayID == nil ? 1 : 0, $0.created, $0.uploadID)
              < ($1.relayID == nil ? 1 : 0, $1.created, $1.uploadID)
        }
        guard let id = next?.uploadID else { return }
        // still in `pending` until the lock is held, so that it keeps reading as queued
        current = (id, Task { await self.run(id) })
    }

    private func run(_ id: String) async {
        var again = false
        if let lock = await acquire(id) {
            again = await work(id)
            held.remove(id)
            lock.release()
        }
        pending.remove(id)
        if again { pending.insert(id) }
        inFlight[id] = nil
        current = nil
        publish(id)
        pump()
    }

    /// The upload's lock, waiting while another process has it and passing on what that one
    /// does.  nil when there is nothing left to do here.
    private func acquire(_ id: String) async -> HorizonUploadLock? {
        while !Task.isCancelled {
            if let lock = HorizonUploadLock(path: lockURL(id).path) { return lock }
            pending.remove(id)
            let record = refresh(id)
            publish(id)
            guard let record, !record.state.isTerminal else { return nil }
            do { try await sleep(policy.pollDelay) } catch { return nil }
        }
        return nil
    }

    /// Returns true when the upload is to be queued again.
    private func work(_ id: String) async -> Bool {
        pending.remove(id)
        // a cancel that arrived while the lock was being taken does the rest
        guard !Task.isCancelled, cancels[id] == nil else { return false }
        guard var record = load(id) else {
            _ = refresh(id)
            return false
        }
        records[id] = record
        guard record.resumable else { return false }
        held.insert(id)
        if record.state == .cancelling || marked(id) {
            requestCancel(id)
            return false
        }
        if record.state == .failed {
            record.state = .queued
            record.retryable = false
            record.finished = nil
            record.errorCode = nil
            record.errorMessage = nil
            update(id) { $0 = record }
        }
        do {
            try await upload(id)
        } catch is GiveWay {
            setState(id, .queued)
            return true
        } catch let failure as Failure {
            await fail(id, failure)
        } catch is CancellationError {
            // whoever cancelled does the rest
        } catch {
            await fail(id, Failure(code: "local_file", message: "\(error)", retryable: false))
        }
        return false
    }

    private func fail(_ id: String, _ failure: Failure) async {
        guard let record = records[id], record.state != .cancelling, !Task.isCancelled else { return }
        Log.w("horizon upload \(id) failed: \(failure.code) \(failure.message ?? "")")
        // an upload that will never finish must not keep the relay's slot
        if !failure.retryable, let relayID = record.relayID, let client {
            try? await client.delete(relayID)
        }
        guard records[id]?.state != .cancelling else { return }
        update(id) {
            $0.state = .failed
            $0.finished = Date()
            $0.errorCode = failure.code
            $0.errorMessage = failure.message
            $0.retryable = failure.retryable
        }
    }

    private func checkCancel(_ id: String) throws {
        try Task.checkCancellation()
        if marked(id) {
            requestCancel(id)
            throw CancellationError()
        }
    }

    /// Cancel from inside the upload's own task, which cannot wait for it.
    private func requestCancel(_ id: String) {
        if cancels[id] == nil { _ = startCancel(id) }
    }

    private func pause(_ id: String, _ seconds: TimeInterval) async throws {
        var left = seconds
        while left > 0 {
            let step = min(left, policy.pollDelay)
            try await sleep(step)
            try checkCancel(id)
            left -= step
        }
    }

    private func progressed(_ id: String, _ bytes: Int) {
        if marked(id) {
            requestCancel(id)
        } else if current?.id == id, records[id]?.state == .uploading {
            inFlight[id] = bytes
            publish(id)
        }
    }

    private func upload(_ id: String) async throws {
        guard let client else { return }
        var failures = 0
        var completingWaited: TimeInterval = 0
        while true {
            try checkCancel(id)
            guard let record = records[id] else { return }
            do {
                let relayID: String
                if let known = record.relayID {
                    relayID = known
                } else {
                    setState(id, .uploading)
                    let submission = try await Self.read(
                      staging(id).appendingPathComponent("submission.json"))
                    try checkCancel(id)
                    let files = record.files.map {
                        HorizonRelayClient.File(path: $0.path, size: $0.size, sha256: $0.sha256)
                    }
                    // A task of its own, so that a cancel lets it finish: only its answer says
                    // what there is to delete.
                    let create = Task { try await client.create(submission: submission,
                                                                files: files) }
                    relayID = try await create.value.id
                    update(id) {
                        $0.relayID = relayID
                        $0.bytesSent = 0
                    }
                    try checkCancel(id)
                }

                let status = try await client.parts(relayID)
                if status.state == "creating" {
                    throw HorizonRelayError(status: 409, code: "retry")
                }
                if status.state == "open" {
                    try await sendMissing(id, relayID, status) { failures = 0 }
                }
                try checkCancel(id)
                setState(id, .completing)
                let done = try await client.complete(relayID)
                // Gone before anyone hears it is complete.  Nothing more is read from it: a
                // relaunch in between asks the relay, which has it all.
                try? FileManager.default.removeItem(at: staging(id))
                // Complete whatever else has been asked: it can no longer be cancelled.
                update(id) {
                    $0.state = .complete
                    $0.finished = Date()
                    $0.bytesSent = $0.files.reduce(0) { $0 + $1.size }
                    $0.issueURL = done.url
                    $0.errorCode = nil
                    $0.errorMessage = nil
                }
                return
            } catch let error as HorizonRelayError {
                inFlight[id] = nil
                try checkCancel(id)
                Log.d("horizon upload \(id): relay answered \(error.status) \(error.code)")
                switch (error.status, error.code) {
                case (429, _):
                    setState(id, .waiting, error: error)
                    var left = policy.limitDelay
                    while left > 0 {
                        // only one with nothing at the relay yet gives way, so two cannot
                        // hand the turn back and forth
                        if records[id]?.relayID == nil,
                           pending.contains(where: { $0 != id && records[$0]?.relayID != nil })
                        {
                            throw GiveWay()
                        }
                        let step = min(left, policy.pollDelay)
                        try await pause(id, step)
                        left -= step
                    }
                case (409, "completing"):
                    completingWaited += policy.completingPoll
                    guard completingWaited <= policy.completingLimit else {
                        throw Failure(code: error.code, message: error.message, retryable: true)
                    }
                    try await pause(id, policy.completingPoll)
                case (404, "not_found"), (410, "expired"):
                    // from a create this means there is no relay at that address
                    guard let now = records[id], now.relayID != nil,
                          now.restarts < policy.maxRestarts
                    else {
                        throw Failure(code: error.code, message: error.message, retryable: false)
                    }
                    update(id) {
                        $0.relayID = nil
                        $0.bytesSent = 0
                        $0.restarts += 1
                    }
                    completingWaited = 0
                case (0, _), (408, _), (500..., _), (409, "retry"), (409, "incomplete"),
                     (409, "not_open"), (409, "id_taken"):
                    failures += 1
                    guard failures < policy.maxAttempts else {
                        throw Failure(code: error.code, message: error.message, retryable: true)
                    }
                    try await pause(id, policy.backoff(failures))
                default:
                    throw Failure(code: error.code, message: error.message, retryable: false)
                }
            }
        }
    }

    /// Send, one at a time, the parts the relay does not list as received.
    private func sendMissing(_ id: String, _ relayID: String,
                             _ status: HorizonRelayClient.Parts,
                             sent: () -> Void) async throws
    {
        guard let client, let files = records[id]?.files else { return }
        let partSize = status.partSize
        guard partSize > 0, status.files.count == files.count,
              status.files.allSatisfy({ files.indices.contains($0.index)
                                          && files[$0.index].size == $0.size })
        else { throw Failure(code: "bad_response", message: nil, retryable: false) }

        func length(_ size: Int, _ part: Int) -> Int { min(partSize, size - part * partSize) }
        var missing: [(file: Int, part: Int)] = []
        var arrived = 0
        for file in status.files.sorted(by: { $0.index < $1.index }) {
            let received = Set(file.received)
            for part in 0..<((file.size + partSize - 1) / partSize) {
                if received.contains(part) {
                    arrived += length(file.size, part)
                } else {
                    missing.append((file.index, part))
                }
            }
        }
        update(id) { $0.bytesSent = arrived }
        setState(id, .uploading)

        for (file, part) in missing {
            try checkCancel(id)
            let entry = files[file]
            let data = try await Self.read(
              staging(id).appendingPathComponent(entry.source),
              offset: part * partSize, count: length(entry.size, part), of: entry.size)
            try checkCancel(id)
            try await client.putPart(relayID, file: file, part: part, data: data,
                                     interval: policy.progressInterval)
            { [weak self] bytes in await self?.progressed(id, bytes) }
            inFlight[id] = nil
            sent()
            update(id) { $0.bytesSent += data.count }
        }
    }

    // MARK: - Cancel

    private func startCancel(_ id: String) -> Task<Void, Never> {
        _ = refresh(id)
        idle.remove(id)
        pending.remove(id)
        let task = Task {
            await self.performCancel(id)
            self.cancels[id] = nil
            self.publish(id)
            self.pump()
        }
        cancels[id] = task
        return task
    }

    private func performCancel(_ id: String) async {
        if let running = current, running.id == id {
            // marked first, so that nothing the upload still does undoes it
            if held.contains(id), records[id]?.state.isTerminal == false {
                update(id) { $0.state = .cancelling }
            }
            running.task.cancel()
            await running.task.value
        }
        guard let lock = HorizonUploadLock(path: lockURL(id).path) else {
            // another process is sending it: ask that one to stop
            if !FileManager.default.createFile(atPath: markerURL(id).path, contents: Data()) {
                Log.w("could not ask for horizon upload \(id) to be cancelled")
            }
            records[id]?.state = .cancelling
            idle.insert(id)
            return
        }
        held.insert(id)
        var removed = false
        defer {
            held.remove(id)
            lock.release()
            if removed { try? FileManager.default.removeItem(at: lockURL(id)) }
        }
        guard let record = load(id) else {
            records[id]?.state = .cancelled
            try? FileManager.default.removeItem(at: markerURL(id))
            return
        }
        records[id] = record
        if record.state == .complete {
            try? FileManager.default.removeItem(at: markerURL(id))
            return
        }
        update(id) {
            $0.state = .cancelling
            $0.errorCode = nil
            $0.errorMessage = nil
        }
        try? FileManager.default.removeItem(at: staging(id))

        if let relayID = record.relayID, let client {
            var attempt = 0
            deleting: while true {
                attempt += 1
                do {
                    try await client.delete(relayID)
                    break
                } catch {
                    let error = error as? HorizonRelayError ?? .network("\(error)")
                    switch (error.status, error.code) {
                    case (409, "complete"):
                        if let done = try? await client.complete(relayID) {
                            update(id) {
                                $0.state = .complete
                                $0.finished = Date()
                                $0.issueURL = done.url
                            }
                            try? FileManager.default.removeItem(at: markerURL(id))
                            return
                        }
                    case (0, _), (408, _), (500..., _), (409, _), (429, _):
                        break
                    default:
                        // gone already, or nothing more can be done about it
                        break deleting
                    }
                    if attempt >= policy.deleteAttempts {
                        update(id) {
                            $0.errorCode = error.code
                            $0.errorMessage = error.message
                        }
                        idle.insert(id)
                        return
                    }
                    try? await sleep(policy.backoff(attempt))
                }
            }
        }
        forget(id)
        removed = true
        records[id]?.state = .cancelled
    }

    // MARK: - Files

    /// What is to be sent of a packaged submission, with sizes and hashes.
    private static func manifest(of directory: URL) async throws -> [Entry] {
        let data = try await read(directory.appendingPathComponent("submission.json"))
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HorizonUploadError.unreadable("submission.json")
        }
        guard let precision = json["precision"] as? String,
              HorizonSubmissionPrecision(rawValue: precision) != nil
        else { throw HorizonUploadError.missingPrecision }

        func referenced(_ key: String) -> [String] {
            (json[key] as? [[String: Any]] ?? []).compactMap { $0["file"] as? String }
        }
        // every reduced copy goes, named by the submission or not
        let reducedPath = directory.appendingPathComponent("frames-reduced").path
        let reduced = ((try? FileManager.default.contentsOfDirectory(atPath: reducedPath)) ?? [])
          .filter { !$0.hasPrefix(".") }
          .sorted()
          .map { "frames-reduced/\($0)" }

        var seen = Set<String>()
        let paths = ([overlay] + referenced("frames") + reduced + referenced("masks")
                       + referenced("auto_mask"))
          .filter { seen.insert($0).inserted }

        var entries: [Entry] = []
        for source in paths {
            try Task.checkCancellation()
            guard !source.hasPrefix("/"), !source.split(separator: "/").contains("..") else {
                throw HorizonUploadError.unreadable(source)
            }
            let url = directory.appendingPathComponent(source)
            let hashed = await NativeWork.run { () -> (size: Int, sha256: String)? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      !data.isEmpty
                else { return nil }
                return (data.count, HorizonSubmissionBuilder.sha256Hex(data))
            }
            guard let hashed else { throw HorizonUploadError.unreadable(source) }
            entries.append(Entry(path: source == overlay ? thumbnail : source, source: source,
                                 size: hashed.size, sha256: hashed.sha256))
        }
        return entries
    }

    private static func read(_ url: URL) async throws -> Data {
        try await NativeWork.run {
            do { return try Data(contentsOf: url) }
            catch { throw HorizonUploadError.unreadable(url.lastPathComponent) }
        }
    }

    /// `count` bytes at `offset` of a file that must still be `size` bytes long.
    private static func read(_ url: URL, offset: Int, count: Int, of size: Int)
      async throws -> Data
    {
        try await NativeWork.run {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard try handle.seekToEnd() == UInt64(size) else {
                throw HorizonUploadError.unreadable(url.lastPathComponent)
            }
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw HorizonUploadError.unreadable(url.lastPathComponent)
            }
            return data
        }
    }
}

/// An exclusive lock on a file, between processes and between uploaders in one process.  The
/// system drops it if the process dies.
final class HorizonUploadLock {
    #if os(Windows)
    private var handle: HANDLE?

    init?(path: String) {
        // shared with nobody: a second open fails until this handle closes
        let opened = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil,
                        DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let opened, opened != INVALID_HANDLE_VALUE else { return nil }
        handle = opened
    }

    func release() {
        if let handle { CloseHandle(handle) }
        handle = nil
    }
    #else
    private var descriptor: Int32

    init?(path: String) {
        // not inherited by ffmpeg and the like, which would keep holding it
        let opened = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard opened >= 0 else { return nil }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            close(opened)
            return nil
        }
        descriptor = opened
    }

    func release() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
    #endif

    deinit { release() }
}
