import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The colour profile and EXIF of an input frame, carried into the output frame made from it.
///
/// `cv::imread` and `cv::imwrite` handle pixels only.  This reads the metadata from the input
/// TIFF or JPEG and puts it into an already written output file without touching its image data.
/// Colours are not converted: the pixels stay in the input's colour space, which is what the
/// profile describes.  Anything damaged is left out with a log line.
struct OutputMetadata: Sendable {

    /// The ICC profile, already checked against the output's channel count.
    var icc: [UInt8]?
    /// From a TIFF source: fields for the output's first directory.
    var fields: [Field] = []
    var exifFields: [Field] = []
    var interopFields: [Field] = []
    var gpsFields: [Field] = []
    /// From a JPEG source: the TIFF structure inside its Exif segment, without its thumbnail.
    var jpegExif: [UInt8]?

    /// A directory entry.  `value` is little-endian whatever the source was.
    struct Field: Sendable {
        var tag: Int
        var type: Int
        var count: Int
        var value: [UInt8]
    }

    var isEmpty: Bool {
        icc == nil && jpegExif == nil && fields.isEmpty && exifFields.isEmpty && gpsFields.isEmpty
    }

    // MARK: - Writing a frame

    /// Writes `image` to `filename` with the metadata of the frame at `sourcePath`.  With
    /// anything to carry, the file is finished under a temporary name and then renamed, so
    /// that no reader (nor a hard link made afterwards) sees it without.
    static func write(_ image: PixelatedImage,
                      to filename: String,
                      sourcePath: String?,
                      jpegQuality: Int) -> Bool
    {
        let metadata = sourcePath.flatMap { read(sourcePath: $0, channels: image.componentsPerPixel) }
        guard let metadata else {
            return image.writeTIFFEncoding(toFilename: filename, jpegQuality: jpegQuality)
        }
        let temporary = uniqueTemporaryPath(beside: filename)
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        guard image.writeTIFFEncoding(toFilename: temporary, jpegQuality: jpegQuality),
              metadata.embed(intoFile: temporary)
        else { return false }
        do {
            try renameReplacingDestination(from: temporary, to: filename)
        } catch {
            Log.e("cannot move \(temporary) to \(filename): \(error)")
            return false
        }
        return true
    }

    // MARK: - Reading

    private static let iccTag = 34675
    private static let exifIFDTag = 34665
    private static let gpsIFDTag = 34853
    private static let interopIFDTag = 0xA005
    private static let makerNoteTag = 0x927C
    private static let orientationTag = 274
    /// PixelXDimension and PixelYDimension, wrong once a TIFF's orientation turned the pixels.
    private static let pixelDimensionTags: Set<Int> = [0xA002, 0xA003]
    /// Descriptive tags of a TIFF's first directory.  Orientation is not one: OpenCV applies
    /// it to the pixels when it reads a TIFF.
    private static let copiedTags: Set<Int> = [270, 271, 272, 282, 283, 296, 305, 306, 315, 33432]

    private static let exifHeader = Array("Exif\0\0".utf8)
    private static let iccHeader = Array("ICC_PROFILE\0".utf8)

    /// No single value star copies is near this; a larger claim is damage.
    private static let maxValueBytes = 32 << 20

    /// Nil when there is nothing to carry.
    static func read(sourcePath: String, channels: Int) -> OutputMetadata? {
        guard let handle = FileHandle(forReadingAtPath: sourcePath) else {
            Log.d("no metadata: cannot open \(sourcePath)")
            return nil
        }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let read: ByteReader = { offset, count in
            guard offset >= 0, count >= 0, count <= maxValueBytes,
                  UInt64(offset) <= size, UInt64(count) <= size - UInt64(offset),
                  (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count
            else { return nil }
            return [UInt8](data)
        }
        guard let head = read(0, 4) else { return nil }
        let metadata: OutputMetadata
        if head[0] == 0xFF, head[1] == 0xD8 {
            metadata = readJPEG(read, channels: channels, name: sourcePath)
        } else if head.starts(with: [0x49, 0x49]) || head.starts(with: [0x4D, 0x4D]) {
            metadata = readTIFF(read, channels: channels, name: sourcePath)
        } else {
            return nil
        }
        return metadata.isEmpty ? nil : metadata
    }

    private typealias ByteReader = (_ offset: Int, _ count: Int) -> [UInt8]?

    private static func validated(icc: [UInt8], channels: Int, name: String) -> [UInt8]? {
        let space = channels == 1 ? "GRAY" : "RGB "
        guard icc.count >= 132,
              number(icc, 0, 4, little: false) == icc.count,
              Array(icc[36..<40]) == Array("acsp".utf8),
              Array(icc[16..<20]) == Array(space.utf8)
        else {
            Log.w("not carrying the colour profile of \(name): it is damaged, or not a \(space) profile")
            return nil
        }
        return icc
    }

    // MARK: TIFF structures

    private struct RawEntry {
        var tag: Int
        var type: Int
        var count: Int
        /// The twelve bytes of the entry as they are in the file.
        var bytes: [UInt8]
        /// Where the entry starts.
        var at: Int
    }

    private struct Directory {
        var entries: [RawEntry]
        var next: Int
        /// Where the next-directory offset is.
        var nextAt: Int
    }

    /// Byte order and the offset of the first directory, for a classic (not Big) TIFF.
    private static func header(_ read: ByteReader) -> (little: Bool, first: Int)? {
        guard let h = read(0, 8) else { return nil }
        let little = h[0] == 0x49 && h[1] == 0x49
        guard little || (h[0] == 0x4D && h[1] == 0x4D),
              number(h, 2, 2, little: little) == 42
        else { return nil }
        return (little, number(h, 4, 4, little: little))
    }

    private static func directory(at offset: Int, _ read: ByteReader, little: Bool) -> Directory? {
        guard offset >= 8, let head = read(offset, 2) else { return nil }
        let count = number(head, 0, 2, little: little)
        guard let body = read(offset + 2, count * 12 + 4) else { return nil }
        let entries = (0..<count).map { i in
            let e = Array(body[(i * 12)..<(i * 12 + 12)])
            return RawEntry(tag: number(e, 0, 2, little: little),
                            type: number(e, 2, 2, little: little),
                            count: number(e, 4, 4, little: little),
                            bytes: e,
                            at: offset + 2 + i * 12)
        }
        return Directory(entries: entries,
                         next: number(body, count * 12, 4, little: little),
                         nextAt: offset + 2 + count * 12)
    }

    /// Bytes in one element of a TIFF type, and the width of the numbers it is made of.
    private static func layout(ofType type: Int) -> (size: Int, unit: Int)? {
        switch type {
        case 1, 2, 6, 7: (1, 1)
        case 3, 8: (2, 2)
        case 4, 9, 11, 13: (4, 4)
        case 5, 10: (8, 4)
        case 12: (8, 8)
        default: nil
        }
    }

    private static func field(_ entry: RawEntry, _ read: ByteReader, little: Bool) -> Field? {
        guard let (size, unit) = layout(ofType: entry.type),
              entry.count <= maxValueBytes / size
        else { return nil }
        let length = entry.count * size
        let value: [UInt8]
        if length <= 4 {
            value = Array(entry.bytes[8..<(8 + length)])
        } else {
            guard let v = read(number(entry.bytes, 8, 4, little: little), length) else { return nil }
            value = v
        }
        return Field(tag: entry.tag, type: entry.type, count: entry.count,
                     value: little ? value : swapped(value, unit: unit))
    }

    private static func swapped(_ bytes: [UInt8], unit: Int) -> [UInt8] {
        guard unit > 1 else { return bytes }
        var out = bytes
        for start in stride(from: 0, to: bytes.count - unit + 1, by: unit) {
            out[start..<(start + unit)].reverse()
        }
        return out
    }

    private static func number(_ b: [UInt8], _ offset: Int, _ size: Int, little: Bool) -> Int {
        var value = 0
        for k in 0..<size {
            value |= Int(b[offset + k]) << (8 * (little ? k : size - 1 - k))
        }
        return value
    }

    private static func bytes(_ value: Int, _ size: Int, little: Bool) -> [UInt8] {
        (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * (little ? $0 : size - 1 - $0))) }
    }

    /// The directory an entry such as ExifIFD points at.
    private static func child(_ entry: RawEntry, _ read: ByteReader, little: Bool) -> Directory? {
        guard entry.type == 4 || entry.type == 13, entry.count == 1 else { return nil }
        return directory(at: number(entry.bytes, 8, 4, little: little), read, little: little)
    }

    private static func readTIFF(_ read: ByteReader, channels: Int, name: String) -> OutputMetadata {
        var result = OutputMetadata()
        guard let (little, first) = header(read),
              let ifd0 = directory(at: first, read, little: little)
        else {
            Log.w("not carrying the metadata of \(name): its TIFF structure is damaged or BigTIFF")
            return result
        }
        if let entry = ifd0.entries.first(where: { $0.tag == iccTag }) {
            if let profile = field(entry, read, little: little) {
                result.icc = validated(icc: profile.value, channels: channels, name: name)
            } else {
                Log.w("not carrying the colour profile of \(name): it is damaged")
            }
        }

        struct Damaged: Error {}
        func fields(_ entries: [RawEntry]) throws -> [Field] {
            try entries.map {
                guard let f = field($0, read, little: little) else { throw Damaged() }
                return f
            }
        }
        func subdirectory(_ tag: Int, of parent: Directory) throws -> Directory? {
            guard let entry = parent.entries.first(where: { $0.tag == tag }) else { return nil }
            guard let found = child(entry, read, little: little) else { throw Damaged() }
            return found
        }

        do {
            let descriptive = try fields(ifd0.entries.filter { copiedTags.contains($0.tag) })
            var exifFields: [Field] = []
            var interopFields: [Field] = []
            var gpsFields: [Field] = []
            if let exif = try subdirectory(exifIFDTag, of: ifd0) {
                var dropped: Set<Int> = [makerNoteTag, interopIFDTag]
                // orientations 5 to 8 swap width and height
                if let entry = ifd0.entries.first(where: { $0.tag == orientationTag }),
                   let value = field(entry, read, little: little)?.value,
                   let orientation = value.first, orientation >= 5
                {
                    dropped.formUnion(pixelDimensionTags)
                }
                exifFields = try fields(exif.entries.filter { !dropped.contains($0.tag) })
                if let interop = try subdirectory(interopIFDTag, of: exif) {
                    interopFields = try fields(interop.entries)
                }
            }
            if let gps = try subdirectory(gpsIFDTag, of: ifd0) {
                gpsFields = try fields(gps.entries)
            }
            result.fields = descriptive
            result.exifFields = exifFields
            result.interopFields = interopFields
            result.gpsFields = gpsFields
        } catch {
            Log.w("not carrying the EXIF of \(name): it is damaged")
        }
        return result
    }

    // MARK: JPEG

    private static func readJPEG(_ read: ByteReader, channels: Int, name: String) -> OutputMetadata {
        var result = OutputMetadata()
        var exif: [UInt8]?
        var chunks: [(index: Int, count: Int, data: [UInt8])] = []
        var at = 2
        // the metadata segments all come before the first scan
        while true {
            guard let head = read(at, 2), head[0] == 0xFF else {
                Log.w("\(name): damaged JPEG, metadata after offset \(at) is not carried")
                break
            }
            let marker = head[1]
            if marker == 0xFF { at += 1; continue }     // fill byte
            if marker == 0xDA || marker == 0xD9 { break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { at += 2; continue }
            let length = read(at + 2, 2).map { number($0, 0, 2, little: false) } ?? 0
            let wanted = marker == 0xE1 || marker == 0xE2
            let payload = wanted && length >= 2 ? read(at + 4, length - 2) : nil
            guard length >= 2, !wanted || payload != nil else {
                Log.w("\(name): damaged JPEG, metadata after offset \(at) is not carried")
                break
            }
            if let payload {
                if marker == 0xE1, exif == nil, payload.starts(with: exifHeader) {
                    exif = Array(payload.dropFirst(exifHeader.count))
                } else if marker == 0xE2, payload.starts(with: iccHeader) {
                    let data = Array(payload.dropFirst(iccHeader.count))
                    if data.count >= 2 {
                        chunks.append((Int(data[0]), Int(data[1]), Array(data.dropFirst(2))))
                    } else {
                        chunks.append((0, 0, []))
                    }
                }
            }
            at += 2 + length
        }

        if !chunks.isEmpty {
            let sorted = chunks.sorted { $0.index < $1.index }
            if sorted.map(\.index) == Array(1...sorted.count),
               sorted.allSatisfy({ $0.count == sorted.count })
            {
                result.icc = validated(icc: sorted.flatMap(\.data), channels: channels, name: name)
            } else {
                Log.w("not carrying the colour profile of \(name): parts of it are missing")
            }
        }
        if let exif {
            result.jpegExif = withoutThumbnail(exif)
            if result.jpegExif == nil {
                Log.w("not carrying the EXIF of \(name): it is damaged")
            }
        }
        return result
    }

    /// The Exif block with its thumbnail directory unlinked and the thumbnail's bytes zeroed:
    /// it shows the frame as it was, planes and all.  Nil when the block cannot be parsed.
    private static func withoutThumbnail(_ tiff: [UInt8]) -> [UInt8]? {
        let read: ByteReader = { offset, count in
            guard offset >= 0, count >= 0, offset <= tiff.count - count else { return nil }
            return Array(tiff[offset..<(offset + count)])
        }
        guard let (little, first) = header(read),
              let ifd0 = directory(at: first, read, little: little)
        else { return nil }
        for entry in ifd0.entries where entry.tag == exifIFDTag || entry.tag == gpsIFDTag {
            guard child(entry, read, little: little) != nil else { return nil }
        }
        var out = tiff
        out.replaceSubrange(ifd0.nextAt..<(ifd0.nextAt + 4), with: [0, 0, 0, 0])
        if ifd0.next != 0, let ifd1 = directory(at: ifd0.next, read, little: little) {
            func value(_ tag: Int) -> Int? {
                ifd1.entries.first { $0.tag == tag }
                    .flatMap { field($0, read, little: little) }
                    .flatMap { f in
                        f.value.count == 2 || f.value.count == 4
                            ? number(f.value, 0, f.value.count, little: true) : nil
                    }
            }
            if let start = value(0x0201), let length = value(0x0202),
               start >= 8, length >= 0, start <= out.count - length
            {
                out.replaceSubrange(start..<(start + length), with: repeatElement(0, count: length))
            }
        }
        return out
    }

    // MARK: - Embedding

    /// Puts the metadata into the file at `path`, which no one else may be reading.  When that
    /// cannot be done the file is left as it was, untagged, with a log line.  False only when
    /// the file can no longer be trusted: it did not reach the disk.
    func embed(intoFile path: String) -> Bool {
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            let head = try handle.read(upToCount: 2) ?? Data()
            try handle.close()
            if [UInt8](head) == [0xFF, 0xD8] {
                return try embedInJPEG(path)
            }
            return try embedInTIFF(path)
        } catch let error as FlushFailure {
            Log.e("flush failed for \(path): \(error.underlying)")
            return false
        } catch {
            Log.w("writing \(path) without colour profile or EXIF: \(error)")
            return true
        }
    }

    private struct FlushFailure: Error { let underlying: Error }
    private struct CannotEmbed: Error, CustomStringConvertible { let description: String }

    private func flush(_ handle: FileHandle) throws {
        do { try handle.synchronize() }
        catch { throw FlushFailure(underlying: error) }
    }

    private func embedInJPEG(_ path: String) throws -> Bool {
        let jpeg = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))

        // the new segments go after the start marker and any JFIF segments
        var at = 2
        while at + 4 <= jpeg.count, jpeg[at] == 0xFF, jpeg[at + 1] == 0xE0 {
            at += 2 + Self.number(jpeg, at + 2, 2, little: false)
        }
        guard at <= jpeg.count else { throw CannotEmbed(description: "unexpected JPEG layout") }

        var segments: [UInt8] = []
        func append(_ marker: UInt8, _ payload: [UInt8]) {
            segments += [0xFF, marker] + Self.bytes(payload.count + 2, 2, little: false) + payload
        }
        if let jpegExif { append(0xE1, Self.exifHeader + jpegExif) }
        if let icc {
            let room = 65535 - 2 - Self.iccHeader.count - 2
            let count = (icc.count + room - 1) / room
            if count <= 255 {
                for i in 0..<count {
                    append(0xE2, Self.iccHeader + [UInt8(i + 1), UInt8(count)]
                             + icc[(i * room)..<min(icc.count, (i + 1) * room)])
                }
            } else {
                Log.w("colour profile of \(icc.count) bytes is too large for a JPEG, not writing it to \(path)")
            }
        }

        let temporary = uniqueTemporaryPath(beside: path)
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        var out = Data(capacity: jpeg.count + segments.count)
        out.append(contentsOf: jpeg[..<at])
        out.append(contentsOf: segments)
        out.append(contentsOf: jpeg[at...])
        try out.write(to: URL(fileURLWithPath: temporary))
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: temporary))
        defer { try? handle.close() }
        try flush(handle)
        try handle.close()
        try renameReplacingDestination(from: temporary, to: path)
        return true
    }

    /// Appends the new values and a new first directory, then points the header at it.  No
    /// pixel is moved or rewritten.
    private func embedInTIFF(_ path: String) throws -> Bool {
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let read: ByteReader = { offset, count in
            guard offset >= 0, (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count
            else { return nil }
            return [UInt8](data)
        }
        guard let (little, first) = Self.header(read),
              let ifd0 = Self.directory(at: first, read, little: little)
        else { throw CannotEmbed(description: "not a classic TIFF") }

        let base = Int(size) + Int(size) % 2
        var tail: [UInt8] = []
        func append(_ bytes: [UInt8]) -> Int {
            if tail.count % 2 == 1 { tail.append(0) }
            let offset = base + tail.count
            tail += bytes
            return offset
        }
        func long(_ value: Int) -> [UInt8] { Self.bytes(value, 4, little: little) }
        func entry(_ f: Field) -> [UInt8] {
            let unit = Self.layout(ofType: f.type)?.unit ?? 1
            let value = little ? f.value : Self.swapped(f.value, unit: unit)
            let inline = value.count <= 4
                ? value + [UInt8](repeating: 0, count: 4 - value.count)
                : long(append(value))
            return Self.bytes(f.tag, 2, little: little) + Self.bytes(f.type, 2, little: little)
                + long(f.count) + inline
        }
        /// Writes a directory made of `entries` and returns where it is.
        func directory(_ entries: [Int: [UInt8]], next: Int) -> Int {
            var table = Self.bytes(entries.count, 2, little: little)
            for tag in entries.keys.sorted() { table += entries[tag]! }
            table += long(next)
            return append(table)
        }
        func directory(of fields: [Field]) -> [Int: [UInt8]] {
            Dictionary(fields.map { ($0.tag, entry($0)) }, uniquingKeysWith: { a, _ in a })
        }
        func pointer(_ tag: Int, to offset: Int) -> [UInt8] {
            Self.bytes(tag, 2, little: little) + Self.bytes(4, 2, little: little) + long(1) + long(offset)
        }

        var entries = Dictionary(ifd0.entries.map { ($0.tag, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        entries.merge(directory(of: fields)) { _, new in new }
        if !exifFields.isEmpty {
            var exif = directory(of: exifFields)
            if !interopFields.isEmpty {
                let at = directory(directory(of: interopFields), next: 0)
                exif[Self.interopIFDTag] = pointer(Self.interopIFDTag, to: at)
            }
            entries[Self.exifIFDTag] = pointer(Self.exifIFDTag, to: directory(exif, next: 0))
        }
        if !gpsFields.isEmpty {
            entries[Self.gpsIFDTag] = pointer(Self.gpsIFDTag,
                                              to: directory(directory(of: gpsFields), next: 0))
        }
        if let icc {
            entries[Self.iccTag] = entry(Field(tag: Self.iccTag, type: 7, count: icc.count, value: icc))
        }
        let newFirst = directory(entries, next: ifd0.next)

        guard base + tail.count <= Int(UInt32.max) else {
            throw CannotEmbed(description: "the file would pass the 4GB a TIFF can address")
        }
        do {
            try handle.seek(toOffset: size)
            try handle.write(contentsOf: [UInt8](repeating: 0, count: base - Int(size)) + tail)
            // last, so that until here the file still reads as it did
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: long(newFirst))
        } catch {
            // put it back; if even that fails the file is not to be published
            do {
                try handle.seek(toOffset: 4)
                try handle.write(contentsOf: long(first))
                try handle.truncate(atOffset: size)
            } catch let restoreError {
                throw FlushFailure(underlying: restoreError)
            }
            throw error
        }
        try flush(handle)
        return true
    }
}
