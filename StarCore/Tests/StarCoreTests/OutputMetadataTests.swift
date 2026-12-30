import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// A final frame keeps the colour profile and EXIF of the input frame it is made from.
/// The inputs are built by putting bytes into plain files by hand, and the outputs are read
/// back by hand, so neither side leans on the code under test.
final class OutputMetadataTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs = []
    }

    // MARK: - Fixtures

    /// A header-valid profile of `size` bytes with a recognisable body.
    private func profile(size: Int = 600, space: String = "RGB ") -> [UInt8] {
        var icc = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
        icc.replaceSubrange(0..<4, with: num(size, 4, little: false))
        icc.replaceSubrange(16..<20, with: Array(space.utf8))
        icc.replaceSubrange(36..<40, with: Array("acsp".utf8))
        return icc
    }

    private func num(_ value: Int, _ size: Int, little: Bool) -> [UInt8] {
        (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * (little ? $0 : size - 1 - $0))) }
    }

    private func read(_ b: [UInt8], _ at: Int, _ size: Int, little: Bool) -> Int {
        (0..<size).reduce(0) { $0 | Int(b[at + $1]) << (8 * (little ? $1 : size - 1 - $1)) }
    }

    private struct Entry {
        var tag: Int
        var type: Int
        var count: Int
        /// In the byte order of the file it goes into.
        var value: [UInt8]
        var children: [Entry]? = nil
    }

    private func ascii(_ tag: Int, _ text: String) -> Entry {
        let value = Array(text.utf8) + [0]
        return Entry(tag: tag, type: 2, count: value.count, value: value)
    }

    /// Appends a directory holding `entries` to `file` and returns where it is.
    private func appendIFD(_ entries: [Entry], to file: inout [UInt8], little: Bool, next: Int = 0) -> Int {
        var table: [[UInt8]] = []
        for e in entries.sorted(by: { $0.tag < $1.tag }) {
            var value = e.value
            if let children = e.children {
                value = num(appendIFD(children, to: &file, little: little), 4, little: little)
            }
            if value.count > 4 {
                if file.count % 2 == 1 { file.append(0) }
                let at = file.count
                file += value
                value = num(at, 4, little: little)
            }
            value += [UInt8](repeating: 0, count: 4 - value.count)
            table.append(num(e.tag, 2, little: little) + num(e.type, 2, little: little)
                           + num(e.count, 4, little: little) + value)
        }
        if file.count % 2 == 1 { file.append(0) }
        let at = file.count
        file += num(table.count, 2, little: little) + table.flatMap { $0 } + num(next, 4, little: little)
        return at
    }

    private func exifEntries(little: Bool) -> [Entry] {
        [ascii(271, "CamCo"),
         ascii(272, "Model Nine"),
         Entry(tag: 274, type: 3, count: 1, value: num(6, 2, little: little)),
         Entry(tag: 34665, type: 4, count: 1, value: [], children: [
             ascii(36867, "2026:12:29 01:02:03"),
             Entry(tag: 33437, type: 5, count: 1,
                   value: num(28, 4, little: little) + num(10, 4, little: little)),
         ])]
    }

    /// The TIFF structure of a JPEG's Exif block, with a thumbnail of 0xAB bytes.
    private func exifBlock(little: Bool) -> (block: [UInt8], thumbnail: Range<Int>) {
        var file = Array((little ? "II" : "MM").utf8) + num(42, 2, little: little) + [0, 0, 0, 0]
        let start = file.count
        file += [UInt8](repeating: 0xAB, count: 32)
        let ifd1 = appendIFD([Entry(tag: 0x0201, type: 4, count: 1, value: num(start, 4, little: little)),
                              Entry(tag: 0x0202, type: 4, count: 1, value: num(32, 4, little: little))],
                             to: &file, little: little)
        let ifd0 = appendIFD(exifEntries(little: little), to: &file, little: little, next: ifd1)
        file.replaceSubrange(4..<8, with: num(ifd0, 4, little: little))
        return (file, start..<(start + 32))
    }

    private func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [0xFF, marker] + num(payload.count + 2, 2, little: false) + payload
    }

    private func iccSegments(_ icc: [UInt8], chunk: Int = 65519) -> [[UInt8]] {
        let count = (icc.count + chunk - 1) / chunk
        // built in steps: Xcode 26.3's compiler gives up on type-checking this as one expression
        return (0..<count).map { (i: Int) -> [UInt8] in
            let end = min(icc.count, (i + 1) * chunk)
            var payload = [UInt8]("ICC_PROFILE\0".utf8)
            payload.append(UInt8(i + 1))
            payload.append(UInt8(count))
            payload.append(contentsOf: icc[(i * chunk)..<end])
            return segment(0xE2, payload)
        }
    }

    private func picture() -> PixelatedImage {
        let width = 64, height = 48
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height * 3)
        for i in 0..<(width * height * 3) { data[i] = UInt16(truncatingIfNeeded: i &* 517) }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                             bytesPerRow: width * 6,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private struct Sequence {
        let accessor: ImageAccessor
        let source: String
        let output: String
        let outputDir: String
    }

    /// A one frame sequence whose input file is a plain write of `picture()`, changed by `edit`.
    private func sequence(_ name: String, edit: (inout [UInt8]) -> Void) throws -> Sequence {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("OutputMetadataTests-\(UUID().uuidString)")
        tempDirs.append(dir)
        let sequenceDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: sequenceDir, withIntermediateDirectories: true)
        let source = sequenceDir.appendingPathComponent(name)
        XCTAssertTrue(picture().writeTIFFEncoding(toFilename: source.path))
        var bytes = [UInt8](try Data(contentsOf: source))
        edit(&bytes)
        try Data(bytes).write(to: source)
        let config = Config(
          outputPath: dir.appendingPathComponent("out").path,
          imageSequenceName: "seq",
          imageSequencePath: dir.path,
          writeOutlierGroupFiles: false,
          writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false,
          writeFrameThumbnailFiles: false
        )
        let accessor = ImageAccessor(
          config: config,
          imageSequence: try ImageSequence(dirname: sequenceDir.path,
                                           supportedImageFileTypes: [".jpg", ".tiff"]),
          frameIndexToBaseNameMap: [0: name]
        )
        let output = try XCTUnwrap(accessor.nameForImage(frameIndex: 0, ofType: .final, atSize: .original))
        XCTAssertNotEqual(output, source.path)
        try ensureParentDirectoriesExist(for: output)
        return Sequence(accessor: accessor, source: source.path, output: output,
                        outputDir: (output as NSString).deletingLastPathComponent)
    }

    private func save(_ s: Sequence) async throws -> [UInt8] {
        try await s.accessor.save(picture(), frameIndex: 0, as: .final, atSize: .original, overwrite: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: s.outputDir),
                       [(s.output as NSString).lastPathComponent], "temp files left behind")
        return [UInt8](try Data(contentsOf: URL(fileURLWithPath: s.output)))
    }

    /// Adds `entries` to the first directory of the TIFF in `file`, by appending a new one.
    private func addToTIFF(_ file: inout [UInt8], _ entries: [Entry]) {
        let little = file[0] == 0x49
        let old = read(file, 4, 4, little: little)
        var all = entries
        for i in 0..<read(file, old, 2, little: little) {
            let at = old + 2 + 12 * i
            let tag = read(file, at, 2, little: little)
            if entries.contains(where: { $0.tag == tag }) { continue }
            let type = read(file, at + 2, 2, little: little)
            let count = read(file, at + 4, 4, little: little)
            // out of line values stay where they are: their entry is copied as it is
            all.append(Entry(tag: tag, type: type, count: count, value: Array(file[(at + 8)..<(at + 12)])))
        }
        let new = appendIFD(all, to: &file, little: little)
        file.replaceSubrange(4..<8, with: num(new, 4, little: little))
    }

    private func iccEntry(_ icc: [UInt8]) -> Entry {
        Entry(tag: 34675, type: 7, count: icc.count, value: icc)
    }

    /// The value bytes of each entry of a directory, by tag.
    private func directory(_ file: [UInt8], at: Int? = nil) -> [Int: [UInt8]] {
        let little = file[0] == 0x49
        let start = at ?? read(file, 4, 4, little: little)
        var found: [Int: [UInt8]] = [:]
        for i in 0..<read(file, start, 2, little: little) {
            let e = start + 2 + 12 * i
            let type = read(file, e + 2, 2, little: little)
            let count = read(file, e + 4, 4, little: little)
            let size = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1][type] ?? 1
            let length = size * count
            let value = length <= 4 ? e + 8 : read(file, e + 8, 4, little: little)
            found[read(file, e, 2, little: little)] = Array(file[value..<(value + length)])
        }
        return found
    }

    private func subdirectory(_ file: [UInt8], _ parent: [Int: [UInt8]], _ tag: Int) throws -> [Int: [UInt8]] {
        let pointer = try XCTUnwrap(parent[tag])
        return directory(file, at: read(pointer, 0, 4, little: file[0] == 0x49))
    }

    /// The segments before the first scan: marker and payload.
    private func segments(_ jpeg: [UInt8]) -> [(marker: UInt8, payload: [UInt8])] {
        var found: [(UInt8, [UInt8])] = []
        var at = 2
        while jpeg[at + 1] != 0xDA {
            let length = read(jpeg, at + 2, 2, little: false)
            found.append((jpeg[at + 1], Array(jpeg[(at + 4)..<(at + 2 + length)])))
            at += 2 + length
        }
        return found
    }

    private func jpegProfile(_ jpeg: [UInt8]) -> [UInt8]? {
        let parts = segments(jpeg).filter { $0.marker == 0xE2 && $0.payload.starts(with: Array("ICC_PROFILE\0".utf8)) }
        return parts.isEmpty ? nil : parts.sorted { $0.payload[12] < $1.payload[12] }
            .flatMap { $0.payload.dropFirst(14) }
    }

    private func jpegExif(_ jpeg: [UInt8]) -> [UInt8]? {
        segments(jpeg).first { $0.marker == 0xE1 && $0.payload.starts(with: Array("Exif\0\0".utf8)) }
            .map { Array($0.payload.dropFirst(6)) }
    }

    private func pixels(_ path: String) throws -> [UInt8] {
        let image = try XCTUnwrap(PixelatedImage(filename: path))
        let start = try XCTUnwrap(image.mat.dataPtr)
        return [UInt8](UnsafeRawBufferPointer(start: start, count: image.mat.lengthInBytes))
    }

    // MARK: - Profiles

    func testATiffProfileReadsBackByteForByteAlsoThroughTheHardLink() async throws {
        let icc = profile(size: 70_001)
        let tagged = try sequence("image_0001.tiff") { addToTIFF(&$0, [iccEntry(icc)]) }
        let bytes = try await save(tagged)
        XCTAssertEqual(directory(bytes)[34675], icc)

        try ensureParentDirectoriesExist(for: XCTUnwrap(tagged.accessor.nameForImage(
                                                  frameIndex: 0, ofType: .selectiveProcessed, atSize: .original)))
        try await tagged.accessor.save(picture(), frameIndex: 0, as: .selectiveProcessed,
                                       atSize: .original, overwrite: true)
        try FileManager.default.removeItem(atPath: tagged.output)
        try await tagged.accessor.linkFinal(frameIndex: 0, as: .selectiveProcessed, atSize: .original)
        let linked = [UInt8](try Data(contentsOf: URL(fileURLWithPath: tagged.output)))
        XCTAssertEqual(directory(linked)[34675], icc)

        let untagged = try sequence("image_0001.tiff") { _ in }
        let plain = try await save(untagged)
        XCTAssertNil(directory(plain)[34675])
        XCTAssertEqual(try pixels(tagged.output), try pixels(untagged.output))
    }

    func testAJpegProfileInSeveralSegmentsReadsBackByteForByte() async throws {
        let icc = profile(size: 100_000)
        let tagged = try sequence("image_0001.jpg") {
            $0.insert(contentsOf: iccSegments(icc).reversed().flatMap { $0 }, at: 2)
        }
        let bytes = try await save(tagged)
        XCTAssertEqual(jpegProfile(bytes), icc)

        let untagged = try sequence("image_0001.jpg") { _ in }
        let plain = try await save(untagged)
        XCTAssertNil(jpegProfile(plain))
        XCTAssertNil(jpegExif(plain))
        XCTAssertEqual(try pixels(tagged.output), try pixels(untagged.output))
    }

    func testADamagedProfileIsSkippedAndTheFrameIsStillWritten() async throws {
        var noSignature = profile()
        noSignature[36] = 0
        let short = Array(profile().prefix(40))
        var wrongSize = profile()
        wrongSize[3] &+= 1
        for (label, icc) in [("short", short), ("signature", noSignature), ("size", wrongSize),
                             ("gray", profile(space: "GRAY"))] {
            let tiff = try sequence("image_0001.tiff") { addToTIFF(&$0, [iccEntry(icc)]) }
            let bytes = try await save(tiff)
            XCTAssertNil(directory(bytes)[34675], label)
            XCTAssertNoThrow(try pixels(tiff.output), label)

            let jpeg = try sequence("image_0001.jpg") {
                $0.insert(contentsOf: iccSegments(icc).flatMap { $0 }, at: 2)
            }
            let written = try await save(jpeg)
            XCTAssertNil(jpegProfile(written), label)
        }

        // one of two segments is missing
        let missing = try sequence("image_0001.jpg") {
            $0.insert(contentsOf: iccSegments(profile(size: 100_000))[0], at: 2)
        }
        let written = try await save(missing)
        XCTAssertNil(jpegProfile(written))
    }

    // MARK: - EXIF

    private func checkExif(_ file: [UInt8], orientation: Bool) throws {
        let ifd0 = directory(file)
        XCTAssertEqual(ifd0[271], Array("CamCo\0".utf8))
        XCTAssertEqual(ifd0[272], Array("Model Nine\0".utf8))
        XCTAssertEqual(ifd0[274] != nil, orientation)
        let exif = try subdirectory(file, ifd0, 34665)
        XCTAssertEqual(exif[36867], Array("2026:12:29 01:02:03\0".utf8))
        let little = file[0] == 0x49
        let fNumber = try XCTUnwrap(exif[33437])
        XCTAssertEqual(read(fNumber, 0, 4, little: little), 28)
        XCTAssertEqual(read(fNumber, 4, 4, little: little), 10)
    }

    func testTiffExifSurvivesFromEitherByteOrderWithoutOrientation() async throws {
        for little in [true, false] {
            // a source of the other byte order need only be readable for its metadata
            let s = try sequence("image_0001.tiff") { bytes in
                var file = Array((little ? "II" : "MM").utf8) + num(42, 2, little: little) + [0, 0, 0, 0]
                let ifd0 = appendIFD(exifEntries(little: little), to: &file, little: little)
                file.replaceSubrange(4..<8, with: num(ifd0, 4, little: little))
                bytes = file
            }
            let bytes = try await save(s)
            try checkExif(bytes, orientation: false)
            XCTAssertNoThrow(try pixels(s.output))
        }
    }

    func testJpegExifSurvivesWithItsThumbnailUnlinked() async throws {
        for little in [true, false] {
            let (block, thumbnail) = exifBlock(little: little)
            let s = try sequence("image_0001.jpg") {
                $0.insert(contentsOf: segment(0xE1, Array("Exif\0\0".utf8) + block), at: 2)
            }
            let bytes = try await save(s)
            let exif = try XCTUnwrap(jpegExif(bytes))
            try checkExif(exif, orientation: true)
            let first = read(exif, 4, 4, little: little)
            let entries = read(exif, first, 2, little: little)
            XCTAssertEqual(read(exif, first + 2 + 12 * entries, 4, little: little), 0, "IFD1 still linked")
            XCTAssertEqual(Array(exif[thumbnail]), [UInt8](repeating: 0, count: thumbnail.count))
        }
    }

    func testDamagedExifIsSkippedAndTheProfileKept() async throws {
        let icc = profile()
        let tiff = try sequence("image_0001.tiff") {
            addToTIFF(&$0, [iccEntry(icc), ascii(271, "CamCo"),
                            Entry(tag: 34665, type: 4, count: 1, value: num(0x7FFF_FFF0, 4, little: true))])
        }
        let bytes = try await save(tiff)
        XCTAssertEqual(directory(bytes)[34675], icc)
        XCTAssertNil(directory(bytes)[34665])
        XCTAssertNil(directory(bytes)[271])

        let jpeg = try sequence("image_0001.jpg") {
            $0.insert(contentsOf: segment(0xE1, Array("Exif\0\0II*\0\u{ff}\u{ff}".utf8))
                      + iccSegments(icc).flatMap { $0 }, at: 2)
        }
        let written = try await save(jpeg)
        XCTAssertNil(jpegExif(written))
        XCTAssertEqual(jpegProfile(written), icc)
    }
}
