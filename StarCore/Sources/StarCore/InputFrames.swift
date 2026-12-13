import Foundation

/// One input file as `ArtifactInputs.inputFrames` records it.
///
/// `size` and `mtime` (whole seconds since 1970, so filesystems with coarser timestamps
/// compare equal) are nil when the file is not there yet, as for a video frame still being
/// extracted.
public struct InputFrame: Codable, Sendable, Equatable {
    public let name: String
    public let size: Int64?
    public let mtime: Int64?

    public init(name: String, size: Int64? = nil, mtime: Int64? = nil) {
        self.name = name
        self.size = size
        self.mtime = mtime
    }
}

public enum InputFrames {
    /// One entry per frame of `sequence`, in frame order.
    public static func read(_ sequence: ImageSequence) async -> [InputFrame] {
        let filenames = await sequence.filenames
        let source = sequence.source
        return await NativeWork.run {
            var ret: [InputFrame] = []
            ret.reserveCapacity(filenames.count)
            for (i, path) in filenames.enumerated() {
                let name = removePath(fromString: path)
                var size: Int64? = nil
                var mtime: Int64? = nil
                if source.isAvailable(i),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: path) {
                    if let s = attrs[.size] as? NSNumber { size = s.int64Value }
                    if let d = attrs[.modificationDate] as? Date {
                        mtime = Int64(d.timeIntervalSince1970.rounded(.down))
                    }
                }
                ret.append(InputFrame(name: name, size: size, mtime: mtime))
            }
            return ret
        }
    }
}
