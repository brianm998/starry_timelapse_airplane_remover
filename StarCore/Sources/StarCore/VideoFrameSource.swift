import Foundation
import logging

/// What `<frames folder>/extraction.json` records, so that a folder of frames can be told from a short image sequence and a
/// half-extracted video can be resumed.  The source of truth for "this folder is a video's frames" for all the clients.
public struct FrameExtractionSidecar: Codable, Sendable, Equatable {
    public static let fileName = "extraction.json"
    public static let currentVersion = 1

    public var version: Int = FrameExtractionSidecar.currentVersion
    public var videoPath: String
    public var videoSize: Int64
    /// Seconds since 1970.
    public var videoModified: Double
    public var frameCount: Int
    /// Whether `frameCount` is the video's own count.  An estimate may be settled when the extraction reaches the end.
    public var countIsExact: Bool
    public var digits: Int
    public var format: FrameDecodeFormat
    public var accessKind: FrameAccessKind
    public var complete: Bool

    /// Public so the daemon's and gui's tests, which import StarCore without `@testable`, can plant a sidecar.
    public init(version: Int = FrameExtractionSidecar.currentVersion, videoPath: String, videoSize: Int64,
                videoModified: Double, frameCount: Int, countIsExact: Bool, digits: Int,
                format: FrameDecodeFormat, accessKind: FrameAccessKind, complete: Bool) {
        self.version = version
        self.videoPath = videoPath
        self.videoSize = videoSize
        self.videoModified = videoModified
        self.frameCount = frameCount
        self.countIsExact = countIsExact
        self.digits = digits
        self.format = format
        self.accessKind = accessKind
        self.complete = complete
    }

    public static func path(inFolder folder: String) -> String { "\(folder)/\(fileName)" }

    public static func read(inFolder folder: String) -> FrameExtractionSidecar? {
        guard let data = FileManager.default.contents(atPath: path(inFolder: folder)) else { return nil }
        return try? JSONDecoder().decode(FrameExtractionSidecar.self, from: data)
    }

    public func write(inFolder folder: String) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // Atomic, so a crash while writing leaves the previous version rather than half of this one.
            try encoder.encode(self).write(to: URL(fileURLWithPath: Self.path(inFolder: folder)), options: .atomic)
        } catch {
            Log.w("could not write \(Self.fileName) in \(folder): \(error)")
        }
    }

    /// The size and modification time of the video the sidecar was written for, or nil if the video is not there.
    static func identity(ofVideoAt path: String) -> (size: Int64, modified: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let date = attributes[.modificationDate] as? Date else { return nil }
        return (size, date.timeIntervalSince1970.rounded())
    }

    /// Whether the video at `videoPath` is the one this was written for.
    public func matchesVideo() -> Bool {
        guard let now = Self.identity(ofVideoAt: videoPath) else { return false }
        return now.size == videoSize && abs(now.modified - videoModified) < 1
    }
}

/// Extracts a video's frames in the background, and says which of them are there.
///
/// One in-order sweep, starting at the first frame, plus "jumps": other ffmpeg processes that extract a range somewhere else
/// first, because a client asked for it (`prioritize`).  An intra-only video (`FrameAccessKind.seekable`) gives up any frame cheaply
/// so any priority starts a jump; a long-GOP one is too slow to seek for the pipeline's out-of-order reads, so only the frame the
/// user is looking at does.  How many may run at once is `FrameExtractionSettings`.
///
/// Every ffmpeg writes into its own staging folder (`-atomic_writing`, so a file with its final name is complete) and the source
/// moves a frame into the frames folder only if it is not there yet.  So a worker that runs into frames another one extracted
/// never rewrites them, and a frame that exists in the folder is always complete, which is what makes a resume safe.
public final class VideoFrameSource: FrameSource, @unchecked Sendable {

    // MARK: configuration

    public let videoPath: String
    public let outputFolder: String
    public let format: FrameDecodeFormat
    public let accessKind: FrameAccessKind
    public let settings: FrameExtractionSettings
    public let digits: Int
    /// Whether this source made `outputFolder` (so a user who gives up during the import takes it back).
    public let createdOutputFolder: Bool
    /// Whether the frame count was the video's own count rather than an estimate.
    public private(set) var countIsExact: Bool

    private let ffmpegPath: String
    /// Converts with the source's matrix and range, the ones a render assumes (`VideoColor.decodeFilter`).
    private let decodeFilter: String?
    /// Cancels the background read of the timestamp table.
    private let tableRead = ChildCancellation()
    private let book: FrameAvailabilityBook
    /// Keeping the video's sound beside the frames (see `startVideoExtraction`), and whether `stop()` has been called.
    private let audioJob = LockedBox<(task: Task<Void, Never>?, stopped: Bool)>((nil, false))

    /// The ffmpeg's own pace, in frames per second, is measured; before there is a measurement the estimate is unknown.
    private let estimator = LockedBox(Estimate())

    /// The ffmpeg processes this source has running, by worker id, and whether the process is quitting.  The one piece of scheduler
    /// state that is not confined to `queue`: `terminateAllNow()` reads it from the quitting thread, which must neither wait for the
    /// queue (it may be the one calling in, or busy) nor read the queue's own state.  Both change under one lock, so that a launch
    /// that races the kill either gets its ffmpeg killed with the rest or does not start one.
    private struct LiveRuns {
        var killed = false
        var runs: [Int: FFmpegRun] = [:]
    }
    private let live = LockedBox(LiveRuns())

    private var isQuitting: Bool { live.get().killed }

    // MARK: scheduler state, confined to `queue`

    private let queue = DispatchQueue(label: "VideoFrameSource", qos: .utility)
    /// What a jump seeks by.  nil until it has been read (see `loadTimes`), or when the video has no usable one.
    private var times: VideoFrameTimes?
    /// Whether `start()` is to read `times` in the background.
    private let loadsTimes: Bool
    private var requests: [Int: FramePriorityReason] = [:]
    private var sweep: Worker?
    private var jumps: [Worker] = []
    private var failedJumpFrames = IndexSet()
    private var stopped = false
    private var started = false
    private var nextWorkerID = 0
    private var sweepRate: Double?
    private var jumpRate: Double?
    private var jumpLatency: [FrameAccessKind: Double] = [:]
    private var lastUserApply = Date.distantPast
    private var pendingUserWork: DispatchWorkItem?
    private var userViewing: [Int] = []
    private var userNearby: [Int] = []
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    private var completionRecorded = false
    /// Whether a sweep has run to the end of the video, which is what makes an estimated count the real one.
    private var endOfVideoSeen = false
    /// The count this source started with, when it was the video's own: fewer frames than that is a damaged video.
    private let exactCountExpected: Int?
    private let startingCount: Int
    /// Whether a sweep from the first frame reported decode errors.  (A sweep or jump that seeks can report errors about the
    /// pictures before its starting point in a healthy video.)
    private var decodeErrorsSeen = false
    /// Posting the warning about a short or damaged video, for `waitUntilFinished` to wait for.
    private var warningPost: Task<Void, Never>?

    /// How long a moving scrub is collapsed for before its next frame is acted on.
    static let userDebounce: TimeInterval = 0.15
    /// How far in front of the viewed frame a jump extracts, so one seek pays for the cluster.
    static let userForwardFrames = 8
    /// Longest range one jump extracts for a request that is not the user's.
    static let maxJumpFrames = 64
    /// A frame this close to the sweep is not worth a jump: the sweep gets there first.
    static let nearSweepFrames = 3

    // MARK: construction

    init(videoPath: String,
         outputFolder: String,
         format: FrameDecodeFormat,
         frameCount: Int,
         countIsExact: Bool,
         accessKind: FrameAccessKind,
         times: VideoFrameTimes?,
         settings: FrameExtractionSettings,
         digits: Int,
         existingFrames: IndexSet,
         createdOutputFolder: Bool,
         ffmpegPath: String = ToolPaths.ffmpeg,
         decodeFilter: String? = nil,
         loadsTimes: Bool = false)
    {
        self.videoPath = videoPath
        self.outputFolder = outputFolder
        self.format = format
        self.countIsExact = countIsExact
        self.accessKind = accessKind
        self.times = times
        self.loadsTimes = loadsTimes
        self.settings = settings
        self.digits = digits
        self.createdOutputFolder = createdOutputFolder
        self.ffmpegPath = ffmpegPath
        self.decodeFilter = decodeFilter
        self.startingCount = frameCount
        self.exactCountExpected = countIsExact ? frameCount : nil
        self.book = FrameAvailabilityBook(frameCount: frameCount, available: existingFrames)
    }

    /// Begins extracting.  Idempotent.
    public func start() {
        queue.async {
            guard !self.started, !self.stopped else { return }
            self.started = true
            self.register()
            self.killOrphanedWorkers()
            self.writeSidecar(complete: false)
            self.clearStaging()
            self.reschedule()
            if self.loadsTimes, !self.completionRecorded, self.book.error == nil { self.loadTimes() }
        }
    }

    /// Reads the timestamp table while the sweep runs: it takes a read of the whole file.
    private func loadTimes() {
        let expected = countIsExact ? book.frameCount : nil
        let videoPath = videoPath, tableRead = tableRead, queue = queue
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let table = ChildCancellation.$current.withValue(tableRead) { VideoFrameSource.timesReader(videoPath, expected) }
            queue.async { [weak self] in self?.adopt(table) }
        }
    }

    /// The sweep decodes from the first frame and needs no table, so it is never restarted.  A table that disagrees with the count
    /// it is working to is of something else: the video then goes without jumps.
    private func adopt(_ table: VideoFrameTimes?) {
        // A cancelled read can come back before `stop()`'s own block has run.
        guard !stopped, !tableRead.isCancelled, !completionRecorded, book.error == nil else { return }
        guard let table, table.count == book.frameCount else {
            Log.w("no timestamp table for \(videoPath) matching its \(book.frameCount) frames: extracting in order only")
            return
        }
        times = table
        // The frames already asked for can be jumped to now.
        reschedule()
    }

    // MARK: FrameSource

    public var frameCount: Int { book.frameCount }

    public func path(forFrame index: Int) -> String {
        "\(outputFolder)/\(FrameNaming.fileName(forFrame: index, digits: digits, fileExtension: format.fileExtension))"
    }

    public func isAvailable(_ index: Int) -> Bool { book.isAvailable(index) }
    public func availability(_ index: Int) -> FrameAvailability { book.availability(index) }
    public var availableFrames: IndexSet { book.availableSet }

    @discardableResult
    public func whenAvailable(_ index: Int, _ callback: @escaping @Sendable (Result<Void, Error>) -> Void) -> FrameWaitToken {
        book.addWaiter(index, callback)
    }

    public func prioritize(_ indices: [Int], reason: FramePriorityReason) {
        guard !indices.isEmpty else { return }
        queue.async { self.applyRequest(indices, reason: reason) }
    }

    public func events() -> AsyncStream<FrameSourceEvent> {
        book.events { [weak self] in self?.progress ?? FrameExtractionProgress(extracted: 0, total: 0, isComplete: false) }
    }

    public var progress: FrameExtractionProgress {
        let total = book.frameCount
        let have = min(book.availableCount, total)
        return FrameExtractionProgress(
          extracted: have,
          total: total,
          framesPerSecond: estimator.get().overallRate,
          isComplete: have >= total && total > 0 && book.error == nil,
          accessKind: accessKind,
          error: book.error)
    }

    public var sweepHead: Int? { estimator.get().sweepCursor }

    public func isBeingJumpedTo(_ index: Int) -> Bool {
        estimator.get().jumps.contains { $0.range.contains(index) && index >= $0.cursor }
    }

    public func estimatedSecondsUntilAvailable(_ index: Int) -> Double? {
        if book.isAvailable(index) { return 0 }
        if book.error != nil { return nil }
        let estimate = estimator.get()
        if let jump = estimate.jumps.first(where: { $0.range.contains(index) && index >= $0.cursor }) {
            guard let rate = jump.rate ?? estimate.jumpRate, rate > 0 else { return nil }
            var latency = 0.0
            if !jump.hasProducedAFrame {
                let expected = estimate.jumpLatency[accessKind] ?? 0
                latency = max(0, expected - Date().timeIntervalSince(jump.launchedAt))
            }
            return latency + Double(index - jump.cursor + 1) / rate
        }
        guard let head = estimate.sweepCursor, let rate = estimate.sweepRate, rate > 0 else { return nil }
        return Double(max(0, index - head + 1)) / rate
    }

    /// Stops every ffmpeg.  What is already extracted stays, and the sidecar says the folder is not complete, so a reopen resumes.
    public func stop() {
        // Now, not behind whatever the queue is busy with: it has its own lock.
        tableRead.cancel()
        audioJob.withValue { job in
            job.stopped = true
            job.task?.cancel()
        }
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.unregister()
            self.pendingUserWork?.cancel()
            for worker in self.allWorkers { self.stop(worker) }
            self.writeSidecar(complete: false)
            self.book.cancelAll()
            self.resumeFinishWaiters()
        }
    }

    /// Ties the job keeping the video's sound to this source, which stops it when it is stopped.
    func attachAudioJob(_ task: Task<Void, Never>) {
        audioJob.withValue { job in
            job.task = task
            if job.stopped { task.cancel() }
        }
    }

    /// `stop()`, and returns once every ffmpeg it stopped has exited, its worker's exit handling has removed its staging folder, the
    /// audio job has ended, and what `stop()` queued has run: nothing of this source is writing into or removing from the folder after
    /// that, so a caller that takes the folder back does not race it.
    public func stopAndWaitForTheWriters() async {
        stop()
        await audioJob.get().task?.value
        // Polled: `FFmpegRun.exit()` replaces the termination handler the source's own bookkeeping waits on.  ffmpeg is killed after
        // `killGrace` if it ignores the stop, so this ends; the deadline is for a fault that would keep a worker anyway.
        let deadline = Date().addingTimeInterval(FFmpegRun.killGrace + 10)
        // `stop()`'s own work is queued ahead of the first look.  A worker leaves `allWorkers` in the same block that removes its
        // staging folder, which is later than its process's exit.
        while await withCheckedContinuation({ (continuation: CheckedContinuation<Bool, Never>) in
            queue.async { continuation.resume(returning: !self.allWorkers.isEmpty) }
        }) {
            guard Date() < deadline else {
                Log.w("extraction workers for \(videoPath) had not finished when the wait for them was given up")
                return
            }
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.02) { continuation.resume() }
            }
        }
    }

    /// Returns once extraction has finished, failed or been stopped.  Throws the failure.
    public func waitUntilFinished() async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                queue.async {
                    if self.stopped || self.book.isFinished || self.book.error != nil {
                        continuation.resume()
                    } else {
                        self.finishWaiters.append(continuation)
                    }
                }
            }
        } onCancel: {
            self.stop()
        }
        try Task.checkCancellation()
        // so that whoever waited for the video has its warning, if it has one, by now
        let post = await withCheckedContinuation { (continuation: CheckedContinuation<Task<Void, Never>?, Never>) in
            queue.async { continuation.resume(returning: self.warningPost) }
        }
        await post?.value
        if let message = book.error { throw FrameSourceError(message) }
    }

    // MARK: requests

    private func applyRequest(_ indices: [Int], reason: FramePriorityReason) {
        guard !stopped else { return }
        switch reason {
        case .userViewing:
            // A new viewing frame replaces the old one, and the neighbourhood that went with it.
            userViewing = indices
            userNearby = []
            scheduleUserApply()
        case .userNearby:
            userNearby = indices
            scheduleUserApply()
        default:
            for index in indices where index >= 0 && index < book.frameCount && !book.isAvailable(index) {
                if (requests[index] ?? .background) < reason { requests[index] = reason }
            }
            reschedule()
        }
    }

    /// The scrubber moving must not queue every frame it passed over: the user's requests are acted on at once if none was in the
    /// last debounce interval, and otherwise at the end of it, with whatever the latest were.  So the frame where a scrub stops
    /// takes effect within the interval, and a scrub that is still moving costs one jump per interval at most.
    private func scheduleUserApply() {
        pendingUserWork?.cancel()
        let sinceLast = Date().timeIntervalSince(lastUserApply)
        if sinceLast >= Self.userDebounce {
            pendingUserWork = nil
            applyUserRequests()
        } else {
            let work = DispatchWorkItem { [self] in
                pendingUserWork = nil
                applyUserRequests()
            }
            pendingUserWork = work
            queue.asyncAfter(deadline: .now() + (Self.userDebounce - sinceLast), execute: work)
        }
    }

    private func applyUserRequests() {
        guard !stopped else { return }
        lastUserApply = Date()
        for (index, priority) in requests where priority.isUserRequest { requests[index] = nil }
        let count = book.frameCount
        for (indices, reason) in [(userNearby, FramePriorityReason.userNearby), (userViewing, .userViewing)] {
            for index in indices where index >= 0 && index < count && !book.isAvailable(index) {
                if (requests[index] ?? .background) < reason { requests[index] = reason }
            }
        }
        reschedule()
    }

    // MARK: workers

    private enum WorkerKind { case sweep, jump }

    /// One ffmpeg process extracting frames `start ..< start + limit` (to the end of the video when `limit` is nil).
    private final class Worker: @unchecked Sendable {
        let id: Int
        let kind: WorkerKind
        let start: Int
        let limit: Int?
        let priority: FramePriorityReason
        let stagingFolder: String
        let launchedAt = Date()
        /// The next frame this worker's ffmpeg has yet to write.
        var cursor: Int
        var run: FFmpegRun?
        var stopRequested = false
        var firstFrameAt: Date?
        var lastSampleAt: Date?
        var rate: Double?

        init(id: Int, kind: WorkerKind, start: Int, limit: Int?, priority: FramePriorityReason, stagingFolder: String) {
            self.id = id
            self.kind = kind
            self.start = start
            self.limit = limit
            self.priority = priority
            self.stagingFolder = stagingFolder
            self.cursor = start
        }

        var end: Int? { limit.map { start + $0 } }
        /// Frames this worker still has to write.
        var remaining: Range<Int> { cursor..<(end ?? Int.max) }
    }

    private var allWorkers: [Worker] { (sweep.map { [$0] } ?? []) + jumps }

    static let stagingFolderName = ".extracting"
    private var stagingRoot: String { "\(outputFolder)/\(Self.stagingFolderName)" }

    /// Names this source's staging folders apart from any other's, so that an ffmpeg left behind by an earlier run (or another source over
    /// the same folder) can never write into one of them.
    private let runToken = String(UUID().uuidString.prefix(8))

    /// Removes this source's staging folders and those nobody is using; another live star's stay.
    private func clearStaging() {
        ExtractionStaging.removeAbandoned(inRoot: stagingRoot, ownToken: runToken) { self.writtenStagingFolders(among: $0) }
    }

    /// Removes the frames folder, for a user who gave up during the import: only if this source made it, and not while another
    /// star, or another source of this process, is extracting into it.
    /// - Returns: false if the removal failed and may be tried again.
    @discardableResult
    public func takeBackOutputFolder() -> Bool {
        guard createdOutputFolder else { return true }
        guard !ExtractionStaging.hasLiveOwner(inRoot: stagingRoot, countingOwnProcessExcept: runToken) else {
            Log.i("keeping \(outputFolder): another star is extracting into it")
            return true
        }
        try? FileManager.default.removeItem(atPath: outputFolder)
        return !FileManager.default.fileExists(atPath: outputFolder)
    }

    /// Which of the staging folders that name no owner an ffmpeg of a live star is writing into.
    private func writtenStagingFolders(among names: [String]) -> Set<String> {
        #if os(Windows)
        // No command lines to look through: a folder that has had a frame come or go lately is taken to be in use.
        return Set(names.filter { name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: "\(stagingRoot)/\(name)")
            guard let modified = attributes?[.modificationDate] as? Date else { return true }
            return Date().timeIntervalSince(modified) < ExtractionStaging.unownedMinimumAge
        })
        #else
        guard let listing = try? shellOut(to: "/bin/ps", arguments: ["-axo", "pid=,ppid=,command="]) else { return Set(names) }
        return Set(names.filter { name in
            Self.isBeingWritten(inListing: listing,
                                stagingMarker: FrameDecodeFormat.image2Escaped("\(stagingRoot)/\(name)/"), ownPid: getpid())
        })
        #endif
    }

    /// Whether the listing (see `orphanedFFmpegPids`) has an ffmpeg with `stagingMarker` that is not an orphan.
    static func isBeingWritten(inListing listing: String, stagingMarker: String, ownPid: Int32) -> Bool {
        let orphans = Set(orphanedFFmpegPids(inListing: listing, stagingMarker: stagingMarker, ownPid: ownPid))
        return listing.split(separator: "\n").contains { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]) else { return false }
            return pid != ownPid && !orphans.contains(pid) && fields[2].contains("ffmpeg") && fields[2].contains(stagingMarker)
        }
    }

    /// An ffmpeg that an earlier run of star left behind (the app was killed or crashed, so nobody stopped it) is still decoding into this
    /// folder, writing frames nobody collects and competing with this run for the disk and the memory.  Found by the staging folder in
    /// its command line, and killed, unless another live star owns it (see `orphanedFFmpegPids`).
    private func killOrphanedWorkers() {
        #if !os(Windows)
        guard let listing = try? shellOut(to: "/bin/ps", arguments: ["-axo", "pid=,ppid=,command="]) else { return }
        for pid in Self.orphanedFFmpegPids(inListing: listing, stagingMarker: FrameDecodeFormat.image2Escaped("\(stagingRoot)/"), ownPid: getpid()) {
            Log.w("killing ffmpeg \(pid) left behind by an earlier run in \(outputFolder)")
            kill(pid, SIGKILL)
        }
        #endif
    }

    /// Which processes of a `ps -axo pid=,ppid=,command=` listing are ffmpegs left behind by a star that is gone: those with
    /// `stagingMarker` in the command line whose parent is this process (an earlier source of ours, already stopped), init (their star was
    /// killed and they were reparented) or not in the listing at all.  An ffmpeg whose parent is another live process belongs to
    /// another star extracting into the same folder (the gui and the cli, say), and is left alone.
    static func orphanedFFmpegPids(inListing listing: String, stagingMarker: String, ownPid: Int32) -> [Int32] {
        var pids = Set<Int32>()
        var candidates: [(pid: Int32, parent: Int32)] = []
        for line in listing.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { continue }
            pids.insert(pid)
            let command = fields[2]
            if pid != ownPid, command.contains("ffmpeg"), command.contains(stagingMarker) {
                candidates.append((pid: pid, parent: parent))
            }
        }
        return candidates.filter { $0.parent == ownPid || $0.parent <= 1 || !pids.contains($0.parent) }.map(\.pid)
    }

    // MARK: every source still running

    private static let running = LockedBox<[ObjectIdentifier: Weak]>([:])
    private struct Weak { weak var source: VideoFrameSource? }

    /// Kills every ffmpeg any source has running, now, and stops the sources: for a process that is quitting, which cannot wait for the
    /// politer stop (and whose children would otherwise be left decoding after it).  Callable from any thread, including the scheduler
    /// queue: the ffmpegs are killed from `live`, which has its own lock, and the queue's state is only touched by the `stop()` it queues.
    public static func terminateAllNow() {
        let sources = running.get().values.compactMap(\.source)
        for source in sources { source.killEverythingNow() }
    }

    private func killEverythingNow() {
        let runs = live.withValue { state -> [FFmpegRun] in
            state.killed = true
            return Array(state.runs.values)
        }
        for run in runs { run.killNow() }
        // Cancels the table read at once; the queue's own state (`stopped`, the sidecar, the waiters) is brought up to date on
        // the queue, not here.
        stop()
    }

    private func register() {
        Self.running.withValue { $0[ObjectIdentifier(self)] = Weak(source: self) }
    }

    private func unregister() {
        Self.running.withValue { _ = $0.removeValue(forKey: ObjectIdentifier(self)) }
        // A stopped or finished source has nothing more to wait for: the loader must not keep it, or consult it.
        DecodedFrameStore.shared.unregister(source: self, folder: outputFolder)
    }

    private func stop(_ worker: Worker) {
        guard !worker.stopRequested else { return }
        worker.stopRequested = true
        worker.run?.cancel()
    }

    private func launch(kind: WorkerKind, start: Int, limit: Int?, priority: FramePriorityReason) {
        guard !isQuitting else { return }
        // Seeking to 0 for a later frame would write the video's start under that frame's number, so without a seek time
        // there is no launch at all.
        let seek = times.flatMap { start < $0.count ? $0.seekTime(forFrame: start) : nil }
        if start > 0, (seek ?? 0) <= 0 {
            let message = "no timestamp to seek to frame \(start) of \(videoPath.pathLastComponent)"
            Log.e(message)
            if kind == .sweep {
                fail(message)
            } else {
                failedJumpFrames.insert(integersIn: start..<(start + (limit ?? 1)))
            }
            return
        }
        let id = nextWorkerID
        nextWorkerID += 1
        let staging = "\(stagingRoot)/\(ExtractionStaging.folderName(pid: ProcessInfo.processInfo.processIdentifier, token: runToken, worker: id))"
        let worker = Worker(id: id, kind: kind, start: start, limit: limit, priority: priority, stagingFolder: staging)
        try? FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true)

        // `level+info`: the default output, each line tagged with its level so that decode errors can be told (`reportedErrors`).
        var arguments = ["-loglevel", "level+info"] + FFmpegHardware.decodeArguments()
        arguments += ["-stats_period", "0.1"]
        if start > 0, let seek {
            arguments += ["-ss", String(format: "%.6f", seek)]
        }
        arguments += ["-i", videoPath]
        if let decodeFilter { arguments += ["-vf", decodeFilter] }
        var output = format.ffmpegOutputArguments(in: staging, digits: digits)
        // `-fps_mode passthrough`: one picture out for every picture decoded, so a jump and the sweep select exactly the same
        // frames.  image2's default is to duplicate and drop frames to hold a constant rate, which a seek would not reproduce on a
        // variable-rate video.
        var extra = ["-fps_mode", "passthrough", "-start_number", "\(start + 1)", "-atomic_writing", "1"]
        if let limit { extra += ["-frames:v", "\(limit)"] }
        let pattern = output.removeLast()
        output += extra + [pattern]
        arguments += output

        let run: FFmpegRun
        do {
            run = try FFmpegRun(arguments: arguments, totalFrames: nil, ffmpegPath: ffmpegPath, outputFolder: outputFolder) {
                [weak self, weak worker] _, _, _ in
                guard let self, let worker else { return }
                self.queue.async { self.scan(worker, heldFrom: Self.holdReader(self.videoPath)) }
            }
        } catch {
            try? FileManager.default.removeItem(atPath: staging)
            Log.e("could not start ffmpeg for frames \(start)...: \(error)")
            if kind == .sweep {
                fail("could not start ffmpeg: \(error.localizedDescription)")
            } else {
                failedJumpFrames.insert(integersIn: start..<(start + (limit ?? 1)))
            }
            return
        }
        worker.run = run
        let killedMeanwhile = live.withValue { state -> Bool in
            if state.killed { return true }
            state.runs[id] = run
            return false
        }
        if killedMeanwhile {
            run.killNow()
            worker.stopRequested = true
        }
        switch kind {
        case .sweep: sweep = worker
        case .jump:  jumps.append(worker)
        }
        publishEstimate()
        Log.d("extraction worker \(id) (\(kind)) frames \(start)..<\(limit.map { "\(start + $0)" } ?? "end") for \(priority)")

        Task.detached { [self] in
            await run.exit()
            live.withValue { _ = $0.runs.removeValue(forKey: id) }
            let failure: Error?
            do { try run.finish(); failure = nil } catch { failure = error }
            await Self.workerExitGate()
            queue.async { self.workerExited(worker, failure: failure) }
        }
    }

    /// Test seam: while the file `<video>.hold` exists, frames from the index it holds (its text; the first frame when empty) on are not moved
    /// into the frames folder, so a UI test can look at a frame that is not extracted yet and then let it arrive (delete the file).  The frames
    /// stay in their staging folder meanwhile; a file beside the video can never be taken for a frame.
    static func heldFromFrame(forVideo videoPath: String) -> Int? {
        guard let data = FileManager.default.contents(atPath: videoPath + ".hold") else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(text) ?? 0
    }

    /// Moves a staged frame into place.  On Windows a move fails with a sharing violation while another process (ffmpeg finishing its
    /// rename, a virus scanner, a reader of the destination) still has either file open for an instant: try a few times before giving up.
    static func moveWithRetry(staged: String, destination: String, attempts: Int = 40, pause: TimeInterval = 0.05) throws {
        let fileManager = FileManager.default
        var attempt = 1
        while true {
            do {
                try fileManager.moveItem(atPath: staged, toPath: destination)
                return
            } catch {
                if attempt >= attempts || !fileManager.fileExists(atPath: staged) { throw error }
                attempt += 1
                try? fileManager.removeItem(atPath: destination)
                Thread.sleep(forTimeInterval: pause)
            }
        }
    }

    /// How long a held frame waits before the hold is looked at again.
    static let holdRecheck: TimeInterval = 0.25

    /// Awaited between an ffmpeg's exit and its worker's exit handling; a seam so a test can make that handling late.
    nonisolated(unsafe) static var workerExitGate: @Sendable () async -> Void = {}

    /// Moves what a worker's ffmpeg has finished writing into the frames folder, in order, and tells whoever is waiting.
    /// Reads the hold file; a seam so a test can make the hold vanish between reads.
    nonisolated(unsafe) static var holdReader: (String) -> Int? = { heldFromFrame(forVideo: $0) }

    private func scan(_ worker: Worker, heldFrom: Int?) {
        guard !stopped else { return }
        var arrived = IndexSet()
        let fileManager = FileManager.default
        while worker.end.map({ worker.cursor < $0 }) ?? true {
            let index = worker.cursor
            if let heldFrom, index >= heldFrom { break }
            let name = FrameNaming.fileName(forFrame: index, digits: digits, fileExtension: format.fileExtension)
            let staged = "\(worker.stagingFolder)/\(name)"
            guard fileManager.fileExists(atPath: staged) else { break }
            if book.isAvailable(index) {
                // Another worker got here first: leave its frame as it is, and stop decoding what is already extracted.
                try? fileManager.removeItem(atPath: staged)
                if !worker.stopRequested { stop(worker) }
                break
            }
            let destination = path(forFrame: index)
            try? fileManager.removeItem(atPath: destination)
            do {
                try Self.moveWithRetry(staged: staged, destination: destination)
            } catch {
                Log.e("could not move extracted frame \(index) into place: \(error)")
                fail("could not move extracted frame \(index) into place: \(error.localizedDescription)")
                return
            }
            arrived.insert(index)
            worker.cursor += 1
        }
        guard !arrived.isEmpty else { return }

        let now = Date()
        if worker.firstFrameAt == nil {
            worker.firstFrameAt = now
            if worker.kind == .jump { jumpLatency[accessKind] = now.timeIntervalSince(worker.launchedAt) }
            worker.lastSampleAt = now
        } else if let last = worker.lastSampleAt {
            let seconds = now.timeIntervalSince(last)
            if seconds > 0.05 {
                let instantaneous = Double(arrived.count) / seconds
                worker.rate = worker.rate.map { 0.7 * $0 + 0.3 * instantaneous } ?? instantaneous
                worker.lastSampleAt = now
            }
        }
        if let rate = worker.rate {
            if worker.kind == .sweep { sweepRate = rate } else { jumpRate = rate }
        }
        for index in arrived { requests[index] = nil }
        publishEstimate()
        book.markAvailable(arrived, progress: progress)
        // A jump ahead of the sweep fills frames the sweep will reach: it stops when it does (see above) rather than here.
        if let sweep, !sweep.stopRequested, book.isAvailable(sweep.cursor) { stop(sweep) }
        reschedule()
    }

    private func workerExited(_ worker: Worker, failure: Error?) {
        // The hold is read once: scan and the wait decision must agree, or a hold removed between two reads
        // deletes the staging folder with its frames unscanned.
        let heldFrom = Self.holdReader(videoPath)
        if !stopped, !isQuitting { scan(worker, heldFrom: heldFrom) }
        // A frame held back (see `heldFromFrame`) is still in the staging folder, which goes with the worker: wait for the hold to end.
        if !stopped, !isQuitting, let heldFrom, worker.cursor >= heldFrom,
           FileManager.default.fileExists(atPath: "\(worker.stagingFolder)/\(FrameNaming.fileName(forFrame: worker.cursor, digits: digits, fileExtension: format.fileExtension))") {
            queue.asyncAfter(deadline: .now() + Self.holdRecheck) { self.workerExited(worker, failure: failure) }
            return
        }
        try? FileManager.default.removeItem(atPath: worker.stagingFolder)
        if sweep === worker { sweep = nil }
        if worker.kind == .sweep, worker.start == 0, worker.run?.reportedErrors == true { decodeErrorsSeen = true }
        jumps.removeAll { $0 === worker }
        publishEstimate()
        guard !stopped, !isQuitting else { return }

        if let failure, !worker.stopRequested {
            let message = Self.message(for: failure)
            if worker.kind == .sweep {
                Log.e("frame extraction failed: \(message)")
                fail(message)
                return
            }
            // A jump that failed costs only its range, which the sweep will still get to.
            Log.w("a jump to frames \(worker.start)..<\(worker.end ?? worker.start + 1) failed: \(message)")
            failedJumpFrames.insert(integersIn: worker.cursor..<(worker.end ?? worker.cursor + 1))
        } else if !worker.stopRequested, worker.kind == .sweep {
            // ffmpeg ended normally having written fewer (or more) frames than it was asked for: the video ends where it did, and
            // the count we were given (an estimate from the duration, say) was wrong.
            let reachedEnd = worker.end.map { worker.cursor < $0 } ?? true
            if reachedEnd { endOfVideoSeen = true }
            if reachedEnd, worker.cursor != book.frameCount {
                Log.i("video has \(worker.cursor) frames, not \(book.frameCount)")
                // Short of the video's own count is not a count to trust as the video's.
                countIsExact = !isShortOrDamaged(frameCount: worker.cursor)
                // Made for another number of frames, so not to be seeked by.
                times = nil
                book.settleCount(worker.cursor)
                writeSidecar(complete: false)
            }
        }
        reschedule()
    }

    private static func message(for error: Error) -> String {
        let ns = error as NSError
        if let stderr = ns.userInfo["stderr"] as? String, !stderr.isEmpty {
            let lines = stderr.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
            return "\(ns.localizedDescription): \(lines)"
        }
        return error.localizedDescription
    }

    private func fail(_ message: String) {
        tableRead.cancel()
        for worker in allWorkers { stop(worker) }
        writeSidecar(complete: false)
        book.failEverything(message)
        resumeFinishWaiters()
    }

    // MARK: scheduling

    private func reschedule() {
        guard !stopped, !isQuitting, started, book.error == nil else { return }
        let count = book.frameCount
        for index in requests.keys where index >= count || book.isAvailable(index) { requests[index] = nil }

        if let sweep, !sweep.stopRequested, book.isAvailable(sweep.cursor) { stop(sweep) }
        planJumps()
        if sweep == nil { launchSweepIfNeeded() }
        recordCompletionIfDone()
    }

    private func firstUnavailable() -> Int? {
        let count = book.frameCount
        let have = book.availableSet
        guard count > 0 else { return nil }
        var index = 0
        for range in have.rangeView {
            if range.lowerBound > index { break }
            index = max(index, range.upperBound)
        }
        return index < count ? index : nil
    }

    private func launchSweepIfNeeded() {
        guard let head = firstUnavailable() else { return }
        let count = book.frameCount
        let have = book.availableSet
        // The run of missing frames from the head: the sweep stops where the next extracted one starts.
        let nextAvailable = have.integerGreaterThan(head) ?? count
        // To the end of the video, with no frame limit, when nothing extracted lies in the way: that is also how the true
        // length of a video whose count was only an estimate shows itself.
        let limit: Int? = nextAvailable >= count ? nil : nextAvailable - head
        launch(kind: .sweep, start: head, limit: limit, priority: .background)
    }

    private var jumpLimit: Int {
        accessKind == .seekable ? settings.maxJumpWorkers : settings.maxLongGOPJumpWorkers
    }

    private func planJumps() {
        guard jumpLimit > 0, times != nil else { return }
        let have = book.availableSet
        let count = book.frameCount

        // A jump for a frame the user has since left is not worth finishing.
        for jump in jumps where jump.priority.isUserRequest && !jump.stopRequested {
            let stillWanted = requests.contains { index, _ in jump.remaining.contains(index) }
            if !stillWanted { stop(jump) }
        }

        // Built in plain steps: the windows compiler gives up type-checking this as one chained expression.
        let seekable = accessKind == .seekable
        var candidates: [(index: Int, priority: FramePriorityReason)] = []
        for (index, priority) in requests {
            if !seekable && !priority.isUserRequest { continue }
            if failedJumpFrames.contains(index) { continue }
            candidates.append((index: index, priority: priority))
        }
        candidates.sort { (a: (index: Int, priority: FramePriorityReason), b: (index: Int, priority: FramePriorityReason)) -> Bool in
            if a.priority != b.priority { return a.priority > b.priority }
            return a.index < b.index
        }

        while let candidate = candidates.first {
            candidates.removeFirst()
            let live = jumps.filter { !$0.stopRequested }
            if live.contains(where: { $0.remaining.contains(candidate.index) }) { continue }
            if isSoonReachedBySweep(candidate.index) { continue }

            if live.count >= jumpLimit {
                // Replace the least important running jump, if this one matters more.
                guard let weakest = live.min(by: { $0.priority < $1.priority }), weakest.priority < candidate.priority else {
                    continue
                }
                stop(weakest)
            }

            // The range is the requested frames from here on that are contiguous and not yet extracted.
            var end = candidate.index + 1
            let cap = candidate.priority.isUserRequest ? Self.userForwardFrames + 1 : Self.maxJumpFrames
            while end < count, end - candidate.index < cap, !have.contains(end),
                  requests[end] != nil || candidate.priority.isUserRequest
            {
                end += 1
            }
            if candidate.priority.isUserRequest { end = min(end, candidate.index + 1 + Self.userForwardFrames) }
            end = min(end, count)
            launch(kind: .jump, start: candidate.index, limit: end - candidate.index, priority: candidate.priority)
            // The candidates the new range covers need nothing of their own.
            candidates.removeAll { $0.index >= candidate.index && $0.index < end }
            if jumps.filter({ !$0.stopRequested }).count >= jumpLimit { break }
        }
    }

    /// A frame the sweep will reach before a jump could deliver it.
    private func isSoonReachedBySweep(_ index: Int) -> Bool {
        guard let sweep, !sweep.stopRequested else { return false }
        let ahead = index - sweep.cursor
        if ahead < 0 { return false }
        if ahead <= Self.nearSweepFrames { return true }
        if accessKind == .longGOP, let rate = sweepRate, rate > 0, let latency = jumpLatency[.longGOP] {
            return Double(ahead) / rate < latency
        }
        return false
    }

    // MARK: completion and the sidecar

    private func recordCompletionIfDone() {
        guard firstUnavailable() == nil, book.frameCount > 0, !completionRecorded else { return }
        // An estimated count is not known to be the whole video until a sweep has run off the end of it.
        guard countIsExact || endOfVideoSeen else { return }
        completionRecorded = true
        tableRead.cancel()
        // The last frames can be in before their ffmpeg has exited.
        if let sweep, sweep.start == 0, sweep.run?.reportedErrors == true { decodeErrorsSeen = true }
        if isShortOrDamaged(frameCount: book.frameCount) {
            countIsExact = false
            let warning = StarWarning.videoImportedShort(video: videoPath.pathLastComponent,
                                                         imported: book.frameCount,
                                                         expected: exactCountExpected ?? startingCount)
            warningPost = Task { _ = await StarWarnings.shared.post(warning) }
        }
        unregister()
        for worker in allWorkers { stop(worker) }
        clearStaging()
        writeSidecar(complete: true)
        book.finish()
        resumeFinishWaiters()
    }

    /// An estimated count that turns out wrong says nothing by itself; decode errors, or fewer frames than the video's own count, do.
    private func isShortOrDamaged(frameCount: Int) -> Bool {
        decodeErrorsSeen || exactCountExpected.map { frameCount < $0 } ?? false
    }

    private func resumeFinishWaiters() {
        let waiters = finishWaiters
        finishWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func writeSidecar(complete: Bool) {
        guard let identity = FrameExtractionSidecar.identity(ofVideoAt: videoPath) else { return }
        FrameExtractionSidecar(
          videoPath: videoPath,
          videoSize: identity.size,
          videoModified: identity.modified,
          frameCount: book.frameCount,
          countIsExact: countIsExact,
          digits: digits,
          format: format,
          accessKind: accessKind,
          complete: complete
        ).write(inFolder: outputFolder)
    }

    // MARK: estimates

    private struct Estimate {
        struct Jump {
            var range: Range<Int>
            var cursor: Int
            var rate: Double?
            var launchedAt: Date
            var hasProducedAFrame: Bool
        }
        var sweepCursor: Int?
        var sweepRate: Double?
        var jumpRate: Double?
        var jumpLatency: [FrameAccessKind: Double] = [:]
        var jumps: [Jump] = []

        var overallRate: Double? {
            sweepRate.map { $0 + (jumpRate ?? 0) } ?? jumpRate
        }
    }

    private func publishEstimate() {
        var estimate = Estimate()
        estimate.sweepCursor = sweep?.cursor ?? firstUnavailable()
        estimate.sweepRate = sweepRate
        estimate.jumpRate = jumpRate
        estimate.jumpLatency = jumpLatency
        estimate.jumps = jumps.filter { !$0.stopRequested }.map {
            Estimate.Jump(range: $0.start..<($0.end ?? $0.start + 1), cursor: $0.cursor, rate: $0.rate,
                          launchedAt: $0.launchedAt, hasProducedAFrame: $0.firstFrameAt != nil)
        }
        estimator.set(estimate)
    }
}
