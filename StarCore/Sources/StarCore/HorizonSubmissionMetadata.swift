import Foundation

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Finds location metadata in the image files a horizon submission is made from, and takes it
/// out of a JPEG without touching the image data.  The format is read from the first bytes,
/// never from the file name.
///
/// Every doubt counts as location: a file that cannot be parsed to the end is cleaned.
enum HorizonSubmissionMetadata {

    enum Format: Equatable, Sendable {
        case jpeg, tiff, png
    }

    static func format(of data: Data) -> Format? {
        let head = [UInt8](data.prefix(8))
        if head.starts(with: [0xFF, 0xD8]) { return .jpeg }
        if head.starts(with: [0x49, 0x49, 42, 0]) || head.starts(with: [0x4D, 0x4D, 0, 42])
             || head.starts(with: [0x49, 0x49, 43, 0]) || head.starts(with: [0x4D, 0x4D, 0, 43])
        { return .tiff }
        if head.starts(with: pngSignature) { return .png }
        return nil
    }

    static func carriesLocation(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        switch format(of: data) {
        case .jpeg: return jpegCarriesLocation(bytes)
        case .tiff: return tiffCarriesLocation(bytes[...])
        case .png: return pngCarriesLocation(bytes)
        case nil: return true
        }
    }

    // MARK: - JPEG

    /// The JPEG without its Exif, XMP, Photoshop, multi-picture and comment segments, ending
    /// at its end-of-image marker.  Every other segment and all scan data are kept byte for
    /// byte.  Nil when the file cannot be parsed.
    static func strippedJPEG(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard let jpeg = parseJPEG(bytes) else { return nil }
        var out = Data(capacity: bytes.count)
        out.append(contentsOf: [0xFF, 0xD8])
        for part in jpeg.parts {
            if case .segment(let marker, let payload) = part.kind {
                if marker == 0xE1 || marker == 0xED || marker == 0xFE { continue }
                if marker == 0xE2 && bytes[payload].starts(with: Array("MPF\0".utf8)) { continue }
            }
            out.append(contentsOf: bytes[part.range])
        }
        return out
    }

    private struct JPEGPart {
        enum Kind {
            case segment(marker: UInt8, payload: Range<Int>)
            case other
        }
        let kind: Kind
        let range: Range<Int>
    }

    private struct JPEG {
        /// Everything after the start-of-image marker up to and including end-of-image.
        var parts: [JPEGPart]
        /// The first byte after the end-of-image marker.
        var end: Int
    }

    private static func parseJPEG(_ b: [UInt8]) -> JPEG? {
        guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var parts: [JPEGPart] = []
        var i = 2
        while i + 1 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }     // fill byte
            if marker == 0xD9 {
                parts.append(JPEGPart(kind: .other, range: i..<(i + 2)))
                return JPEG(parts: parts, end: i + 2)
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) {
                parts.append(JPEGPart(kind: .other, range: i..<(i + 2)))
                i += 2
                continue
            }
            guard marker != 0x00, marker != 0xD8, i + 3 < b.count else { return nil }
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard length >= 2, i + 2 + length <= b.count else { return nil }
            let next = i + 2 + length
            parts.append(JPEGPart(kind: .segment(marker: marker, payload: (i + 4)..<next),
                                  range: i..<next))
            i = next
            if marker == 0xDA {
                // entropy coded data runs to the next marker that is not stuffing or a restart
                var j = i
                while j + 1 < b.count {
                    if b[j] == 0xFF {
                        let m = b[j + 1]
                        if m != 0x00 && m != 0xFF && !(0xD0...0xD7).contains(m) { break }
                    }
                    j += 1
                }
                guard j + 1 < b.count else { return nil }
                parts.append(JPEGPart(kind: .other, range: i..<j))
                i = j
            }
        }
        return nil
    }

    private static func jpegCarriesLocation(_ b: [UInt8]) -> Bool {
        guard let jpeg = parseJPEG(b) else { return true }
        let exif = Array("Exif\0\0".utf8)
        let xmp = Array("http://ns.adobe.com/".utf8)
        // extended XMP is split over segments, so its text is searched joined up
        var xmpText: [UInt8] = []
        for part in jpeg.parts {
            guard case .segment(let marker, let range) = part.kind else { continue }
            let payload = b[range]
            switch marker {
            case 0xE1:
                if payload.starts(with: exif) {
                    if tiffCarriesLocation(payload.dropFirst(exif.count)) { return true }
                } else if payload.starts(with: xmp) {
                    // an extension segment: namespace, 32 byte digest, two lengths
                    let name = payload.firstIndex(of: 0).map { $0 + 1 } ?? payload.endIndex
                    let isExtension = contains(b[payload.startIndex..<name], "extension")
                    xmpText += b[min(range.upperBound, name + (isExtension ? 40 : 0))..<range.upperBound]
                } else if mentionsLocation(payload) {
                    return true
                }
            case 0xED:
                if mentionsLocation(payload) || contains(payload, "Exif") { return true }
            case 0xFE:
                if mentionsLocation(payload) { return true }
            default:
                break
            }
        }
        if mentionsLocation(xmpText[...]) { return true }
        // secondary images and motion-photo videos carry their own metadata
        let trailer = b[jpeg.end...]
        if contains(trailer, "Exif\0\0") || contains(trailer, "ftyp") { return true }
        return contains(trailer, "http://ns.adobe.com/") && mentionsLocation(trailer)
    }

    // MARK: - TIFF

    private static let gpsIFDTag = 0x8825
    /// SubIFDs and the Exif IFD.
    private static let childIFDTags: Set<Int> = [0x014A, 0x8769]
    /// XMP, IPTC and Photoshop blocks.
    private static let textTags: Set<Int> = [700, 33723, 34377]

    /// `tiff` is a whole TIFF file, or the TIFF structure inside an Exif block.
    private static func tiffCarriesLocation(_ tiff: ArraySlice<UInt8>) -> Bool {
        let base = tiff.startIndex
        let count = tiff.count
        guard count >= 8 else { return true }
        let little = tiff[base] == 0x49 && tiff[base + 1] == 0x49
        guard little || (tiff[base] == 0x4D && tiff[base + 1] == 0x4D) else { return true }

        func read(_ offset: Int, _ size: Int) -> Int? {
            guard offset >= 0, offset <= count - size else { return nil }
            var value = 0
            for k in 0..<size {
                value |= Int(tiff[base + offset + k]) << (8 * (little ? k : size - 1 - k))
            }
            return value
        }
        // 43 is BigTIFF, which is not parsed
        guard read(2, 2) == 42, let first = read(4, 4) else { return true }

        var pending = [first]
        var seen = Set<Int>()
        while let ifd = pending.popLast() {
            if ifd == 0 || !seen.insert(ifd).inserted { continue }
            guard seen.count <= 1000, let entries = read(ifd, 2) else { return true }
            for e in 0..<entries {
                let at = ifd + 2 + 12 * e
                guard let tag = read(at, 2), let type = read(at + 2, 2),
                      let values = read(at + 4, 4), let value = read(at + 8, 4)
                else { return true }
                if tag == gpsIFDTag { return true }
                if childIFDTags.contains(tag) {
                    if values == 1 {
                        pending.append(value)
                    } else {
                        guard values <= 1000 else { return true }
                        for k in 0..<values {
                            guard let child = read(value + 4 * k, 4) else { return true }
                            pending.append(child)
                        }
                    }
                }
                if textTags.contains(tag) {
                    let width = type == 3 ? 2 : (type == 4 ? 4 : 1)
                    let length = values * width
                    let start = length <= 4 ? at + 8 : value
                    guard start >= 0, length <= count, start <= count - length else { return true }
                    if mentionsLocation(tiff[(base + start)..<(base + start + length)]) { return true }
                }
            }
            guard let next = read(ifd + 2 + 12 * entries, 4) else { return true }
            pending.append(next)
        }
        return false
    }

    // MARK: - PNG

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static func pngCarriesLocation(_ b: [UInt8]) -> Bool {
        var i = pngSignature.count
        while i + 12 <= b.count {
            let length = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard length <= b.count - i - 12 else { return true }
            let type = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            let data = b[(i + 8)..<(i + 8 + length)]
            switch type {
            case "IEND":
                return i + 12 + length != b.count
            case "eXIf":
                if tiffCarriesLocation(data) { return true }
            case "zTXt":
                return true
            case "tEXt":
                if mentionsLocation(data) || contains(data, "Raw profile type") { return true }
            case "iTXt":
                // keyword, NUL, compression flag
                guard let nul = data.firstIndex(of: 0), nul + 1 < data.endIndex else { return true }
                if data[nul + 1] != 0 || mentionsLocation(data)
                     || contains(data, "Raw profile type") { return true }
            default:
                break
            }
            i += 12 + length
        }
        return true
    }

    // MARK: - Searching

    /// "GPS" in ASCII or UTF-16.
    private static func mentionsLocation(_ bytes: ArraySlice<UInt8>) -> Bool {
        contains(bytes, "GPS") || contains(bytes, "G\0P\0S")
    }

    private static func contains(_ bytes: ArraySlice<UInt8>, _ text: String) -> Bool {
        let needle = Array(text.utf8)
        guard let first = needle.first, bytes.count >= needle.count else { return false }
        var i = bytes.startIndex
        let last = bytes.endIndex - needle.count
        while i <= last {
            if bytes[i] == first && bytes[i..<(i + needle.count)].elementsEqual(needle) { return true }
            i += 1
        }
        return false
    }
}
