import Foundation
import StarCppBridge
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// What the user did in the horizon painter before the mask they saved: the area they painted
/// and the first mask star computed from it, before any correction.  Both clients hand this
/// over with the save; a horizon submission carries it, so that the corpus can measure where
/// star was wrong and not only what the right answer is.
///
/// Every array has one entry per column of the view the mask was painted in, in that view's
/// coordinates (`saveHorizonReferenceMask`'s `paintedYPerColumn` space); nil is a column with
/// no value.
public struct HorizonPaintInteraction: Sendable, Equatable {
    /// The first horizon: detected within the band, or the one the painter was opened with.
    public let firstHorizonY: [Int?]
    /// The painted band's top per column; nil when there was no band painting.
    public let bandTopY: [Int?]?
    /// The painted band's bottom per column; nil when there was no band painting.
    public let bandBottomY: [Int?]?

    public init(firstHorizonY: [Int?], bandTopY: [Int?]? = nil, bandBottomY: [Int?]? = nil) {
        self.firstHorizonY = firstHorizonY
        self.bandTopY = bandTopY
        self.bandBottomY = bandBottomY
    }
}

/// The interaction records of a sequence's painted frames, in
/// `horizonReference/.interaction/<the frame's reference file name>/`:
///
///     record.json   the method and the star version
///     first.tif     the first mask, image sized, 8 bit, white = sky
///     band.tif      the painted band, image sized, 8 bit, white = painted (only with a band)
///
/// The folder's leading dot matters: anything else beside `reference.tiff` marks a stationary
/// sequence as painted (`HorizonAutomaticMask.staticReferenceIsPainted`).
enum HorizonInteractionStore {

    static let folderName = ".interaction"
    static let recordName = "record.json"
    static let firstName = "first.tif"
    static let bandName = "band.tif"
    static let maxVersionLength = 100

    enum Method: String, Codable, Sendable {
        /// The combined detector, run within the user's painted band.
        case combinedBand = "combined-band"
        /// A horizon star already had, with no band painted.
        case automatic
    }

    struct Record: Codable, Sendable, Equatable {
        let method: Method
        let starVersion: String

        enum CodingKeys: String, CodingKey {
            case method
            case starVersion = "star_version"
        }
    }

    static func directory(referenceDir: URL, frameFileName: String) -> URL {
        referenceDir.appendingPathComponent(folderName).appendingPathComponent(frameFileName)
    }

    /// The record in `directory`, nil when there is none or it cannot be used.
    static func record(in directory: URL) -> Record? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(recordName)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              !record.starVersion.isEmpty, record.starVersion.count <= maxVersionLength
        else { return nil }
        return record
    }

    static func delete(in directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do { try FileManager.default.removeItem(at: directory) }
        catch { Log.w("could not delete \(directory.path): \(error)") }
    }

    /// Replace what `directory` holds with `interaction`, painted in a view of
    /// `viewWidth` x `viewHeight` over an image of `width` x `height`.  A failure is only
    /// logged, and leaves no record: saving a horizon must not depend on this.
    static func write(_ interaction: HorizonPaintInteraction, to directory: URL,
                      viewWidth: Int, viewHeight: Int, width: Int, height: Int)
    {
        delete(in: directory)
        let band: (top: [Int?], bottom: [Int?])?
        switch (interaction.bandTopY, interaction.bandBottomY) {
        case let (top?, bottom?): band = (top, bottom)
        default: band = nil
        }
        let lengths = [interaction.firstHorizonY.count]
          + (band.map { [$0.top.count, $0.bottom.count] } ?? [])
        guard viewWidth > 0, viewHeight > 0, lengths.allSatisfy({ $0 == viewWidth }),
              interaction.firstHorizonY.contains(where: { $0 != nil })
        else {
            Log.w("not keeping a horizon interaction of \(lengths) columns for a view "
                    + "\(viewWidth)x\(viewHeight)")
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            guard let first = binaryMask(yPerColumn: interaction.firstHorizonY,
                                         viewWidth: viewWidth, viewHeight: viewHeight,
                                         width: width, height: height),
                  first.writeTIFFEncoding(
                    toFilename: directory.appendingPathComponent(firstName).path)
            else { throw "could not write \(firstName)" }
            if let band {
                guard let image = bandMask(top: band.top, bottom: band.bottom,
                                           viewHeight: viewHeight, width: width, height: height),
                      image.writeTIFFEncoding(
                        toFilename: directory.appendingPathComponent(bandName).path)
                else { throw "could not write \(bandName)" }
            }
            // last, so that a record is only ever found beside its masks
            let record = Record(method: band == nil ? .automatic : .combinedBand,
                                starVersion: Config.latestVersion)
            try JSONEncoder().encode(record)
              .write(to: directory.appendingPathComponent(recordName), options: .atomic)
        } catch {
            Log.w("could not keep the horizon interaction in \(directory.path): \(error)")
            delete(in: directory)
        }
    }

    /// A horizon painted in view coordinates as a binary mask of the image's size: sky above
    /// each column's row.  Rows are scaled, and columns between painted ones interpolated.
    static func binaryMask(yPerColumn: [Int?], viewWidth: Int, viewHeight: Int,
                           width: Int, height: Int) -> PixelatedImage?
    {
        let scaleX = Double(width) / Double(viewWidth)
        let scaleY = Double(height) / Double(viewHeight)

        var scaledY = [Int?](repeating: nil, count: width)
        for ix in 0..<width {
            // Map image column back to nearest painted column.
            let vx = Int((Double(ix) / scaleX).rounded())
            let paintedCol = min(max(vx, 0), yPerColumn.count - 1)
            if let vy = yPerColumn[paintedCol] {
                scaledY[ix] = Int((Double(vy) * scaleY).rounded())
            }
        }

        // Linear-interpolate gaps between painted columns.
        var lastValidIdx: Int? = nil
        var lastValidY:   Int  = 0
        for ix in 0..<width {
            if let y = scaledY[ix] {
                if let prev = lastValidIdx, prev < ix - 1 {
                    let span = ix - prev
                    for gap in (prev + 1)..<ix {
                        let t = Double(gap - prev) / Double(span)
                        scaledY[gap] = Int((Double(lastValidY) * (1 - t) + Double(y) * t).rounded())
                    }
                }
                lastValidIdx = ix
                lastValidY   = y
            }
        }

        return PixelatedImage(mat: PixelatedImageBridge.binaryHorizonMask(
          width: Int32(width), height: Int32(height), horizonY: scaledY))
    }

    /// The painted band as an image-sized mask: white from top to bottom in each painted
    /// column, nothing filled in where the user painted nothing.
    private static func bandMask(top: [Int?], bottom: [Int?], viewHeight: Int,
                                 width: Int, height: Int) -> PixelatedImage?
    {
        let scaleX = Double(width) / Double(top.count)
        let scaleY = Double(height) / Double(viewHeight)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for ix in 0..<width {
            let col = min(max(Int((Double(ix) / scaleX).rounded()), 0), top.count - 1)
            guard let t = top[col], let b = bottom[col] else { continue }
            let first = max(0, Int((Double(t) * scaleY).rounded()))
            let last = min(height - 1, Int((Double(b) * scaleY).rounded()))
            guard first <= last else { continue }
            for y in first...last { pixels[y * width + ix] = 255 }
        }
        return pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return PixelatedImage(mat: MatWrapper(
              width: width, height: height,
              cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
              bytesPerRow: width, data: base, takeOwnership: true))
        }
    }
}
