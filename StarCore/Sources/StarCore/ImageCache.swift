import Foundation
import logging
import StarCppBridge


public let imageCache = ImageCache()

final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T?) {
        self.value = value
    }
}


public actor ImageCache {

    // Weak cache (reference-count–driven eviction)
    private var cache: [String: WeakBox<MatWrapper>] = [:]

    // Strong in-flight loads (deduplication)
    private var inFlight: [String: SharedLoad] = [:]

    private var cacheHits: UInt = 0
    private var cacheMisses: UInt = 0
    private var imageLoadSuccess: UInt = 0
    private var imageLoadFailures: UInt = 0

    init() {
        // Register our loader with the C++ image cache
        // Through the decoded-frame store, so a merge op decodes each neighbour once for
        // both its star and earth builds.
        StarCppBridge.ImageCache.setLoader { filename in
            DecodedFrameStore.shared.load(filename)
        }
        // Same reasoning as the loader above: every client touches `imageCache`
        // before doing any real work, so this is where the GPU backend (if this
        // machine has one) gets registered with warpInto/medianImageFromMats,
        // once, for the whole process. A no-op on a machine GPUCapability says no
        // to — see GPUOps.swift.
        GPUOps.registerIfAvailable()
        StarWarning.installGPUMergeFailureWarning()
    }

    public func add(image: PixelatedImage, named filename: String) {
        cache[filename] = WeakBox(image.mat)
    }

    public func prepareUpdate() -> (UInt, UInt, [Int: Int]) {

        var imageSizeToCountMap: [Int:Int] = [:]
        for (key, weakRef) in cache {
            if let cachedMat = weakRef.value,
               let cachedImage = PixelatedImage(mat: cachedMat) {
                if let count = imageSizeToCountMap[cachedImage.byteCount] {
                    imageSizeToCountMap[cachedImage.byteCount] = count + 1
                } else {
                    imageSizeToCountMap[cachedImage.byteCount] = 1
                }
            } else {
                // weak ref in the cache was nil, remove TimeoutRef holder
                cache[key] = nil
            }
        }

        return (cacheHits, cacheMisses, imageSizeToCountMap)
    }
    
    public func loadImage(filename: String) async -> PixelatedImage? {

        OriginalReadAhead.demanded(filename)

        // 1️⃣ Weak cache hit
        if let box = cache[filename],
           let mat = box.value {

            cacheHits += 1
            return PixelatedImage(mat: mat)
        }

        // Clean up dead weak entry
        cache[filename] = nil

        // 2️⃣ In-flight deduplication.  A load every caller of which was cancelled may have
        // given up, so it is not joined: this caller starts another.
        if let load = inFlight[filename], load.join() {
            cacheMisses += 1
            if let mat = await load.value() {
                return PixelatedImage(mat: mat)
            } else {
                return nil
            }
        }

        cacheMisses += 1

        // 3️⃣ Start new load (strong ownership inside task)
        // Through `IOWork`: one of the volume's streams for the read, on a private queue
        // rather than a cooperative-pool thread (a decode blocks for as long as the disk
        // takes — 0.5s cold for 196MB, minutes on a saturated drive).
        let size = DecodedFrameStore.fileSize(filename)
        let task: Task<MatWrapper?, Never> =
          Task.detached(priority: .userInitiated) { [filename] in
              // nil too when cancelled while waiting for a stream: nothing is read
              try? await IOWork.runUnlessCancelled(path: filename, bytes: size) { () -> MatWrapper? in
                  if let mat = MatWrapper.load(fromFilename: filename),
                     !mat.isEmpty { mat }
                  else { nil }
              }
          }

        let load = SharedLoad(task)
        inFlight[filename] = load

        // 4️⃣ Await load
        let mat = await load.value()

        // 5️⃣ Commit result (weakly)
        if inFlight[filename] === load { inFlight[filename] = nil }

        if let mat {
            cache[filename] = WeakBox(mat)
            imageLoadSuccess += 1
            return PixelatedImage(mat: mat)
        } else {
            if !Task.isCancelled { imageLoadFailures += 1 }
            return nil
        }
    }

}

/// One read of a file, awaited by every caller that wants it meanwhile.  It is cancelled
/// only when all of them have been: until a stream is free, so that a Stop reads nothing.
private final class SharedLoad: @unchecked Sendable {
    private let task: Task<MatWrapper?, Never>
    private let lock = NSLock()
    private var waiting = 1
    private var abandoned = false

    /// For the caller that started `task`; the others `join()`.
    init(_ task: Task<MatWrapper?, Never>) { self.task = task }

    func join() -> Bool {
        lock.withLock {
            if !abandoned { waiting += 1 }
            return !abandoned
        }
    }

    /// Each caller's one wait.
    func value() async -> MatWrapper? {
        await withTaskCancellationHandler { await task.value } onCancel: { leave() }
    }

    private func leave() {
        let last = lock.withLock {
            waiting -= 1
            if waiting == 0 { abandoned = true }
            return abandoned
        }
        if last { task.cancel() }
    }
}
