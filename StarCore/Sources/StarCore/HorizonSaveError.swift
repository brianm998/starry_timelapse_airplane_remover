import Foundation

/// A horizon the user made that did not reach the disk: a full, read-only or unplugged volume.
public struct HorizonSaveError: LocalizedError, CustomStringConvertible, Equatable {
    /// The file or folder that could not be written.
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public var errorDescription: String? { description }
    /// The daemon answers its client with `"\(error)"`, so this is the message the user reads.
    public var description: String { localized("ui.horizon_save_failed", path) }

    /// Writes a horizon mask, throwing when it is not on disk afterwards.
    public static func write(_ mask: PixelatedImage, to path: String) throws {
        guard mask.writeTIFFEncoding(toFilename: path) else { throw HorizonSaveError(path: path) }
    }
}
