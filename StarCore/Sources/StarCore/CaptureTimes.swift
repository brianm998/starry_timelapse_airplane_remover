import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// When each frame of a sequence was taken, for telling a long capture gap from a cloudy
/// one (`CaptureCadence.longUnmeasuredGaps`, which also decides whether to believe them).
enum CaptureTimes {

    /// Seconds by frame index.  The camera's own capture time when every file carries one,
    /// otherwise every file's modification time: the two clocks are never mixed.
    static func read(_ paths: [Int: String]) -> [Int: TimeInterval] {
        var captured: [Int: TimeInterval] = [:]
        for (index, path) in paths {
            guard let time = exifTime(path) else { break }
            captured[index] = time
        }
        if captured.count == paths.count { return captured }

        var modified: [Int: TimeInterval] = [:]
        for (index, path) in paths {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            if let date = attributes?[.modificationDate] as? Date {
                modified[index] = date.timeIntervalSince1970
            }
        }
        return modified
    }

    /// EXIF `DateTimeOriginal`, with its sub-seconds when recorded.  Read as if it were
    /// UTC: only differences between frames of one camera matter.
    static func exifTime(_ path: String) -> TimeInterval? {
        #if canImport(ImageIO)
        // the header only: nothing is decoded
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: text) else { return nil }
        var seconds = date.timeIntervalSince1970
        if let digits = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
           let fraction = Double("0." + digits.trimmingCharacters(in: .whitespaces))
        {
            seconds += fraction
        }
        return seconds
        #else
        return nil
        #endif
    }
}
