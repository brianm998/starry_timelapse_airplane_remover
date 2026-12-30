/*
 IngestChecks.swift — Read a corpus submission and check it before it is accepted.

 Submissions are untrusted uploads: every path in submission.json must stay inside the submission folder.
 Problems that make a submission impossible to file (bad JSON, unsafe path, ...) throw from
 `Submission.load` and cannot be forced. Everything else is a `Finding`: hard ones refuse `accept`
 unless forced, soft ones are only shown.

 One frame is held in memory at a time; a mask is reduced to its horizon line and a small preview.
*/

import Foundation
import StarCore
import StarCppBridge

// MARK: - Submission (submission.json, schema 1 or 2)

struct SubmissionFrame: Sendable {
    let name: String
    let file: String
    let sha256: String?
    let index: Int
    let role: String
}

struct SubmissionMask: Sendable {
    let file: String
    let sha256: String?
    /// `all`, else a frame name.
    let appliesTo: String
    let paintedOn: [String]
    /// The mask's own, when its submission's frames differ.
    var precision: String?
    var tags: [String]?

    func applies(to frame: SubmissionFrame) -> Bool {
        appliesTo == "all" || appliesTo == frame.name
    }
}

/// A file of an interaction record.
struct SubmissionFile: Sendable {
    let file: String
    let sha256: String
}

/// What the user did in the horizon painter on one masked frame (schema 2): the painted band and the
/// first mask star computed, before any correction.
struct SubmissionInteraction: Sendable {
    /// A masked frame's name.
    let frame: String
    let method: String
    let starVersion: String
    /// Present exactly when `method` is `combined-band`.
    let band: SubmissionFile?
    let firstMask: SubmissionFile

    var files: [SubmissionFile] { (band.map { [$0] } ?? []) + [firstMask] }
}

struct Submission: Sendable {
    let id: String
    let directory: String
    /// The file as read, so that rewriting it keeps the keys this code does not know.
    let json: Data
    let kind: String
    /// `user-upload` for what the relay received; absent for the maintainer's own corpus.
    let source: String?
    let sceneGroup: String
    let precision: String?
    let tags: [String]
    let notes: String
    let importProblems: [String]
    let sequenceFrameCount: Int?
    let format: String?
    let bitDepth: Int?
    let frames: [SubmissionFrame]
    var masks: [SubmissionMask]
    /// Empty for schema 1, and when the submission carries none.
    let interaction: [SubmissionInteraction]

    static let schemas: Set<Int> = [1, 2]
    static let interactionFolder = "interaction"
    static let bandMethod = "combined-band"
    static let interactionMethods: Set<String> = [bandMethod, "automatic"]
    static let precisions: Set<String> = ["exact", "approximate"]
    static let maxMaskTags = 30
    static let maxTagLength = 64
    static let reducedFolder = "frames-reduced"
    /// Where `revise-mask` keeps the masks as submitted.
    static let submittedMasksFolder = "masks-submitted"
    /// Folders ingest itself writes: a submission may not keep its frames or masks there,
    /// except an extra frame sent only reduced, which lives in `frames-reduced/`.
    static let generatedFolders: Set<String> = ["review", reducedFolder, submittedMasksFolder]

    /// Whether `file` is under `frames-reduced/`.
    static func isReducedOnly(_ file: String) -> Bool {
        file.split(separator: "/").first?.lowercased() == reducedFolder
    }

    func path(_ rel: String) -> String { (directory as NSString).appendingPathComponent(rel) }

    /// An id is one path component, not hidden.
    static func validate(id: String) throws {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains("\\"),
              !id.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw CorpusError("'\(id)' is not a submission id")
        }
    }

    /// True for a directory itself, false for a symlink to one.
    static func isRealDirectory(_ path: String) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    /// `incoming/<id>` under `root`, which must be a real directory.
    static func directory(root: String, id: String) throws -> String {
        try validate(id: id)
        let dir = ((root as NSString).appendingPathComponent("incoming") as NSString)
            .appendingPathComponent(id)
        guard isRealDirectory(dir) else { throw CorpusError("No submission directory at \(dir)") }
        return dir
    }

    private static func checkRelative(
        _ rel: String, in directory: String, allowReduced: Bool = false
    ) throws {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !rel.isEmpty, !rel.hasPrefix("/"),
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !generatedFolders.contains(parts[0].lowercased())
                || (allowReduced && parts[0] == reducedFolder && parts.count > 1) else {
            throw CorpusError("unsafe file path '\(rel)'")
        }
        // ingest writes into frames-reduced/, so a listed frame's folder must not be a link
        let folder = (directory as NSString).appendingPathComponent(reducedFolder)
        if parts[0] == reducedFolder,
           (try? FileManager.default.attributesOfItem(atPath: folder)) != nil,
           !isRealDirectory(folder) {
            throw CorpusError("unsafe file path '\(rel)': \(reducedFolder) is not a folder")
        }
        let base = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
        let full = URL(fileURLWithPath: directory).appendingPathComponent(rel)
            .resolvingSymlinksInPath().path
        guard full.hasPrefix(base + "/") else {
            throw CorpusError("unsafe file path '\(rel)': it leaves the submission folder")
        }
    }

    static func load(directory: String, id: String) throws -> Submission {
        let file = (directory as NSString).appendingPathComponent("submission.json")
        guard let data = FileManager.default.contents(atPath: file) else {
            throw CorpusError("submission.json is missing")
        }
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CorpusError("submission.json is not a JSON object")
        }
        guard let schema = top["schema"] as? Int, schemas.contains(schema) else {
            throw CorpusError("submission.json schema is not 1 or 2")
        }
        let sequence = top["sequence"] as? [String: Any] ?? [:]
        guard let kind = sequence["kind"] as? String, CorpusLoader.kinds.contains(kind) else {
            throw CorpusError("sequence.kind is not stationary or moving")
        }
        guard let group = top["scene_group"] as? String, !group.isEmpty else {
            throw CorpusError("scene_group is empty")
        }
        guard let rawFrames = top["frames"] as? [[String: Any]], !rawFrames.isEmpty else {
            throw CorpusError("no frames listed")
        }
        guard let rawMasks = top["masks"] as? [[String: Any]], !rawMasks.isEmpty else {
            throw CorpusError("no masks listed")
        }

        var frames: [SubmissionFrame] = []
        var stems = Set<String>()
        for (i, f) in rawFrames.enumerated() {
            guard let rel = f["file"] as? String else { throw CorpusError("frame \(i) has no file") }
            let role = f["role"] as? String ?? "extra"
            try checkRelative(rel, in: directory, allowReduced: role == "extra")
            // reduced copies are paired with their frames by stem
            let stem = Submission.stem(rel)
            guard stems.insert(stem.lowercased()).inserted else {
                throw CorpusError("two frames are named '\(stem)'")
            }
            frames.append(SubmissionFrame(
                name: f["name"] as? String ?? (rel as NSString).lastPathComponent,
                file: rel, sha256: f["sha256"] as? String,
                index: f["index"] as? Int ?? i,
                role: role))
        }

        var masks: [SubmissionMask] = []
        for (i, m) in rawMasks.enumerated() {
            guard let rel = m["file"] as? String else { throw CorpusError("mask \(i) has no file") }
            try checkRelative(rel, in: directory)
            let appliesTo = m["applies_to"] as? String ?? (kind == "stationary" ? "all" : "")
            guard appliesTo == "all" || frames.contains(where: { $0.name == appliesTo }) else {
                throw CorpusError("mask \(rel) applies_to '\(appliesTo)', which names no frame")
            }
            let painted = m["painted_on"] as? [String]
                ?? (m["painted_on"] as? String).map { [$0] } ?? []
            // the relay does not check these two keys
            var precision: String?
            if let value = m["precision"], !(value is NSNull) {
                guard let text = value as? String, precisions.contains(text) else {
                    throw CorpusError("mask \(rel): precision is not exact or approximate")
                }
                precision = text
            }
            var tags: [String]?
            if let value = m["tags"], !(value is NSNull) {
                guard let list = value as? [String], list.count <= maxMaskTags,
                      list.allSatisfy({ (1...maxTagLength).contains($0.unicodeScalars.count) }) else {
                    throw CorpusError("mask \(rel): tags are not at most \(maxMaskTags) strings of "
                        + "1-\(maxTagLength) characters")
                }
                tags = list
            }
            masks.append(SubmissionMask(
                file: rel, sha256: m["sha256"] as? String, appliesTo: appliesTo, paintedOn: painted,
                precision: precision, tags: tags))
        }

        let interaction = schema == 1 ? [] : try loadInteraction(
            top["interaction"], directory: directory, frames: frames)

        let problems = (top["import_problems"] as? [Any] ?? []).map { "\($0)" }
        return Submission(
            id: id, directory: directory, json: data, kind: kind, source: top["source"] as? String,
            sceneGroup: group,
            precision: (top["precision"] as? String).flatMap { precisions.contains($0) ? $0 : nil },
            tags: top["tags"] as? [String] ?? [],
            notes: top["notes"] as? String ?? "",
            importProblems: problems,
            sequenceFrameCount: sequence["frame_count"] as? Int,
            format: sequence["format"] as? String,
            bitDepth: sequence["bit_depth"] as? Int,
            frames: frames, masks: masks, interaction: interaction)
    }

    /// Schema 2's `interaction`: null, or a non-empty list of records of masked frames.
    private static func loadInteraction(
        _ value: Any?, directory: String, frames: [SubmissionFrame]
    ) throws -> [SubmissionInteraction] {
        if value is NSNull { return [] }
        guard let entries = value as? [[String: Any]], !entries.isEmpty else {
            throw CorpusError("interaction is neither null nor a non-empty list")
        }
        var seenFrames = Set<String>()
        var seenFiles = Set<String>()
        return try entries.map { entry in
            guard let frame = entry["frame"] as? String,
                  frames.contains(where: { $0.name == frame && $0.role == "masked" }) else {
                throw CorpusError("an interaction record names no masked frame")
            }
            let what = "the interaction record of \(frame)"
            guard seenFrames.insert(frame).inserted else {
                throw CorpusError("two interaction records are of \(frame)")
            }
            guard let method = entry["method"] as? String, interactionMethods.contains(method) else {
                throw CorpusError("\(what) has no known method")
            }
            guard let version = entry["star_version"] as? String, !version.isEmpty,
                  version.count <= 100 else {
                throw CorpusError("\(what) has no star_version")
            }
            func file(_ value: Any?, _ key: String) throws -> SubmissionFile {
                guard let object = value as? [String: Any], let rel = object["file"] as? String,
                      let sha = object["sha256"] as? String else {
                    throw CorpusError("\(what): \(key) lacks its file or sha256")
                }
                try checkRelative(rel, in: directory)
                guard rel.hasPrefix(interactionFolder + "/") else {
                    throw CorpusError("unsafe file path '\(rel)': \(key) is not in \(interactionFolder)/")
                }
                guard seenFiles.insert(rel.lowercased()).inserted else {
                    throw CorpusError("\(what): \(rel) is used twice")
                }
                return SubmissionFile(file: rel, sha256: sha)
            }
            guard let rawBand = entry["band"] else { throw CorpusError("\(what) has no band key") }
            let band = rawBand is NSNull ? nil : try file(rawBand, "band")
            guard (band != nil) == (method == bandMethod) else {
                throw CorpusError("\(what): method \(method) "
                    + (band == nil ? "needs a band" : "has no band"))
            }
            return SubmissionInteraction(
                frame: frame, method: method, starVersion: version, band: band,
                firstMask: try file(entry["first_mask"], "first_mask"))
        }
    }

    static func stem(_ file: String) -> String {
        ((file as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

// MARK: - Findings

enum CheckCode: String, Sendable {
    case maskSize, uniformMask, unreadable, sha256, precisionMissing
    case notch, nearDuplicate, darkSky

    var isHard: Bool {
        switch self {
        case .maskSize, .uniformMask, .unreadable, .sha256, .precisionMissing: return true
        case .notch, .nearDuplicate, .darkSky: return false
        }
    }
}

struct Finding: Sendable, Equatable {
    let code: CheckCode
    let message: String

    var line: String { "\(code.isHard ? "HARD" : "soft") \(code.rawValue): \(message)" }
}

// MARK: - Mask analysis

/// A binary mask reduced to `previewWidth` x `previewHeight` for drawing (true = sky).
struct MaskPreview: Sendable {
    let width: Int
    let height: Int
    let sky: [Bool]
}

struct MaskInfo: Sendable {
    let width: Int
    let height: Int
    /// First ground row per column, `height` where the column is all sky.
    let line: [Int]
    let allSky: Bool
    let allGround: Bool
    let notches: [Range<Int>]
    let preview: MaskPreview
}

enum IngestImage {
    static let previewLongEdge = 1600

    static func fit(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > longEdge else { return (width, height) }
        let scale = Double(longEdge) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    /// Mean of the colour channels of one pixel, on the 0-255 scale. 8 or 16 bit only.
    static func level(_ image: PixelatedImage, x: Int, y: Int) -> Int {
        let channels = image.componentsPerPixel
        let colours = min(channels, 3)
        var sum = 0
        switch image.imageData {
        case .eightBit(let buffer):
            let offset = (y * image.width + x) * channels
            for c in 0..<colours { sum += Int(buffer[offset + c]) }
            return sum / colours
        case .sixteenBit(let buffer):
            let offset = (y * image.width + x) * channels
            for c in 0..<colours { sum += Int(buffer[offset + c]) }
            return sum / colours / 257
        case .thirtyTwoBit:
            return 0
        }
    }

    static func load(_ path: String) -> PixelatedImage? {
        guard let image = PixelatedImage(filename: path),
              image.bitsPerComponent == 8 || image.bitsPerComponent == 16 else { return nil }
        return image
    }

    /// Thresholds the stored values at half range. (Not `asHorizonMask`, which stretches a
    /// 16-bit image and so turns a uniform all-sky mask into all ground.)
    static func analyse(mask: PixelatedImage) -> MaskInfo {
        let w = mask.width, h = mask.height
        var line = [Int](repeating: h, count: w)
        var anySky = false, anyGround = false
        for y in 0..<h {
            for x in 0..<w {
                if level(mask, x: x, y: y) > 127 {
                    anySky = true
                } else {
                    anyGround = true
                    if line[x] == h { line[x] = y }
                }
            }
        }
        let size = fit(width: w, height: h, longEdge: previewLongEdge)
        var sky = [Bool](repeating: false, count: size.width * size.height)
        for y in 0..<size.height {
            for x in 0..<size.width {
                sky[y * size.width + x] = level(mask, x: x * w / size.width, y: y * h / size.height) > 127
            }
        }
        return MaskInfo(
            width: w, height: h, line: line, allSky: !anyGround, allGround: !anySky,
            notches: notches(line: line, height: h),
            preview: MaskPreview(width: size.width, height: size.height, sky: sky))
    }

    /// Rectangular notches (the painter's refine-stroke artefact): a near-vertical step of more
    /// than 2% of the height, answered within 5% of the width by a near-vertical step back.
    static func notches(line: [Int], height: Int) -> [Range<Int>] {
        let w = line.count
        let reach = max(1, w / 2000)
        guard w > reach else { return [] }
        let threshold = 0.02 * Double(height)

        // runs of consecutive same-direction hits are one edge
        var edges: [(first: Int, last: Int, up: Bool)] = []
        for x in 0..<(w - reach) {
            let step = line[x + reach] - line[x]
            guard Double(abs(step)) > threshold else { continue }
            let up = step < 0
            if let e = edges.last, e.up == up, x - e.last <= 1 {
                edges[edges.count - 1].last = x
            } else {
                edges.append((x, x, up))
            }
        }

        let narrowest = max(4, w / 500)
        let widest = 0.05 * Double(w)
        var found: [Range<Int>] = []
        var i = 0
        while i + 1 < edges.count {
            let a = edges[i], b = edges[i + 1]
            // the first column after each step
            let start = (a.first + a.last + reach) / 2 + 1
            let end = (b.first + b.last + reach) / 2 + 1
            let width = end - start
            let stepIn = line[a.last + reach] - line[a.first]
            let residue = line[b.last + reach] - line[a.first]
            if a.up != b.up, width >= narrowest, Double(width) <= widest,
               2 * abs(residue) <= abs(stepIn) {
                found.append(start..<end)
                i += 2
            } else {
                i += 1
            }
        }
        return found
    }

    /// Columns where the sky just above the mask's edge holds pixels far darker than the sky
    /// further up: possible ground marked as sky.
    static func darkSkyColumns(frame: PixelatedImage, mask: MaskInfo) -> [Int] {
        guard frame.width == mask.width, frame.height == mask.height else { return [] }
        let h = frame.height
        let near = max(3, Int(0.03 * Double(h)))
        let far = max(near + 1, Int(0.15 * Double(h)))
        var columns: [Int] = []
        for x in 0..<frame.width {
            let edge = mask.line[x]
            let bandTop = max(0, edge - near), bandBottom = edge - 2
            let refTop = max(0, edge - far), refBottom = edge - near
            guard bandBottom > bandTop, refBottom > refTop else { continue }
            var histogram = [Int](repeating: 0, count: 256)
            for y in refTop..<refBottom { histogram[level(frame, x: x, y: y)] += 1 }
            var seen = 0, median = 0
            while median < 255 {
                seen += histogram[median]
                if 2 * seen >= refBottom - refTop { break }
                median += 1
            }
            var dark = 0
            for y in bandTop..<bandBottom {
                let v = level(frame, x: x, y: y)
                if 2 * v < median, median - v > 8 { dark += 1 }
            }
            // a lone noisy pixel is not ground
            let band = bandBottom - bandTop
            if dark >= min(band, max(3, band / 10)) { columns.append(x) }
        }
        return columns
    }

    static func darkSkyThreshold(width: Int) -> Int { max(4, width / 500) }

    /// Mean luminance of each cell of a `columns` x `rows` grid over the frame, on a 0...1 scale
    /// at the frame's own precision (an 8-bit value is the 16-bit one over 257), so the bit depth
    /// does not matter and a flat sky is not quantised before the cells are compared.
    static func luminanceGrid(_ image: PixelatedImage, columns: Int, rows: Int) -> [Double] {
        switch image.imageData {
        case .eightBit(let buffer):
            return cellMeans(buffer, image, columns, rows, scale: 255)
        case .sixteenBit(let buffer):
            return cellMeans(buffer, image, columns, rows, scale: 65535)
        case .thirtyTwoBit:
            return [Double](repeating: 0, count: columns * rows)
        }
    }

    private static func cellMeans<T: FixedWidthInteger>(
        _ buffer: UnsafeBufferPointer<T>, _ image: PixelatedImage, _ columns: Int, _ rows: Int,
        scale: Double
    ) -> [Double] {
        let channels = image.componentsPerPixel
        let colours = min(channels, 3)
        let width = image.width, height = image.height
        guard let pixels = buffer.baseAddress else { return [Double](repeating: 0, count: columns * rows) }
        var out = [Double](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            let y0 = row * height / rows, y1 = min(height, max(y0 + 1, (row + 1) * height / rows))
            for column in 0..<columns {
                let x0 = column * width / columns, x1 = min(width, max(x0 + 1, (column + 1) * width / columns))
                var sum = 0
                for y in y0..<y1 {
                    var p = pixels + (y * width + x0) * channels
                    for _ in x0..<x1 {
                        for c in 0..<colours { sum += Int(truncatingIfNeeded: p[c]) }
                        p += channels
                    }
                }
                out[row * columns + column] =
                    Double(sum) / scale / Double(colours * (y1 - y0) * (x1 - x0))
            }
        }
        return out
    }

    /// Difference hash of the frame: the mean luminance of a 17x16 grid of cells (see
    /// `luminanceGrid`), one bit per pair of horizontal neighbours, set when the left cell is
    /// brighter than the right. The cells are averaged from the frame's own samples (an 8-bit
    /// value is the 16-bit one over 257), so the bit depth is irrelevant, and only the order of
    /// the cells counts, so a tone curve or an 8-bit export of a 16-bit frame leaves the bits
    /// alone. (A tie margin was tried: it turns flat skies into all-zero hashes that match each other.)
    static func perceptualHash(_ image: PixelatedImage) -> PerceptualHash? {
        let columns = PerceptualHash.columns + 1, rows = PerceptualHash.rows
        guard image.width >= columns, image.height >= rows else { return nil }
        let grid = luminanceGrid(image, columns: columns, rows: rows)
        var words = [UInt64](repeating: 0, count: PerceptualHash.bits / 64)
        var bit = 0
        for y in 0..<rows {
            for x in 0..<PerceptualHash.columns {
                if grid[y * columns + x] > grid[y * columns + x + 1] {
                    words[bit / 64] |= 1 << UInt64(bit % 64)
                }
                bit += 1
            }
        }
        return PerceptualHash(words: words)
    }
}

/// 256 bits (16x16 neighbour comparisons). Two frames are the same footage when the fraction of
/// differing bits is at most `maxDifferingFraction`.
struct PerceptualHash: Hashable {
    static let columns = 16, rows = 16
    static let bits = columns * rows
    /// Measured on the real corpus (all stored frames): the same footage exported again (TIFF
    /// against the original JPEG) differs in 13 of 256 bits; the closest frames of two unrelated
    /// samples differ in 18.
    static let maxDifferingFraction = 0.06

    let words: [UInt64]

    var hex: String { words.map { String(format: "%016llx", $0) }.joined() }

    init(words: [UInt64]) { self.words = words }

    init?(hex: String) {
        guard hex.count == PerceptualHash.bits / 4 else { return nil }
        var words: [UInt64] = []
        var rest = Substring(hex)
        while !rest.isEmpty {
            guard let word = UInt64(rest.prefix(16), radix: 16) else { return nil }
            words.append(word)
            rest = rest.dropFirst(16)
        }
        self.words = words
    }

    func distance(to other: PerceptualHash) -> Int {
        zip(words, other.words).reduce(0) { $0 + ($1.0 ^ $1.1).nonzeroBitCount }
    }

    func matches(_ other: PerceptualHash) -> Bool {
        Double(distance(to: other)) <= PerceptualHash.maxDifferingFraction * Double(PerceptualHash.bits)
    }
}

// MARK: - Corpus hashes

enum CorpusHashes {
    static let fileName = "hashes.json"
    /// Bump when `perceptualHash` changes what it computes: stored files of another version (and
    /// the old flat format) are not trusted, so the frames are decoded instead.
    static let version = 2

    static func write(_ hashes: [String: PerceptualHash], to directory: String) throws {
        let object: [String: Any] = [
            "version": version, "hashes": hashes.mapValues { $0.hex },
        ]
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(
            to: URL(fileURLWithPath: (directory as NSString).appendingPathComponent(fileName)),
            options: .atomic)
    }

    /// The hashes in a stored file, or nil when it is absent, in the old flat format or of
    /// another version.
    static func stored(at path: String) -> [PerceptualHash]? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["version"] as? Int == version,
              let text = object["hashes"] as? [String: String] else { return nil }
        let hashes = text.values.compactMap(PerceptualHash.init(hex:))
        return hashes.count == text.count ? hashes : nil
    }

    /// Hashes per accepted sample id. Uses each sample's `hashes.json`, else decodes its frames;
    /// never writes under `corpus/`.
    static func load(root: String) -> [String: [PerceptualHash]] {
        let fm = FileManager.default
        var out: [String: [PerceptualHash]] = [:]
        for kind in CorpusLoader.kinds.sorted() {
            let kindDir = (root as NSString).appendingPathComponent("corpus/\(kind)")
            for id in (try? fm.contentsOfDirectory(atPath: kindDir))?.sorted() ?? [] {
                if id.hasPrefix(".") { continue }
                let dir = (kindDir as NSString).appendingPathComponent(id)
                if let hashes = stored(at: (dir as NSString).appendingPathComponent(fileName)) {
                    out[id] = hashes
                    continue
                }
                do {
                    let sample = try Submission.load(directory: dir, id: id)
                    out[id] = sample.frames.compactMap { frame in
                        IngestImage.load(sample.path(frame.file)).flatMap(IngestImage.perceptualHash)
                    }
                } catch {
                    print("warning: cannot hash corpus sample \(id): \(error)")
                }
            }
        }
        return out
    }
}

// MARK: - Running the checks

/// A mask as seen on one frame, handed to the review overlay.
struct FrameMaskView {
    let maskIndex: Int
    let info: MaskInfo
    let darkColumns: [Int]
}

struct CheckReport {
    var findings: [Finding] = []
    /// Keyed by frame `file`; only decodable frames are present.
    var frameBits: [String: Int] = [:]
    var hashes: [String: PerceptualHash] = [:]
    /// Corpus sample id to the number of this submission's frames that look like it.
    var duplicateOf: [String: Int] = [:]
    /// Listed files (frames and masks) that exist.
    var present: Set<String> = []

    var hardFailures: [Finding] { findings.filter { $0.code.isHard } }

    mutating func add(_ code: CheckCode, _ message: String) {
        findings.append(Finding(code: code, message: message))
    }
}

enum IngestChecks {
    /// `precision` is that of masks without their own; pass `requirePrecision: false`
    /// at review, where a missing one is expected.
    static func run(
        _ submission: Submission, precision: String?, requirePrecision: Bool,
        corpusHashes: [String: [PerceptualHash]],
        onFrame: (SubmissionFrame, PixelatedImage, [FrameMaskView]) throws -> Void = { _, _, _ in }
    ) throws -> CheckReport {
        var report = CheckReport()
        if requirePrecision, precision == nil, submission.masks.contains(where: { $0.precision == nil }) {
            report.add(.precisionMissing, "no precision: pass --precision exact|approximate")
        }

        func checkFile(_ rel: String, _ sha: String?) -> Bool {
            let path = submission.path(rel)
            guard FileManager.default.fileExists(atPath: path) else {
                report.add(.unreadable, "\(rel) is missing")
                return false
            }
            report.present.insert(rel)
            guard let actual = try? CorpusLoader.sha256Hex(path: path) else {
                report.add(.unreadable, "\(rel) cannot be read")
                return false
            }
            if let sha {
                if actual.lowercased() != sha.lowercased() {
                    report.add(.sha256, "\(rel) differs from submission.json")
                }
            } else {
                report.add(.sha256, "\(rel) has no sha256 in submission.json")
            }
            return true
        }

        var masks: [Int: MaskInfo] = [:]
        for (i, mask) in submission.masks.enumerated() {
            guard checkFile(mask.file, mask.sha256) else { continue }
            guard let image = IngestImage.load(submission.path(mask.file)) else {
                report.add(.unreadable, "\(mask.file) cannot be decoded")
                continue
            }
            let info = IngestImage.analyse(mask: image)
            masks[i] = info
            if info.allSky { report.add(.uniformMask, "\(mask.file) is all sky") }
            if info.allGround { report.add(.uniformMask, "\(mask.file) is all ground") }
            if !info.notches.isEmpty {
                let places = info.notches.prefix(8).map { "\($0.lowerBound)-\($0.upperBound - 1)" }
                report.add(.notch, "\(mask.file): \(info.notches.count) rectangular notch(es), columns "
                    + places.joined(separator: ", ") + (info.notches.count > 8 ? ", ..." : ""))
            }
        }

        // the first mask and the band may be all one value: they are what happened, not truth
        for record in submission.interaction {
            let target = submission.frames.first { $0.name == record.frame }
            let size = submission.masks.enumerated()
                .first { i, mask in masks[i] != nil && target.map(mask.applies(to:)) == true }
                .flatMap { masks[$0.offset] }
            for file in record.files {
                guard checkFile(file.file, file.sha256) else { continue }
                guard let image = IngestImage.load(submission.path(file.file)) else {
                    report.add(.unreadable, "\(file.file) cannot be decoded")
                    continue
                }
                if let size, size.width != image.width || size.height != image.height {
                    report.add(.maskSize, "\(file.file) is \(image.width)x\(image.height), "
                        + "the mask of \(record.frame) is \(size.width)x\(size.height)")
                }
            }
        }

        var duplicates: [String: Int] = [:]
        var dark: [String] = []
        for frame in submission.frames {
            guard checkFile(frame.file, frame.sha256) else { continue }
            guard let image = IngestImage.load(submission.path(frame.file)) else {
                report.add(.unreadable, "\(frame.file) cannot be decoded")
                continue
            }
            report.frameBits[frame.file] = image.bitsPerComponent
            if let hash = IngestImage.perceptualHash(image) {
                report.hashes[frame.file] = hash
                for (id, others) in corpusHashes where id != submission.id {
                    if others.contains(where: { $0.matches(hash) }) {
                        duplicates[id, default: 0] += 1
                    }
                }
            }
            // an extra sent only reduced is the mask's size shrunk, so it cannot be compared
            // with the mask pixel for pixel
            let reducedOnly = Submission.isReducedOnly(frame.file)
            var views: [FrameMaskView] = []
            for (i, mask) in submission.masks.enumerated() where mask.applies(to: frame) {
                guard let info = masks[i] else { continue }
                let expected = reducedOnly
                    ? IngestImage.fit(width: info.width, height: info.height,
                                      longEdge: Ingest.reducedLongEdge)
                    : (width: info.width, height: info.height)
                if expected.width != image.width || expected.height != image.height {
                    report.add(.maskSize, "\(mask.file) is \(info.width)x\(info.height), "
                        + "\(frame.file) is \(image.width)x\(image.height)"
                        + (reducedOnly
                            ? ", expected \(expected.width)x\(expected.height)" : ""))
                }
                var columns: [Int] = []
                if (mask.precision ?? precision) != "exact", !reducedOnly {
                    columns = IngestImage.darkSkyColumns(frame: image, mask: info)
                    if columns.count >= IngestImage.darkSkyThreshold(width: image.width) {
                        dark.append("\(frame.file) (\(columns.count) columns)")
                    } else {
                        columns = []
                    }
                }
                views.append(FrameMaskView(maskIndex: i, info: info, darkColumns: columns))
            }
            try onFrame(frame, image, views)
        }

        report.duplicateOf = duplicates
        for id in duplicates.keys.sorted() {
            report.add(.nearDuplicate, "\(duplicates[id]!) frame(s) look like corpus sample \(id)")
        }
        if !dark.isEmpty {
            report.add(.darkSky, "dark pixels in the sky near the mask edge, possible ground: "
                + dark.prefix(6).joined(separator: ", ")
                + (dark.count > 6 ? ", and \(dark.count - 6) more frames" : ""))
        }
        return report
    }
}
