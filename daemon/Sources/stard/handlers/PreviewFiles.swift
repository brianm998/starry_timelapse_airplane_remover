import Foundation
import StarCore
import StarDaemonMessages
import logging

/// The on-disk previews a client is shown.  StarCore writes a frame's full-size image of each type
/// when it processes the frame, and makes the smaller preview from it the first time something
/// asks for one (the macOS app does the same through `PreviewOp`).
enum PreviewFiles {
    /// How much older a preview may be than the image it was made from before it counts as stale:
    /// both are written by the same save, one after the other.
    private static let staleAfter: TimeInterval = 2

    /// A reference to `frame`'s preview of `mode`, made first if it is missing, or if it is older than the
    /// full-size image of that type (which is rewritten in place whenever the frame is processed again or
    /// rendered after an edit, so a preview made before that would show the old picture).  `nil` when
    /// there is nothing to show yet, e.g. the type has not been processed.
    static func ref(for frame: FrameAirplaneRemover, mode: FrameViewMode, size: ImageDisplaySize = .preview) async -> Star_V1_ImageRef? {
        let frameIndex = frame.frameIndex
        guard let previewPath = frame.imageAccessor.nameForImage(frameIndex: frameIndex, ofType: mode, atSize: size) else {
            // Not every kind of image has a thumbnail; the preview is the next size up.
            return size == .thumbnail ? await ref(for: frame, mode: mode, size: .preview) : nil
        }
        if isStale(previewPath, madeFrom: frame.imageAccessor.nameForImage(frameIndex: frameIndex, ofType: mode, atSize: .original)) {
            Log.d("preview: frame \(frameIndex) mode \(mode) missing or out of date at \(previewPath) — generating on demand")
            // Through the frame graph's preview queue, which holds a memory reservation for the full-size frame each one loads: a grid
            // scrolled quickly asks for dozens at once, and made here directly they all decoded at the same moment.
            let unit = await frame.configManager.config().workingFrameBytes
            func make() async -> Bool {
                await PreviewGeneration.shared.make(imageAccessor: frame.imageAccessor, frameIndex: frameIndex, mode: mode, size: size,
                                                    workingFrameBytes: unit, urgency: .now)
            }
            // Stopping a run clears the queue this waits in, and with it this request, though nobody asked for that: ask again once.
            if await !make(), !Task.isCancelled, !FileManager.default.fileExists(atPath: previewPath) { _ = await make() }
        }
        guard FileManager.default.fileExists(atPath: previewPath) else { return nil }
        var ref = Star_V1_ImageRef()
        ref.path = previewPath
        ref.width = Int32(frame.width)
        ref.height = Int32(frame.height)
        ref.format = "jpg"
        return ref
    }

    /// An 8-bit JPEG copy of `frame`'s full-size image of `mode`, among the session's `copies`: what a client that cannot read the pipeline's own
    /// file (a 16-bit TIFF of tens of megapixels) shows when it is asked for the original size.  Made when missing or older than
    /// the image it copies, one at a time since each is a whole frame in memory; nil if the frame has no such image yet.  Only the
    /// most recently answered copies are kept (`FullSizeCopies`); one that was deleted is made again here.
    static func fullSizeRef(for frame: FrameAirplaneRemover, mode: FrameViewMode, copies: FullSizeCopies) async -> Star_V1_ImageRef? {
        let frameIndex = frame.frameIndex
        let source = frame.imageAccessor.nameForImage(frameIndex: frameIndex, ofType: mode, atSize: .original)
        guard let source, FileManager.default.fileExists(atPath: source) else { return nil }
        let path = "\(copies.directory)/frame_\(frameIndex)_\(mode).jpg"
        // Held from before the file is looked at until the answer is recorded, so no other request's answer deletes it meanwhile.
        await copies.hold(path)
        let ref = await fullSizeRef(for: frame, mode: mode, path: path, source: source)
        await copies.release(path, answered: ref != nil)
        return ref
    }

    private static func fullSizeRef(for frame: FrameAirplaneRemover, mode: FrameViewMode,
                                    path: String, source: String) async -> Star_V1_ImageRef? {
        let frameIndex = frame.frameIndex
        if isStale(path, madeFrom: source) {
            Log.d("preview: frame \(frameIndex) mode \(mode) full-size copy missing or out of date at \(path) — making it")
            let made = await FullSizeGate.shared.run {
                (try? await frame.imageAccessor.writeFullSizeDisplayCopy(frameIndex: frameIndex, ofType: mode, to: path)) ?? false
            }
            guard made == true else { return nil }
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var ref = Star_V1_ImageRef()
        ref.path = path
        ref.width = Int32(frame.width)
        ref.height = Int32(frame.height)
        ref.format = "jpg"
        return ref
    }

    /// Whether `frame`'s aligned image of `mode` has to be built before a preview of it can be made: it is one of the two the default mode
    /// does not write, it is not on disk, and the frame has the homographies to build it from.
    static func alignedImageNeedsBuilding(for frame: FrameAirplaneRemover, mode: FrameViewMode) async -> Bool {
        guard mode.isRecomputableCache,
              !frame.imageAccessor.imageExists(frameIndex: frame.frameIndex, ofType: mode, atSize: .original)
        else { return false }
        return await frame.canProduceAlignedImage(of: mode)
    }

    /// Builds the full-size aligned image of `mode` if it needs it (`alignedImageNeedsBuilding`), one at a time since each is a warp of
    /// the neighbours in memory, which is what the macOS gui does when the user opens an aligned view.  A failure leaves the image
    /// missing, and the preview that follows says so.
    static func buildAlignedImageIfNeeded(for frame: FrameAirplaneRemover, mode: FrameViewMode) async {
        guard await alignedImageNeedsBuilding(for: frame, mode: mode) else { return }
        Log.d("preview: frame \(frame.frameIndex) mode \(mode) not on disk — building it from the homographies")
        _ = await FullSizeGate.shared.run {
            do { try await frame.ensureFullSizeAlignedImage(of: mode) }
            catch { Log.w("preview: frame \(frame.frameIndex) could not build its \(mode) image: \(error)") }
        }
    }

    private static func isStale(_ previewPath: String, madeFrom originalPath: String?) -> Bool {
        guard let previewDate = modificationDate(previewPath) else { return true }
        guard let originalPath, let originalDate = modificationDate(originalPath) else {
            return false   // nothing it could be made from: keep what there is
        }
        return previewDate.addingTimeInterval(staleAfter) < originalDate
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

/// The full-size copies one session keeps on disk, under the user's home folder.  Each is several megabytes, and reviewing a
/// sequence zoomed in asks for one per frame and view mode, so only the `limit` most recently answered are kept.  The client
/// reads the path it is given straight away and asks again each time, so an older one going is not noticed.
actor FullSizeCopies {
    static let limit = 20

    nonisolated let directory: String

    /// The copies answered and not deleted since, the most recently answered last.
    private var answeredPaths: [String] = []
    /// How many requests are looking at, or writing, each path: none of these is deleted.
    private var held: [String: Int] = [:]

    init(directory: String) {
        self.directory = directory
    }

    func hold(_ path: String) {
        held[path, default: 0] += 1
    }

    /// Ends one `hold`, and deletes the oldest copies beyond `limit`: never `path` if it is being answered with, nor any
    /// still held.  One skipped for being held goes at a later release.
    func release(_ path: String, answered: Bool) {
        if let count = held[path] { held[path] = count > 1 ? count - 1 : nil }
        if answered {
            answeredPaths.removeAll { $0 == path }
            answeredPaths.append(path)
        }
        var index = 0
        while answeredPaths.count > Self.limit, index < answeredPaths.count {
            let oldest = answeredPaths[index]
            if held[oldest] != nil || (answered && oldest == path) {
                index += 1
            } else {
                try? FileManager.default.removeItem(atPath: oldest)
                answeredPaths.remove(at: index)
            }
        }
    }
}

/// Lets one full-size copy be made at a time: each loads a whole frame (hundreds of megabytes), and the client asks for them as the
/// user scrubs.
///
/// FIFO, and the slot is handed straight to the next waiter: on release `busy` stays true and the
/// waiter is resumed already holding it. (It used to clear `busy` and then resume the waiter, so a
/// new arrival that ran in between took the slot and the resumed waiter, having been told it was its
/// turn, ran alongside it: two whole frames at once.) A waiter that is cancelled while it waits
/// removes itself and gets `nil` back, and one cancelled before its turn comes is not run either:
/// the client has stopped wanting that copy, and making it would cost a whole frame decode.
actor FullSizeGate {
    static let shared = FullSizeGate()
    private var busy = false
    private struct Waiter { let id: Int; let continuation: CheckedContinuation<Bool, Never> }
    private var waiters: [Waiter] = []
    private var nextID = 0

    /// `nil` when the caller was cancelled before it got to run.
    func run<T: Sendable>(_ work: @Sendable () async -> T) async -> T? {
        guard await acquire() else { return nil }
        defer { release() }
        if Task.isCancelled { return nil }
        return await work()
    }

    /// True once the caller holds the slot; false if it was cancelled while waiting.
    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if !busy {
            busy = true
            return true
        }
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: Int) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(returning: false)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            // hand the slot over: `busy` stays true
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    /// For tests.
    var waitingCount: Int { waiters.count }
    var isBusy: Bool { busy }
}
