import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Whether there is room for what a run is about to write, checked before it starts.
///
/// Running out of disk halfway through a long sequence is a bad failure even now that it is
/// reported: the frames written before it happened are fine, the ones after are missing, and
/// the user finds out an hour in. The information needed to see it coming is available in
/// advance and costs a `stat` per input file to gather.
///
/// The estimate has two terms. The output is written in the input's format, so the input's size
/// predicts it (and, for TIFF input, the intermediates too). The working files do **not** follow
/// the input format any more (decision 0872): every full-size intermediate in
/// `FrameViewMode.isLosslessIntermediate` is written as TIFF whatever the input was, and aligned
/// caches are uncompressed. One 12MP frame is ~2.4MB as a JPEG and ~72MB as a 16-bit RGB TIFF, so
/// input size alone lets a JPEG sequence pass the check and then fill the disk. The second term is
/// therefore sized by pixels: `frameCount × width × height × intermediateBytesPerPixel`.
public enum DiskSpaceCheck {

    /// Peak disk use over a run, as a multiple of the input sequence's size.
    ///
    /// Measured, not guessed: a 19-frame 4240×2832 sequence of 45.4MB produced 51.5MB of
    /// output (1.14×) and 135.7MB of temp working files (2.99×) — 4.13× in total. The temp
    /// directory is the larger half and is dominated by `auto-processed` and `aligned`, each
    /// roughly one full copy of the sequence, plus `keypoints` at about two thirds.
    ///
    /// Peak rather than final: temp is deleted when a run finishes cleanly, but it coexists
    /// with the output while the run is going, so the high-water mark is what has to fit.
    ///
    /// Rounded down to 4.0, because this is a threshold for a warning rather than a
    /// reservation, and the cost of a false alarm is a user being told to free space they did
    /// not strictly need.
    ///
    /// This is the floor for input that is already lossless (TIFF, PNG), where the input size
    /// really does predict the working files. See `estimatedPeakBytes` for the pixel term.
    public static let peakToInputRatio: Double = 4.0

    /// Output size as a multiple of the input's, from the same 19-frame measurement as
    /// `peakToInputRatio` (51.5MB out of 45.4MB in). Re-measured 2026-12-11 on a7sii_10 (see
    /// `intermediateBytesPerPixel`): 0.88× selective, 0.81× automatic. The older, larger figure is
    /// kept: it only raises a warning threshold, and the shared vector pins it.
    public static let outputToInputRatio: Double = 1.14

    /// Bytes of working files per input pixel, once the intermediates are lossless TIFFs (0872).
    ///
    /// Measured 2026-12-11 on a7sii_10 (19 JPEG frames of 4240×2832, 45,436 KB in; 228,145,920
    /// pixels), release cli with `--keep-temp-files`, GPU merge off. With `--keep-temp-files` the
    /// final temp size is the high-water mark, since nothing in temp is deleted mid-run.
    ///   - selective: temp 1,398,216 KB (6.28 bytes/pixel), output 40,128 KB (0.88× input).
    ///   - automatic: temp   50,452 KB (0.23 bytes/pixel), output 36,760 KB (0.81× input).
    /// The larger run, rounded up to one decimal, is 6.3. That is a high-water figure for the
    /// heaviest method (selective writes every aligned/subtracted/mask TIFF), so it errs towards
    /// warning.
    public static let intermediateBytesPerPixel: Double = 6.3

    /// The high-water mark of a run: the larger of the input-ratio estimate and the output plus
    /// the pixel-sized working files. A frame count, width or height of 0 or less means the size
    /// is not known, and gives the plain input-ratio estimate, so not knowing never lowers it.
    public static func estimatedPeakBytes(inputBytes: UInt64, frameCount: Int = 0,
                                          width: Int = 0, height: Int = 0) -> UInt64 {
        let byInput = Double(inputBytes) * peakToInputRatio
        var peak = byInput
        if frameCount > 0, width > 0, height > 0 {
            let pixels = Double(frameCount) * Double(width) * Double(height)
            peak = max(byInput,
                       Double(inputBytes) * outputToInputRatio + pixels * intermediateBytesPerPixel)
        }
        if peak >= Double(UInt64.max) { return UInt64.max }
        return UInt64(peak)
    }

    /// The result of comparing an estimate against what is free.
    public struct Estimate: Sendable, Equatable {
        /// Total size of the input sequence's files.
        public let inputBytes: UInt64
        /// `estimatedPeakBytes(...)` — the high-water mark this run is expected to need.
        public let estimatedPeakBytes: UInt64
        /// What the output volume reports as free.
        public let availableBytes: UInt64

        public var fits: Bool { availableBytes >= estimatedPeakBytes }

        /// How much more would be needed, zero when it fits.
        public var shortfallBytes: UInt64 {
            fits ? 0 : estimatedPeakBytes - availableBytes
        }
    }

    public static func estimate(inputBytes: UInt64, availableBytes: UInt64,
                                frameCount: Int = 0, width: Int = 0, height: Int = 0) -> Estimate {
        Estimate(inputBytes: inputBytes,
                 estimatedPeakBytes: estimatedPeakBytes(inputBytes: inputBytes, frameCount: frameCount,
                                                        width: width, height: height),
                 availableBytes: availableBytes)
    }

    // MARK: - Probing

    /// Total size of the given files. Files that cannot be stat'd contribute nothing.
    public static func totalSize(ofFiles paths: [String]) -> UInt64 {
        var total: UInt64 = 0
        for path in paths {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? NSNumber
            else { continue }
            total += size.uint64Value
        }
        return total
    }

    /// Total size of the image files directly in `directory`, which is what a run's output and working files are sized by
    /// (the same set the desktop client counts).  Zero when the folder cannot be listed.
    public static func sequenceInputBytes(inDirectory directory: String) -> UInt64 {
        totalSize(ofFiles: sequenceImagePaths(inDirectory: directory))
    }

    /// The image files directly in `directory`, sorted by name: what `sequenceInputBytes` adds up, so a
    /// client can count them and read the first one's size.
    public static func sequenceImagePaths(inDirectory directory: String) -> [String] {
        let imageExtensions: Set<String> = ["jpg", "jpeg", "tif", "tiff", "png"]
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return names
          .filter { imageExtensions.contains($0.pathFileExtension.lowercased()) }
          .sorted()
          .map { "\(directory)/\($0)" }
    }

    /// Free space on the volume holding `path`, or nil if it cannot be determined.
    ///
    /// Walks up to the nearest existing ancestor first: the output directory usually does not
    /// exist yet when this runs, and asking about a path that is not there returns nothing.
    ///
    /// Prefers `volumeAvailableCapacityForImportantUsage`, which on Darwin is the honest
    /// number — it accounts for purgeable space the system would reclaim for a real write,
    /// whereas the plain capacity key under-reports. That key is Darwin-only, so the plain
    /// one is the fallback everywhere else.
    public static func availableBytes(forPath path: String) -> UInt64? {
        availableBytes(forPath: path) { url, capacity in
            switch capacity {
            case .importantUsage:
                #if canImport(Darwin)
                return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                  .volumeAvailableCapacityForImportantUsage
                #else
                return nil
                #endif
            case .available:
                return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
                  .volumeAvailableCapacity.map { Int64($0) }
            case .total:
                return (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?
                  .volumeTotalCapacity.map { Int64($0) }
            }
        }
    }

    /// The volume capacities `availableBytes` reads.
    enum VolumeCapacity { case importantUsage, available, total }

    /// `availableBytes(forPath:)` with the capacity reader injected, so a test can make a volume
    /// report 0 free.
    ///
    /// A volume that reports 0 free while its total capacity is known is full, which is an
    /// answer (and a warning); only a volume that tells nothing at all gives nil.
    static func availableBytes(forPath path: String,
                               reader: (URL, VolumeCapacity) -> Int64?) -> UInt64? {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            // deletingLastPathComponent on "/" returns "/", so this would spin forever.
            if parent.path == url.path { break }
            url = parent
        }

        if let important = reader(url, .importantUsage), important > 0 {
            return UInt64(important)
        }
        if let available = reader(url, .available), available > 0 {
            return UInt64(available)
        }
        if let total = reader(url, .total), total > 0 {
            return 0
        }
        return nil
    }

    // MARK: - The check

    private static func gb(_ bytes: UInt64) -> String { bytes.humanReadableBytes }

    /// Estimate what this run needs against what the output volume has, and warn if it does
    /// not obviously fit.
    ///
    /// A warning and not a refusal. The ratio is an average over one measured sequence, the
    /// input may compress differently, and the user may be about to free space or may simply
    /// know better. Refusing to start on the strength of an estimate would be worse than the
    /// problem — but saying nothing is how a run gets an hour in and then cannot write.
    ///
    /// - Returns: the estimate, or nil when free space could not be determined at all.
    @discardableResult
    public static func check(inputFiles: [String], outputPath: String,
                             width: Int = 0, height: Int = 0) async -> Estimate? {
        let inputBytes = totalSize(ofFiles: inputFiles)
        guard inputBytes > 0 else { return nil }

        guard let availableBytes = availableBytes(forPath: outputPath) else {
            Log.d("could not determine free space for \(outputPath), skipping the disk check")
            return nil
        }

        let estimate = estimate(inputBytes: inputBytes, availableBytes: availableBytes,
                                frameCount: inputFiles.count, width: width, height: height)

        Log.i("disk space: input \(gb(inputBytes)), " +
              "estimated peak \(gb(estimate.estimatedPeakBytes)), " +
              "available \(gb(availableBytes))")

        if !estimate.fits {
            await StarWarnings.shared.post(StarWarning(
              kind: .lowDiskSpace,
              severity: .critical,
              message: localized("warning.low_disk_space.message",
                                 gb(estimate.estimatedPeakBytes),
                                 gb(availableBytes)),
              suggestion: localized("warning.low_disk_space.suggestion",
                                    gb(estimate.shortfallBytes))
            ))
        }

        return estimate
    }
}
