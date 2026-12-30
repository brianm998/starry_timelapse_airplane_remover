import Foundation
import logging
import StarCppBridge

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The blended star and earth reference of the clean methods that use outliers, saved once
/// (`<temp>/aligned-reference/<frame>/<horizon>.tif`, lossless 16 bit) when the outlier
/// subtraction first builds it, and read back when the frame is finished, in place of the two
/// full size aligned images and a second blend of them.
///
/// The file is named after the horizon mask it was blended across, so a mask that has changed
/// since finds nothing. What else it is made from, the homographies and the merge settings,
/// takes it away with the aligned images (`ImageAccessor.deleteImage`).
///
/// Not a `FrameViewMode`: no client shows it.
enum AlignedReferenceStore {

    static func directory(frameIndex: Int, config: Config) -> String {
        "\(config.tempOutputPath)/aligned-reference/\(frameIndex)"
    }

    static func path(frameIndex: Int, horizonMask: HorizonMask?, config: Config) -> String {
        "\(directory(frameIndex: frameIndex, config: config))/\(digest(of: horizonMask)).tif"
    }

    static func exists(frameIndex: Int, config: Config) -> Bool {
        let files = try? FileManager.default.contentsOfDirectory(
          atPath: directory(frameIndex: frameIndex, config: config))
        return files?.isEmpty == false
    }

    static func remove(frameIndex: Int, config: Config) {
        try? FileManager.default.removeItem(atPath: directory(frameIndex: frameIndex, config: config))
    }

    /// Nil when there is none, or it cannot be read.
    static func load(from path: String) async throws -> PixelatedImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return try await IOWork.runUnlessCancelled(path: path, bytes: 0) {
            MatWrapper.load(fromFilename: path).flatMap { PixelatedImage(mat: $0) }
        }
    }

    /// Written beside its name and then moved to it, so a run that stops half way leaves no
    /// file that reads as whole.
    static func save(_ image: PixelatedImage, to path: String) async throws {
        try ensureParentDirectoriesExist(for: path)
        let partial = path + ".partial.tif"
        let written = try await IOWork.runUnlessCancelled(path: path, bytes: image.byteCount) {
            guard image.writeCacheTIFF(toFilename: partial) else { return false }
            return rename(partial, path) == 0
        }
        if !written {
            try? FileManager.default.removeItem(atPath: partial)
            throw "could not write \(path)"
        }
    }

    /// FNV-1a over the mask's pixels: stable from one process to the next, unlike `Hasher`.
    private static func digest(of horizonMask: HorizonMask?) -> String {
        guard let horizonMask else { return "no-horizon" }
        var hash: UInt64 = 0xcbf29ce484222325
        func add(_ value: UInt64) { hash = (hash ^ value) &* 0x100000001b3 }
        switch horizonMask.image.imageData {
        case .eightBit(let buffer):
            let bytes = UnsafeRawBufferPointer(buffer)
            let words = bytes.count / 8
            for i in 0..<words { add(bytes.loadUnaligned(fromByteOffset: i*8, as: UInt64.self)) }
            for i in (words*8)..<bytes.count { add(UInt64(bytes[i])) }
        case .sixteenBit(let buffer):
            for value in buffer { add(UInt64(value)) }
        case .thirtyTwoBit(let buffer):
            for value in buffer { add(UInt64(bitPattern: Int64(value))) }
        }
        return String(hash, radix: 16)
    }
}

extension Config {
    /// Whether the clean methods that use outliers can finish a frame from the saved aligned
    /// reference. Not for 8 bit sources, where the finish blends the aligned images at 16 bits
    /// and the reference is blended at 8; nor with horizon detection on and earth alignment off,
    /// where the automatic image takes its ground from the original frame and the reference from
    /// the earth merge. Those keep the full size aligned images.
    var keepsAlignedReference: Bool {
        imageBitsPerComponent == 16 && (!horizonDetectionEnabled || allowEarthAlignment)
    }
}
