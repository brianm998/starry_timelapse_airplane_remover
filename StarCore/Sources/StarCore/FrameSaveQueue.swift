import Foundation
import logging

/// Edited frames that a render asked for could not be written, so there is no video: a video never holds the old
/// version of an edited frame.
public struct UnsavedEditsError: LocalizedError, CustomStringConvertible {
    public let frameCount: Int
    public var description: String { localized("ui.render_video_edits_not_saved", frameCount) }
    public var errorDescription: String? { description }
}

@MainActor
public class FrameSaveQueue {

    public init() { }

    public var savingCount: Int = 0
    public var pendingSavingCount: Int = 0
    public var purgatoryCount: Int = 0

    /// Bounds how many saves run at once.  Built on first use from
    /// `numberOfFramesToProcessConcurrently` rather than the hardcoded 16 this used to
    /// use, so it tracks the same concurrency the frame graph is configured for.
    /// One semaphore for the lifetime of the queue — rebuilding it per save would
    /// bound nothing.
    private var saveMonitor: FileSystemMonitor?

    /// Tests point this at a private monitor.
    var memoryMonitor: MemoryMonitor = .shared

    /// What a save does with a frame.  Tests replace it to hold a save open.
    public var writeFrame: @Sendable (FrameAirplaneRemover) async throws -> Void = { frame in
        try await frame.loadOutliers()
        try await frame.finish()
    }

    /// The newest save started for each frame that has one under way, so that two saves of one
    /// frame never write its files at once.
    private var latestSaves: [ObjectIdentifier: (number: Int, task: Task<Void, Error>)] = [:]
    private var saveNumber = 0

    /// Save `number` of `frame` is over.  True if a later one is waiting behind it.
    private func saveEnded(of frame: FrameAirplaneRemover, number: Int) -> Bool {
        let key = ObjectIdentifier(frame)
        guard latestSaves[key]?.number == number else { return true }
        latestSaves[key] = nil
        return false
    }

    private func monitor(concurrency: Int) -> FileSystemMonitor {
        if let saveMonitor { return saveMonitor }
        let created = FileSystemMonitor(max: max(1, concurrency))
        Log.i("FrameSaveQueue: bounding saves to \(max(1, concurrency)) at a time")
        saveMonitor = created
        return created
    }

    public func readyToSave(
      frame: FrameAirplaneRemover,
      waitTime: TimeInterval = 10,
      completionClosure: @Sendable @escaping () async -> Void
    ) async {
        Task.detached {
            if await frame.savingState() == .savePending { return }
            
            Log.d("frame \(frame.frameIndex) added to purgatory")
            await frame.set(frameSavingState: .inPurgatory)
            // not in purgatory already
            // previous tasks are canceled inside here VVV
            await frame.startSaveTimerTask(waitTime: waitTime) {
                Log.d("frame \(frame.frameIndex) exiting purgatory")

                // only save if it is still in purgatory
                let savingState = await frame.savingState()
                if savingState == .inPurgatory {
                    try await self.saveNow(frame: frame, completionClosure: completionClosure)
                }
            }
        }
    }
    
    public func saveNow(
      frame: FrameAirplaneRemover,
      completionClosure: @Sendable @escaping () async -> Void
    ) async throws {
        // Read the config here, on the main actor, before detaching.
        let config = frame.configManager.config()
        let saveMonitor = monitor(concurrency: config.frameConcurrency)
        let memoryMonitor = self.memoryMonitor

        let writeFrame = self.writeFrame
        let previous = latestSaves[ObjectIdentifier(frame)]?.task
        saveNumber += 1
        let number = saveNumber

        let task = Task<Void, Error>.detached(priority: .high) {
            Log.d("frame \(frame.frameIndex) saveNow")
            await frame.set(frameSavingState: .savePending)
            // wait before taking a slot, which the earlier save may still need
            _ = await previous?.result
            try await saveMonitor.save() {
                await frame.set(frameSavingState: .saving)
                Log.d("frame \(frame.frameIndex) saveNow for real")

                // update values that may have been changed by the user in the gui

                // set number of aligned images.  Before the reservation is sized, since
                // it reads the count this sets.
                await frame.setNumberOfAlignedFrames()

                // finish() runs the same merge work MergeOp does — including creating
                // the aligned image if it is not on disk yet — but this path lives
                // outside the frame graph's OperationQueue, so nothing was charging it
                // to the MemoryMonitor.  That left up to `concurrency` full merge
                // pipelines running completely unaccounted for, concurrently with the
                // graph's own work.  Charge the same estimate MergeOp would, off this
                // frame's actual neighbour counts.
                let reservation = config.workingFrameBytes *
                  UInt64(config.effectiveMergeMemoryMultiplier(
                           alignedNeighbours: await frame.numberOfAlignedFrames,
                           staticNeighbours: await frame.getStaticNeighborFrames().count))

                var booked = false
                var succeeded = false
                await frame.saveWillReadEdits()
                do {
                    if reservation > 0 {
                        try await memoryMonitor.reserveOrCancel(bytes: reservation)
                        booked = true
                    }
                    try await writeFrame(frame)
                    succeeded = true
                } catch is CancellationError {
                    // Cancelled while parked for memory (nothing booked) or mid-save:
                    // skip the work, but the state is still reset below.
                    Log.d("frame \(frame.frameIndex) save cancelled")
                } catch {
                    Log.e("frame \(frame.frameIndex) frame save error: \(error)")
                    await StarWarnings.shared.post(
                      .frameFinishFailed(frameIndex: frame.frameIndex, reason: "\(error)"))
                }
                // Every throwing call above is inside the do/catch, so this is always
                // reached; release only what was booked.  (The detached task is not
                // stored, so a test cannot cancel it: covered by review.)
                if booked {
                    await memoryMonitor.release(bytes: reservation)
                }

                await frame.saveEnded(succeeded: succeeded)

                // An edit made during this save has queued the frame again (`.inPurgatory`, or
                // `.savePending` once its timer fired): leave that in place.
                let superseded = await self.saveEnded(of: frame, number: number)
                if await frame.savingState() == .saving {
                    await frame.set(frameSavingState: superseded ? .savePending : .notSaving)
                }
                await completionClosure()
            }
        }
        latestSaves[ObjectIdentifier(frame)] = (number, task)
    }

    /// Save, at once, every frame in `frames` whose save is still waiting for its timer, and return when they have all
    /// been written, so a close does not drop what the user changed in the last few seconds.  A frame already being
    /// saved is waited for, and saved again only if it was edited after that save read it.  With
    /// `includeUnqueuedEdits`, a frame that is changed but was never queued (an edit that closed the sequence before
    /// its save was queued) is saved too.
    /// Gives up after `timeout` rather than hold a close hostage to a save that never ends.
    public func flush(frames: [FrameAirplaneRemover],
                      includeUnqueuedEdits: Bool = false,
                      timeout: TimeInterval = 120) async
    {
        var waiting: [FrameAirplaneRemover] = []
        for frame in frames {
            switch await frame.savingState() {
            case .notSaving:
                guard includeUnqueuedEdits, await frame.hasChanges() else { continue }
                await frame.set(frameSavingState: .savePending)
                await beginSave(of: frame)
            case .inPurgatory:
                // Claimed before the frame's own timer can: that only saves a frame still in purgatory when it fires.
                await frame.set(frameSavingState: .savePending)
                await beginSave(of: frame)
            case .savePending, .saving:
                break
            }
            waiting.append(frame)
        }
        guard !waiting.isEmpty else { return }
        Log.i("FrameSaveQueue: waiting for \(waiting.count) frame(s) to finish saving")
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            // every frame is looked at again on each pass: one may be edited while another is waited for
            var unfinished: [Int] = []
            for frame in waiting {
                switch await frame.savingState() {
                case .notSaving:
                    // edited during the save, and not queued again yet
                    guard await frame.hasEditsSinceLastSave() else { continue }
                    await frame.set(frameSavingState: .savePending)
                    await beginSave(of: frame)
                case .inPurgatory:
                    await frame.set(frameSavingState: .savePending)
                    await beginSave(of: frame)
                case .savePending, .saving:
                    break
                }
                unfinished.append(frame.frameIndex)
            }
            if unfinished.isEmpty { return }
            if Date() > deadline {
                Log.e("FrameSaveQueue: gave up waiting for frame(s) \(unfinished) to finish saving")
                return
            }
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
        }
    }

    /// Before a render reads the finished frames: save every frame that holds an edit its image does not have yet, without
    /// waiting for its timer, and return once all are written.  `waiting` is told, whenever it changes, how many are left
    /// and how many there were.  Throws `UnsavedEditsError` if a save fails, or if the number left has not fallen for
    /// `stallTimeout`, and `CancellationError` if the caller is cancelled (the saves themselves carry on).
    public func saveEditsForRender(frames: [FrameAirplaneRemover],
                                   stallTimeout: TimeInterval = 600,
                                   waiting: @Sendable (_ left: Int, _ total: Int) async -> Void = { _, _ in }) async throws
    {
        var started = Set<ObjectIdentifier>()
        var fewest = Int.max
        var total = 0
        var reported = 0
        var deadline = Date()
        while true {
            try Task.checkCancellation()
            var left = 0
            var failed = 0
            for frame in frames {
                switch await frame.savingState() {
                case .notSaving:
                    guard await frame.hasUnwrittenEdits() else { continue }
                    // a save started here has read every edit and ended, and the edit is still not written
                    if started.contains(ObjectIdentifier(frame)), !(await frame.hasEditsSinceLastSave()) {
                        failed += 1
                        continue
                    }
                    fallthrough
                case .inPurgatory:
                    // claimed before the frame's own timer can, which only saves a frame still in purgatory
                    started.insert(ObjectIdentifier(frame))
                    await frame.set(frameSavingState: .savePending)
                    await beginSave(of: frame)
                case .savePending, .saving:
                    break
                }
                left += 1
            }
            if left == 0 {
                if failed > 0 { throw UnsavedEditsError(frameCount: failed) }
                return
            }
            total = max(total, left)
            if left != reported {
                reported = left
                await waiting(left, total)
            }
            if left < fewest {
                fewest = left
                deadline = Date().addingTimeInterval(stallTimeout)
            } else if Date() > deadline {
                Log.e("FrameSaveQueue: \(left) frame(s) stopped saving before a render")
                throw UnsavedEditsError(frameCount: left + failed)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func beginSave(of frame: FrameAirplaneRemover) async {
        do {
            try await saveNow(frame: frame) { }
        } catch {
            Log.e("FrameSaveQueue: could not save frame \(frame.frameIndex): \(error)")
            await frame.set(frameSavingState: .notSaving)
        }
    }

    public func frameSavingStateChanged(for frame: FrameAirplaneRemover,
                                        from oldState: FrameSavingState,
                                        to newState: FrameSavingState) 
    {

        switch newState {
        case .notSaving:
            switch oldState {
            case .notSaving:
                break
            case .inPurgatory:
                purgatoryCount -= 1
            case .savePending:
                pendingSavingCount -= 1
            case .saving:
                savingCount -= 1
            }
        case .inPurgatory:
            switch oldState {
            case .notSaving:
                purgatoryCount += 1
            case .inPurgatory:
                break
            case .savePending:
                purgatoryCount += 1
                pendingSavingCount -= 1
            case .saving:
                purgatoryCount += 1
                savingCount -= 1
            }
        case .savePending:
            switch oldState {
            case .notSaving:
                pendingSavingCount += 1
            case .inPurgatory:
                pendingSavingCount += 1
                purgatoryCount -= 1
            case .savePending:
                break
            case .saving:
                pendingSavingCount += 1
                savingCount -= 1
            }
        case .saving:
            switch oldState {
            case .notSaving:
                savingCount += 1
            case .inPurgatory:
                savingCount += 1
                purgatoryCount -= 1
            case .savePending:
                savingCount += 1
                pendingSavingCount -= 1
            case .saving:
                break
            }
        }
        Log.d("saving state changed")
    }
}

