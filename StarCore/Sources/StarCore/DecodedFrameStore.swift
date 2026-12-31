import Foundation
import StarCppBridge
import logging

/// Decodes each merge source once per merge op, however many merges inside the op ask for it.
/// A source is an original frame, or a neighbour's horizon mask on a moving camera.
///
/// `createAutoProcessedImage` runs a star-aligned build and then an earth-aligned build,
/// and each hands the same 9 neighbour *filenames* to the C++ merge, which decodes them
/// through the loader registered in `ImageCache.init`. Over a moving run that made every
/// original decode about 21 times. This sits behind that loader.
///
/// Entries exist only while pinned. An op pins the paths it is about to merge, and the
/// store keeps what the loader decodes for them until the last pin on that path goes. Any
/// concurrent op asking for the same path shares the entry. Paths nobody pinned decode
/// uncached, exactly as before, so nothing here can grow without a pin to account for it.
///
/// No extra memory is reserved for it: the pinning op's `MemoryMonitor` reservation
/// already covers the neighbours it would have decoded anyway.
///
/// Originals never change during a run, but horizon masks can: a repainted reference deletes
/// and re-detects them while another op may hold a pin. So a pinned entry remembers the
/// file's modification date and size from before its decode, and is decoded again when
/// either differs. Unpinned loads never stat.
public final class DecodedFrameStore: @unchecked Sendable {

    public static let shared = DecodedFrameStore()

    private final class Entry {
        var pins: Int
        var mat: MatWrapper?
        /// The file as it was before `mat` was decoded from it.
        var stamp: FileStamp?
        /// A decode in flight, so two merges asking at once wait for one read.
        var loading = false
        init(pins: Int) { self.pins = pins }
    }

    /// What tells a rewritten file from the one that was decoded. Nil for a missing file.
    private struct FileStamp: Equatable {
        let modified: Date?
        let size: Int

        init?(path: String) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            modified = attributes[.modificationDate] as? Date
            size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        }
    }

    private let condition = NSCondition()
    private var entries: [String: Entry] = [:]

    /// Distinct decodes performed through `load`, for tests and diagnostics.
    public private(set) var decodeCount = 0
    /// Every `load` call, and how many were answered from a pinned, already-decoded entry.
    public private(set) var loadCount = 0
    public private(set) var cacheHitCount = 0

    /// One line for the run's end-of-run log: how much decoding the merges did per frame.
    public func statsLine(frames: Int) -> String {
        condition.lock()
        defer { condition.unlock() }
        let perFrame = frames > 0 ? String(format: "%.2f", Double(decodeCount) / Double(frames)) : "n/a"
        return "DecodedFrameStore: \(loadCount) loads, \(cacheHitCount) served from pinned decodes, " +
               "\(decodeCount) decodes (\(perFrame) per frame over \(frames) frames)"
    }

    /// The actual decode. Replaceable so tests can count calls without real files.
    ///
    /// By default a read through `IOWork`, so a native thread inside a C++ merge takes one
    /// of its volume's streams for exactly as long as the read takes. This runs
    /// synchronously on that thread — see `StarCppBridge.ImageCache.setLoader` — so the
    /// gate is acquired blocking. It cannot deadlock: a stream is held only for the read,
    /// which waits on nothing else.
    nonisolated(unsafe) var decoder: @Sendable (String) -> MatWrapper? = { filename in
        IOWork.runBlocking(path: filename, bytes: DecodedFrameStore.fileSize(filename)) {
            MatWrapper.load(fromFilename: filename)
        }
    }

    static func fileSize(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.intValue ?? 0
    }

    init() {}

    /// A hold on a set of paths, released by `release()` or on deinit. Idempotent.
    public final class Pin: @unchecked Sendable {
        private let store: DecodedFrameStore
        private var paths: [String]
        private let lock = NSLock()

        fileprivate init(store: DecodedFrameStore, paths: [String]) {
            self.store = store
            self.paths = paths
        }

        public func release() {
            lock.lock()
            let held = paths
            paths = []
            lock.unlock()
            if !held.isEmpty { store.unpin(held) }
        }

        deinit { release() }
    }

    /// Keep what the loader decodes for `paths` until the returned pin is released.
    public func pin(_ paths: [String]) -> Pin {
        let unique = Array(Set(paths))
        condition.lock()
        for path in unique {
            if let entry = entries[path] {
                entry.pins += 1
            } else {
                entries[path] = Entry(pins: 1)
            }
        }
        condition.unlock()
        return Pin(store: self, paths: unique)
    }

    private func unpin(_ paths: [String]) {
        condition.lock()
        for path in paths {
            guard let entry = entries[path] else { continue }
            entry.pins -= 1
            if entry.pins <= 0 { entries[path] = nil }
        }
        condition.unlock()
    }

    /// The loader behind `image_cache_load`. Synchronous, on the calling native thread.
    public func load(_ filename: String) -> MatWrapper? {
        OriginalReadAhead.demanded(filename)
        // A frame that will not come is a failed load: the file is not there, or not to be trusted.
        guard waitForFrameIfExtracting(filename) else { return nil }
        condition.lock()
        loadCount += 1
        guard let entry = entries[filename] else {
            // Not pinned: decode uncached.
            condition.unlock()
            countDecode()
            return decoder(filename)
        }
        condition.unlock()
        let stamp = FileStamp(path: filename)

        condition.lock()
        while entry.loading { condition.wait() }
        if let mat = entry.mat, entry.stamp == stamp {
            cacheHitCount += 1
            condition.unlock()
            return mat
        }
        entry.loading = true
        condition.unlock()

        countDecode()
        let mat = decoder(filename)

        condition.lock()
        entry.loading = false
        // A failed decode is not cached: the next asker retries. Nor is an old decode kept.
        if let mat, !mat.isEmpty {
            entry.mat = mat
            entry.stamp = stamp
        } else {
            entry.mat = nil
        }
        condition.broadcast()
        condition.unlock()
        return mat
    }

    // MARK: frames that are still being extracted

    /// The sources whose frames the loader may be asked for before they exist (videos being extracted), by their folder.
    private let sourcesLock = NSLock()
    private var extractingSources: [String: FrameSource] = [:]

    /// Registers a source for the backstop below; `ImageSequence` does it for a source that is still extracting.
    public func register(source: FrameSource, folder: String) {
        sourcesLock.lock()
        extractingSources[folder] = source
        sourcesLock.unlock()
    }

    /// Forgets `source` for `folder`, when it is still the one registered there: a source registered for the folder since stays.
    public func unregister(source: FrameSource, folder: String) {
        sourcesLock.lock()
        defer { sourcesLock.unlock() }
        guard let current = extractingSources[folder], (current as AnyObject) === (source as AnyObject) else { return }
        extractingSources[folder] = nil
    }

    /// Whether a source is registered for `folder`, for tests.
    func hasSource(forFolder folder: String) -> Bool {
        sourcesLock.lock()
        defer { sourcesLock.unlock() }
        return extractingSources[folder] != nil
    }

    /// The loader is called by the C++ merge on a native thread, by filename.  A frame of a video that is still being extracted is
    /// waited for there (blocking, which is safe because this thread is never one of the cooperative pool's: see
    /// `waitUntilAvailableBlocking`).  The merge ops depend on `FrameAvailableOp`s, so this is a backstop for one that was missed.
    /// - Returns: false if the frame was waited for and will not arrive (extraction failed or was stopped).
    private func waitForFrameIfExtracting(_ filename: String) -> Bool {
        sourcesLock.lock()
        let folder = filename.pathDeletingLastComponent
        let source = extractingSources[folder]
        sourcesLock.unlock()
        guard let source else { return true }
        // The name says which frame: look it up rather than parse it.
        let count = source.frameCount
        guard let index = frameIndex(of: filename, in: source, count: count), !source.isAvailable(index) else { return true }
        OriginalWaitWarnings.warnOnce(frameIndex: index)
        source.prioritize([index], reason: .pipeline)
        do {
            try source.waitUntilAvailableBlocking(index)
        } catch {
            Log.w("not reading \(filename): frame \(index) will not be extracted (\(error.localizedDescription))")
            return false
        }
        return true
    }

    private func frameIndex(of filename: String, in source: FrameSource, count: Int) -> Int? {
        // Binary search is not possible on names; the number is in the name after "image_" for a video's frames.
        let base = filename.pathLastComponent.pathDeletingExtension
        guard base.hasPrefix("image_"), let number = Int(base.dropFirst("image_".count)) else { return nil }
        let index = number - 1
        guard index >= 0, index < count, source.path(forFrame: index) == filename else { return nil }
        return index
    }

    /// Whether a pin holds `path`, for tests.
    func isPinned(_ path: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return entries[path] != nil
    }

    /// Paths currently held, for tests.
    public var pinnedPathCount: Int {
        condition.lock()
        defer { condition.unlock() }
        return entries.count
    }

    private func countDecode() {
        condition.lock()
        decodeCount += 1
        condition.unlock()
    }
}
