import Foundation

/// Outlier groups are keyed by a `UInt16` id (in memory and in `outliers.bin` / `dust.bin`), and
/// id 0 is never handed out, so a frame can hold at most 65,534 of them.  Blob ids are `Int32`
/// and `compactBlobIds` renumbers them without a limit, so a crowded frame has to be cut down
/// before its blobs are promoted, or every blob past the limit would share one id.
public enum BlobIdLimit {
    public static let maxGroups = 65_534

    /// Returns `blobMap` unchanged when it fits.  Otherwise keeps the `maxGroups` largest blobs
    /// (ties: lower id first, so the result is deterministic), renumbers them 1...maxGroups in
    /// ascending old-id order, and says how many were dropped.
    public static func cap(_ blobMap: [Int32: Blob]) async -> (kept: [Int32: Blob], dropped: Int) {
        if blobMap.count <= maxGroups { return (blobMap, 0) }
        var entries: [(id: Int32, size: Int, blob: Blob)] = []
        entries.reserveCapacity(blobMap.count)
        for (id, blob) in blobMap {
            entries.append((id, await blob.size(), blob))
        }
        entries.sort { $0.size != $1.size ? $0.size > $1.size : $0.id < $1.id }
        var keptEntries = Array(entries.prefix(maxGroups))
        keptEntries.sort { $0.id < $1.id }
        var kept: [Int32: Blob] = [:]
        kept.reserveCapacity(maxGroups)
        for (index, entry) in keptEntries.enumerated() {
            let newID = Int32(index + 1)
            entry.blob.id = newID
            kept[newID] = entry.blob
        }
        return (kept, entries.count - keptEntries.count)
    }
}
