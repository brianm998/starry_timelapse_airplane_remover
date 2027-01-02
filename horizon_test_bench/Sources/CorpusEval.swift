/*
 CorpusEval.swift — `corpus-eval`: star's shipped horizon detection scored on the horizon corpus.

 Paths:
   per-frame  `CombinedHorizonDetector.detectAtWorkingSize`, every masked frame of a moving
              sample and every frame of a stationary one.
   temporal   stationary only: `TemporalHorizonDetector` on the median of all the sample's frames.
 band-guided  a sample's `combined-band` interaction records: the painter's band fit
              (`BandFit.currentBandFit`) handed the recorded band.tif, scored against the frame's
              corrected mask.  Samples without such a record have no row.
band-simulated  the same band fit on two bands made from the painted mask (`follow±250`,
              `straight±400`): every masked frame of a moving sample, the `masked`-role frames of a
              stationary one (CorpusSimulatedBand.swift).
 Guided-by-reference detection is not evaluated: the corpus mask would be its own reference.
 Refine-stroke floors and ceilings are not recorded, so only the band-driven fit is scored.

 A frame is scored by its mask's precision, else its sample's.  A sample whose masks differ has one row
 per precision on the per-frame, band-guided, band-simulated and first-fit paths: the sample's own precision keeps the
 path, another gets a suffix (`per-frame/exact`).  The category is built from the plain path.

 A sample's score on a path is the mean over its frames; a category's aggregate
 (`kind/path/precision`) is the mean over its samples, so a long sequence weighs no more than a
 short one.  Holdout results carry aggregates only.  Any frame that cannot be read or detected
 fails the run.
*/

import Foundation
import ArgumentParser
import StarCore
import StarCppBridge

// MARK: - Detectors

/// The detection under test.  `star` is what ships; tests substitute their own.
struct HorizonDetectors: Sendable {
    /// One frame to a mask of its size (white = sky).
    var perFrame: @Sendable (PixelatedImage) async throws -> PixelatedImage
    /// Working-size images of a fixed camera to the first ground row of each column of a
    /// `width` x `height` frame, plus the clean image it was found in.
    var temporal: @Sendable (_ working: [PixelatedImage], _ width: Int, _ height: Int)
        async throws -> (line: [Int], clean: PixelatedImage)
    /// A frame and the recorded band's per-column top and bottom rows (-1 = unpainted) to the first
    /// ground row of each column (-1 = none).
    var bandGuided: @Sendable (_ image: PixelatedImage, _ top: [Int32], _ bottom: [Int32])
        async throws -> [Int32]

    static let star = HorizonDetectors(
        perFrame: { try await CombinedHorizonDetector.detectAtWorkingSize(image: $0).image },
        temporal: { working, width, height in
            guard let clean = TemporalHorizonDetector.median(of: working) else {
                throw CorpusError("frames differ in size or depth, no median")
            }
            let found = try await TemporalHorizonDetector.horizon(
                inClean: clean, sampled: working, outputWidth: width, outputHeight: height)
            return (found.line, clean)
        },
        bandGuided: { image, top, bottom in
            try await BandFit.currentBandFit(
                image: image, band: BandFit.Band(name: "recorded", top: top, bot: bottom))
        })
}

// MARK: - results.json (schema 1)

struct EvalFrameRow: Codable, Sendable, Equatable {
    var name: String
    var metrics: Metrics
}

struct EvalSampleRow: Codable, Sendable, Equatable {
    var id: String
    var sceneGroup: String
    var kind: String
    var path: String
    var precision: String
    var category: String
    var tags: [String]
    /// `reduced`, `full` or `mixed`.
    var input: String
    var frameCount: Int
    /// The mean over `frames`; for the temporal path the one line's score.
    var metrics: Metrics
    /// Absent for the temporal path.
    var frames: [EvalFrameRow]?
    /// Sorted unique star versions of the interaction records; set only on `first-fit` rows.
    var starVersions: [String]?

    enum CodingKeys: String, CodingKey {
        case id, kind, path, precision, category, tags, input, metrics, frames
        case starVersions = "star_versions"
        case sceneGroup = "scene_group"
        case frameCount = "frame_count"
    }
}

struct EvalAggregate: Codable, Sendable, Equatable {
    var samples: Int
    var frames: Int
    var metrics: Metrics
}

struct EvalSplit: Codable, Sendable, Equatable {
    /// category -> aggregate
    var aggregates: [String: EvalAggregate]
    /// tag -> category -> aggregate
    var tags: [String: [String: EvalAggregate]]
    /// Dev only: never present for holdout.
    var samples: [EvalSampleRow]?

    init(rows: [EvalSampleRow], keepRows: Bool) {
        func aggregate(_ rows: [EvalSampleRow]) -> [String: EvalAggregate] {
            Dictionary(grouping: rows, by: \.category).mapValues { group in
                EvalAggregate(samples: group.count,
                              frames: group.reduce(0) { $0 + $1.frameCount },
                              metrics: CorpusScoring.mean(group.map(\.metrics)))
            }
        }
        aggregates = aggregate(rows)
        var byTag: [String: [EvalSampleRow]] = [:]
        for row in rows { for tag in Set(row.tags) { byTag[tag, default: []].append(row) } }
        tags = byTag.mapValues(aggregate)
        samples = keepRows ? rows : nil
    }
}

struct EvalResults: Codable, Sendable, Equatable {
    var schema = 1
    var starSHA: String
    var manifestSHA256: String
    /// `reduced` (frames-reduced/ when a frame has one) or `full`.
    var inputMode: String
    var requestedSplit: String
    var only: String?
    var splits: [String: EvalSplit]
    /// `precomputed-masks` when scored from `--masks-dir`; absent for the shipped detector.
    var method: String?

    enum CodingKeys: String, CodingKey {
        case schema, only, splits, method
        case starSHA = "star_sha"
        case manifestSHA256 = "manifest_sha256"
        case inputMode = "input_mode"
        case requestedSplit = "requested_split"
    }
}

enum SplitChoice: String, CaseIterable, ExpressibleByArgument, Sendable {
    case dev, holdout, all
}

// MARK: - Overlays

/// A frame shrunk for looking at, with the painted line (green) and the detected one (red).
struct Overlay: Sendable {
    static let maxWidth = 1600

    let width: Int
    let height: Int
    var bgr: [UInt8]

    init(width: Int, height: Int, bgr: [UInt8]) {
        self.width = width
        self.height = height
        self.bgr = bgr
    }

    init(image: PixelatedImage, painted: [Int], detected: [Int], sourceHeight: Int) throws {
        var shown = image
        if image.width > Self.maxWidth {
            let h = max(1, image.height * Self.maxWidth / image.width)
            guard let small = image.downScaleTo(width: UInt(Self.maxWidth), height: UInt(h)) else {
                throw CorpusError("cannot shrink an image for its overlay")
            }
            shown = small
        }
        let w = shown.width, h = shown.height, channels = shown.componentsPerPixel
        guard let raw = shown.mat.dataPtr else { throw CorpusError("overlay image has no pixels") }
        var values = [Float](repeating: 0, count: w * h * 3)
        try withExtendedLifetime(shown) {
            for y in 0..<h {
                for x in 0..<w {
                    for c in 0..<3 {
                        let source = channels >= 3 ? c : 0
                        let v: Float
                        switch shown.imageData {
                        case .eightBit:
                            let p = raw.assumingMemoryBound(to: UInt8.self)
                            v = Float(p[y * shown.bytesPerRow + x * channels + source])
                        case .sixteenBit:
                            let p = raw.assumingMemoryBound(to: UInt16.self)
                            v = Float(p[y * (shown.bytesPerRow / 2) + x * channels + source])
                        case .thirtyTwoBit:
                            throw CorpusError("32-bit frames are not supported")
                        }
                        values[(y * w + x) * 3 + c] = v
                    }
                }
            }
        }
        // Night frames are dark: the 99th percentile becomes white.
        var sample = stride(from: 0, to: values.count, by: 97).map { values[$0] }
        sample.sort()
        let white = max(1, sample.isEmpty ? 1 : sample[sample.count * 99 / 100])
        var bgr = values.map { UInt8(min(255, $0 * 255 / white)) }
        func draw(_ rows: [Int], _ colour: [UInt8]) {
            guard !rows.isEmpty else { return }
            for x in 0..<w {
                let row = rows[min(rows.count - 1, x * rows.count / w)]
                let y = min(h - 1, row * h / max(1, sourceHeight))
                for dy in 0..<2 {
                    let i = (max(0, y - dy) * w + x) * 3
                    for c in 0..<3 { bgr[i + c] = colour[c] }
                }
            }
        }
        draw(painted, [0, 255, 0])
        draw(detected, [0, 0, 255])
        self.width = w
        self.height = h
        self.bgr = bgr
    }

    func write(to path: String) throws {
        var bytes = bgr
        let image = bytes.withUnsafeMutableBytes { buffer -> PixelatedImage? in
            guard let base = buffer.baseAddress else { return nil }
            let mat = MatWrapper(width: width, height: height,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                                 bytesPerRow: width * 3, data: base, takeOwnership: false)
            return mat.clone().flatMap { PixelatedImage(mat: $0) }
        }
        guard let image, image.writeTIFFEncoding(toFilename: path) else {
            throw CorpusError("cannot write overlay \(path)")
        }
    }
}

// MARK: - Runner

struct CorpusEvaluator: Sendable {
    static let overlaysPerCategory = 10

    var detectors = HorizonDetectors.star
    /// Use the originals even where a reduced frame exists.
    var full = false
    /// Frames decoded and detected at once.
    var jobs = 4
    /// When set, the per-frame detection is read from `<masksDir>/<sample id>/<frame stem>.png`
    /// (white = sky) instead of run.  A missing mask fails the run.  The temporal path is skipped:
    /// it needs a line from the sample's median, which a per-frame mask does not give.  So is
    /// band-simulated, which would run the shipped band fit.
    var masksDir: String?
    /// When set, the shipped detector's per-frame masks of dev samples are written to
    /// `<dumpMasksDir>/<sample id>/<frame stem>.png` (never for holdout), for offline research.
    var dumpMasksDir: String?
    /// Directory of per-sample results (see EvalCache), used with `cacheCodeKey`.  Ignored when
    /// `masksDir` or `dumpMasksDir` is set: those runs are not a pure function of the sample.
    var cacheDir: String?
    /// `EvalCache.codeFingerprint()` for the shipped detector; nil turns the cache off.
    var cacheCodeKey: String?

    struct Evaluated: Sendable {
        var row: EvalSampleRow
        /// The sample's worst frame; dev samples only.
        var overlay: Overlay?
    }

    /// A masked frame: its mask and the precision it is scored by.
    struct Work: Sendable {
        let frame: CorpusFrame
        let mask: String
        let precision: Precision
    }

    struct FrameResult: Sendable {
        let precision: Precision
        let order: Int
        let name: String
        let metrics: Metrics
        let reduced: Bool
        let overlay: Overlay?
    }

    func inputPath(_ frame: CorpusFrame) -> (path: String, reduced: Bool) {
        if !full, let r = frame.reducedPath { return (r, true) }
        return (frame.path, false)
    }

    func loadImage(_ path: String) throws -> PixelatedImage {
        guard let image = PixelatedImage(filename: path) else {
            throw CorpusError("Cannot read image \(path)")
        }
        return image
    }

    func loadMask(_ path: String) throws -> SkyMask {
        try SkyMask(image: loadImage(path))
    }

    /// `mask` at the input's size.  A mask of another shape is broken data, not something to stretch.
    func fit(_ mask: SkyMask, width: Int, height: Int, maskPath: String) throws -> SkyMask {
        let a = Double(mask.width) / Double(mask.height)
        let b = Double(width) / Double(height)
        guard abs(a - b) / b < 0.01 else {
            throw CorpusError("Mask \(maskPath) is \(mask.width)x\(mask.height), its frame is "
                                + "\(width)x\(height)")
        }
        return mask.resized(width: width, height: height)
    }

    /// `body` over `items`, `jobs` at a time, results in item order.
    func concurrently<T: Sendable, R: Sendable>(
        _ items: [T], _ body: @escaping @Sendable (Int, T) async throws -> R
    ) async throws -> [R] {
        try await withThrowingTaskGroup(of: (Int, R).self) { group in
            var next = 0
            func addNext() {
                guard next < items.count else { return }
                let i = next
                let item = items[i]
                next += 1
                group.addTask { (i, try await body(i, item)) }
            }
            for _ in 0..<max(1, jobs) { addNext() }
            var results: [Int: R] = [:]
            while let (i, r) = try await group.next() {
                results[i] = r
                addNext()
            }
            return (0..<items.count).map { results[$0]! }
        }
    }

    /// The frames the per-frame path scores, each with its mask.
    private func maskedFrames(_ s: CorpusSample) throws -> [Work] {
        func work(_ frame: CorpusFrame, _ mask: CorpusMask) throws -> Work {
            Work(frame: frame, mask: mask.path,
                 precision: try Precision(manifestValue: mask.precision ?? s.precision, sample: s.id))
        }
        let frames = s.frames.sorted { $0.index < $1.index }
        if s.kind == "stationary" {
            guard s.masks.count == 1, let mask = s.masks.first else {
                throw CorpusError("Corpus sample \(s.id): a stationary sample has one mask, not \(s.masks.count)")
            }
            return try frames.map { try work($0, mask) }
        }
        func stem(_ p: String) -> String {
            ((p as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        var out: [Work] = []
        var used = Set<String>()
        for f in frames {
            let name = (f.path as NSString).lastPathComponent
            let matches = s.masks.filter { m in
                if let a = m.appliesTo { return a == name }
                return stem(m.path) == stem(f.path)
            }
            guard matches.count <= 1 else {
                throw CorpusError("Corpus sample \(s.id): \(matches.count) masks apply to \(name)")
            }
            if let m = matches.first { out.append(try work(f, m)); used.insert(m.path) }
        }
        if let orphan = s.masks.first(where: { !used.contains($0.path) }) {
            throw CorpusError("Corpus sample \(s.id): mask \(orphan.path) applies to no frame")
        }
        return out
    }

    func evaluate(_ s: CorpusSample) async throws -> [Evaluated] {
        let (precision, work) = try prepare(s)
        let keepOverlay = s.split == "dev"
        var out = try await perFrame(s, work, precision, keepOverlay)
        if s.kind == "stationary", masksDir == nil {
            // one mask, so one precision
            out.append(try await temporal(s, maskPath: work[0].mask, work[0].precision, keepOverlay))
        }
        out += try await bandGuided(s, work, precision, keepOverlay)
        if masksDir == nil {
            out += try await bandSimulated(s, work, precision, keepOverlay)
        }
        out += try await firstFit(s, work, precision, keepOverlay)
        return out
    }

    /// Only the per-frame rows of `s` (one per precision of its masks): no temporal or band
    /// path, no overlay.  `corpus-tune` scores candidate parameters with it.
    func evaluatePerFrame(_ s: CorpusSample) async throws -> [EvalSampleRow] {
        let (precision, work) = try prepare(s)
        return try await perFrame(s, work, precision, false).map(\.row)
    }

    /// The sample's own precision and its masked frames.
    private func prepare(_ s: CorpusSample) throws -> (Precision, [Work]) {
        let precision = try Precision(manifestValue: s.precision, sample: s.id)
        guard !s.frames.isEmpty else { throw CorpusError("Corpus sample \(s.id) has no frames") }
        let work = try maskedFrames(s)
        guard !work.isEmpty else { throw CorpusError("Corpus sample \(s.id) has no masked frame") }
        return (precision, work)
    }

    /// One row per precision among `results`.  When the sample's masked frames differ, a precision
    /// other than the sample's has it appended to the path.
    func rows(_ s: CorpusSample, path: String, _ results: [FrameResult], _ work: [Work],
                      _ precision: Precision) -> [Evaluated] {
        let mixed = Set(work.map(\.precision)).count > 1
        let groups = Dictionary(grouping: results, by: \.precision)
        let order = groups.keys.sorted {
            if ($0 == precision) != ($1 == precision) { return $0 == precision }
            return $0.rawValue < $1.rawValue
        }
        return order.map { key in
            let group = groups[key]!
            let worst = group.max { CorpusScoring.badness($0.metrics) < CorpusScoring.badness($1.metrics) }
            var made = row(s, path: path, key, reduced: group.map(\.reduced),
                           metrics: CorpusScoring.mean(group.map(\.metrics)),
                           frames: group.map { EvalFrameRow(name: $0.name, metrics: $0.metrics) },
                           frameCount: group.count)
            if mixed, key != precision { made.path = "\(path)/\(key.rawValue)" }
            return Evaluated(row: made, overlay: worst?.overlay)
        }
    }

    private func row(_ s: CorpusSample, path: String, _ precision: Precision, reduced: [Bool],
                     metrics: Metrics, frames: [EvalFrameRow]?, frameCount: Int) -> EvalSampleRow {
        let input = reduced.allSatisfy { $0 } ? "reduced" : (reduced.contains(true) ? "mixed" : "full")
        return EvalSampleRow(
            id: s.id, sceneGroup: s.sceneGroup, kind: s.kind, path: path,
            precision: precision.rawValue, category: "\(s.kind)/\(path)/\(precision.rawValue)",
            tags: s.tags, input: input, frameCount: frameCount, metrics: metrics, frames: frames,
            starVersions: nil)
    }

    private func perFrame(_ s: CorpusSample, _ work: [Work],
                          _ precision: Precision, _ keepOverlay: Bool) async throws -> [Evaluated] {
        // A stationary sample's one mask is read once.
        let shared: SkyMask? = s.kind == "stationary" ? try loadMask(work[0].mask) : nil
        let results = try await concurrently(work) { i, item -> FrameResult in
            let input = inputPath(item.frame)
            let image = try loadImage(input.path)
            let painted = try fit(shared ?? loadMask(item.mask), width: image.width,
                                  height: image.height, maskPath: item.mask)
            let detected: SkyMask
            if let masksDir {
                let stem = ((item.frame.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let maskPath = (masksDir as NSString).appendingPathComponent(s.id + "/" + stem + ".png")
                guard FileManager.default.fileExists(atPath: maskPath) else {
                    throw CorpusError("Corpus sample \(s.id): no precomputed mask \(maskPath)")
                }
                detected = try fit(loadMask(maskPath), width: image.width, height: image.height,
                                   maskPath: maskPath)
            } else {
                let found = try await detectors.perFrame(image)
                detected = try SkyMask(image: found)
                if let dump = dumpMasksDir, s.split == "dev" {
                    let stem = ((item.frame.path as NSString).lastPathComponent as NSString)
                        .deletingPathExtension
                    let dir = (dump as NSString).appendingPathComponent(s.id)
                    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    let file = (dir as NSString).appendingPathComponent(stem + ".png")
                    guard found.writeTIFFEncoding(toFilename: file) else {
                        throw CorpusError("cannot write mask \(file)")
                    }
                }
            }
            guard detected.width == image.width, detected.height == image.height else {
                throw CorpusError("Corpus sample \(s.id): detection of \(input.path) has the wrong size")
            }
            let overlay = keepOverlay
                ? try Overlay(image: image, painted: painted.horizonRows(),
                              detected: detected.horizonRows(), sourceHeight: image.height)
                : nil
            return FrameResult(
                precision: item.precision, order: i,
                name: (item.frame.path as NSString).lastPathComponent,
                metrics: CorpusScoring.score(
                    detected: detected, painted: painted, precision: item.precision),
                reduced: input.reduced, overlay: overlay)
        }
        return rows(s, path: "per-frame", results, work, precision)
    }

    /// The painter's band fit on every frame with a `combined-band` record; empty when there is none.
    private func bandGuided(_ s: CorpusSample, _ work: [Work],
                            _ precision: Precision, _ keepOverlay: Bool) async throws -> [Evaluated] {
        struct Item: Sendable {
            let frame: CorpusFrame; let mask: String; let precision: Precision; let band: String
        }
        var items: [Item] = []
        for record in s.interaction.sorted(by: { $0.frame < $1.frame })
        where record.method == Submission.bandMethod {
            guard let band = record.bandPath else {
                throw CorpusError("Corpus sample \(s.id): the band record of \(record.frame) has no band")
            }
            guard let hit = work.first(where: {
                ($0.frame.path as NSString).lastPathComponent == record.frame
            }) else {
                throw CorpusError("Corpus sample \(s.id): the interaction record names \(record.frame), "
                                    + "which is not a masked frame")
            }
            items.append(Item(frame: hit.frame, mask: hit.mask, precision: hit.precision, band: band))
        }
        guard !items.isEmpty else { return [] }
        let results = try await concurrently(items) { i, item -> FrameResult in
            let input = inputPath(item.frame)
            let image = try loadImage(input.path)
            let painted = try fit(loadMask(item.mask), width: image.width, height: image.height,
                                  maskPath: item.mask)
            let band = try fit(loadMask(item.band), width: image.width, height: image.height,
                               maskPath: item.band)
            var top = [Int32](repeating: -1, count: image.width)
            var bottom = top
            for x in 0..<image.width {
                for y in 0..<image.height where band.sky[y * image.width + x] {
                    if top[x] < 0 { top[x] = Int32(y) }
                    bottom[x] = Int32(y)
                }
            }
            let detected = try await bandLine(s, image: image, path: input.path, top: top, bottom: bottom)
            let overlay = keepOverlay
                ? try Overlay(image: image, painted: painted.horizonRows(),
                              detected: detected.horizonRows(), sourceHeight: image.height)
                : nil
            return FrameResult(
                precision: item.precision, order: i,
                name: (item.frame.path as NSString).lastPathComponent,
                metrics: CorpusScoring.score(
                    detected: detected, painted: painted, precision: item.precision),
                reduced: input.reduced, overlay: overlay)
        }
        return rows(s, path: "band-guided", results, work, precision)
    }

    /// The automatic mask star showed on every recorded frame, scored as stored; no detector runs.
    /// Empty when the sample has no interaction records.
    private func firstFit(_ s: CorpusSample, _ work: [Work],
                          _ precision: Precision, _ keepOverlay: Bool) async throws -> [Evaluated] {
        struct Item: Sendable {
            let frame: CorpusFrame; let mask: String; let precision: Precision; let first: String
            let starVersion: String
        }
        var items: [Item] = []
        for record in s.interaction.sorted(by: { $0.frame < $1.frame }) {
            guard let hit = work.first(where: {
                ($0.frame.path as NSString).lastPathComponent == record.frame
            }) else {
                throw CorpusError("Corpus sample \(s.id): the interaction record names \(record.frame), "
                                    + "which is not a masked frame")
            }
            items.append(Item(frame: hit.frame, mask: hit.mask, precision: hit.precision,
                              first: record.firstMaskPath, starVersion: record.starVersion))
        }
        guard !items.isEmpty else { return [] }
        let results = try await concurrently(items) { i, item -> FrameResult in
            let input = inputPath(item.frame)
            let image = try loadImage(input.path)
            let painted = try fit(loadMask(item.mask), width: image.width, height: image.height,
                                  maskPath: item.mask)
            let detected = try fit(loadMask(item.first), width: image.width, height: image.height,
                                   maskPath: item.first)
            let overlay = keepOverlay
                ? try Overlay(image: image, painted: painted.horizonRows(),
                              detected: detected.horizonRows(), sourceHeight: image.height)
                : nil
            return FrameResult(
                precision: item.precision, order: i,
                name: (item.frame.path as NSString).lastPathComponent,
                metrics: CorpusScoring.score(
                    detected: detected, painted: painted, precision: item.precision),
                reduced: input.reduced, overlay: overlay)
        }
        return rows(s, path: "first-fit", results, work, precision).map { evaluated in
            var evaluated = evaluated
            let versions = items.filter { $0.precision.rawValue == evaluated.row.precision }
                .map(\.starVersion)
            evaluated.row.starVersions = Array(Set(versions)).sorted()
            return evaluated
        }
    }

    private func temporal(_ s: CorpusSample, maskPath: String, _ precision: Precision,
                          _ keepOverlay: Bool) async throws -> Evaluated {
        let frames = s.frames.sorted { $0.index < $1.index }
        let loaded = try await concurrently(frames) { _, frame -> (PixelatedImage, Int, Int, Bool) in
            let input = inputPath(frame)
            let image = try loadImage(input.path)
            guard let working = TemporalHorizonDetector.workingImage(of: image) else {
                throw CorpusError("Cannot make a working image of \(input.path)")
            }
            return (working, image.width, image.height, input.reduced)
        }
        let width = loaded[0].1, height = loaded[0].2
        guard loaded.allSatisfy({ $0.1 == width && $0.2 == height }) else {
            throw CorpusError("Corpus sample \(s.id): its frames differ in size")
        }
        let found = try await detectors.temporal(loaded.map(\.0), width, height)
        guard found.line.count == width else {
            throw CorpusError("Corpus sample \(s.id): the temporal line has \(found.line.count) columns, "
                                + "not \(width)")
        }
        let painted = try fit(loadMask(maskPath), width: width, height: height, maskPath: maskPath)
        let detected = SkyMask(rows: found.line, height: height)
        let overlay = keepOverlay
            ? try Overlay(image: found.clean, painted: painted.horizonRows(),
                          detected: found.line, sourceHeight: height)
            : nil
        return Evaluated(
            row: row(s, path: "temporal", precision, reduced: loaded.map(\.3),
                     metrics: CorpusScoring.score(detected: detected, painted: painted, precision: precision),
                     frames: nil, frameCount: frames.count),
            overlay: overlay)
    }

    private func cacheKey(_ s: CorpusSample) -> String? {
        guard cacheDir != nil, masksDir == nil, dumpMasksDir == nil, let code = cacheCodeKey else { return nil }
        return EvalCache.key(sample: s, codeKey: code, full: full)
    }

    // MARK: A whole run

    /// Loads the corpus, evaluates the chosen samples and writes `results.json`, `summary.md`
    /// and `overlays/` into `outDir`.
    @discardableResult
    func run(root: String, manifestPath: String, split: SplitChoice = .all, only: String? = nil,
             verify: Bool = false, outDir: String, starSHA: String,
             progress: @Sendable (String) -> Void = { _ in }) async throws -> EvalResults {
        var samples = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: verify)
        let manifestSHA = try CorpusLoader.sha256Hex(path: manifestPath)
        if split != .all { samples = samples.filter { $0.split == split.rawValue } }
        if let only {
            samples = samples.filter { $0.id == only }
            guard let found = samples.first else {
                throw CorpusError("No sample \(only) in split \(split.rawValue)")
            }
            // One holdout sample's aggregate would be its own row.
            guard found.split != "holdout" else {
                throw CorpusError("--only cannot name a holdout sample: holdout scores are aggregates only")
            }
        }

        var rows: [String: [EvalSampleRow]] = [:]
        var overlays: [String: [(badness: Double, id: String, overlay: Overlay)]] = [:]
        for (i, sample) in samples.enumerated() {
            let shown = sample.split == "dev" ? sample.id : "a holdout sample"
            progress("[\(i + 1)/\(samples.count)] \(shown)")
            let results: [Evaluated]
            let key = cacheKey(sample)
            if let key, let dir = cacheDir, let hit = EvalCache.load(dir: dir, key: key) {
                progress("  cached")
                results = hit
            } else {
                results = try await evaluate(sample)
                if let key, let dir = cacheDir { EvalCache.store(results, dir: dir, key: key) }
            }
            for result in results {
                rows[sample.split, default: []].append(result.row)
                guard let overlay = result.overlay else { continue }
                var list = overlays[result.row.category, default: []]
                list.append((CorpusScoring.badness(result.row.metrics), result.row.id, overlay))
                list.sort { $0.badness != $1.badness ? $0.badness > $1.badness : $0.id < $1.id }
                overlays[result.row.category] = Array(list.prefix(Self.overlaysPerCategory))
            }
        }

        var splits: [String: EvalSplit] = [:]
        for name in split == .all ? ["dev", "holdout"] : [split.rawValue] {
            splits[name] = EvalSplit(rows: rows[name] ?? [], keepRows: name == "dev")
        }
        let results = EvalResults(
            starSHA: starSHA, manifestSHA256: manifestSHA, inputMode: full ? "full" : "reduced",
            requestedSplit: split.rawValue, only: only, splits: splits,
            method: masksDir.map { _ in "precomputed-masks" })

        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let out = outDir as NSString
        // Overlays of an earlier run into the same directory would read as this run's.
        let overlayDir = out.appendingPathComponent("overlays")
        if fm.fileExists(atPath: overlayDir) { try fm.removeItem(atPath: overlayDir) }
        for (category, list) in overlays {
            let dir = (overlayDir as NSString)
                .appendingPathComponent(category.replacingOccurrences(of: "/", with: "_"))
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (rank, entry) in list.enumerated() {
                let name = String(format: "%02d-", rank + 1) + entry.id + ".png"
                try entry.overlay.write(to: (dir as NSString).appendingPathComponent(name))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(results).write(
            to: URL(fileURLWithPath: out.appendingPathComponent("results.json")), options: .atomic)
        try Self.summary(results).write(
            toFile: out.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        return results
    }

    static func summary(_ r: EvalResults) -> String {
        var lines = [
            "# Horizon corpus evaluation",
            "",
            "- star: `\(r.starSHA)`",
            "- manifest sha256: `\(r.manifestSHA256)`",
            "- input: \(r.inputMode); split: \(r.requestedSplit)" + (r.only.map { "; only: \($0)" } ?? ""),
        ]
        if let method = r.method { lines.append("- method: \(method) (temporal and band-simulated paths skipped)") }
        func cell(_ m: Metrics) -> String {
            m.keys.sorted().map { "\($0)=" + String(format: "%.3f", m[$0]!) }.joined(separator: " ")
        }
        func table(_ aggregates: [String: EvalAggregate]) {
            lines += ["| category | samples | frames | metrics |", "|---|---|---|---|"]
            for key in aggregates.keys.sorted() {
                let a = aggregates[key]!
                lines.append("| \(key) | \(a.samples) | \(a.frames) | \(cell(a.metrics)) |")
            }
        }
        for name in r.splits.keys.sorted() {
            let split = r.splits[name]!
            lines += ["", "## \(name)", ""]
            if split.aggregates.isEmpty {
                lines.append("No samples.")
                continue
            }
            table(split.aggregates)
            for tag in split.tags.keys.sorted() {
                lines += ["", "### \(name), tag \(tag)", ""]
                table(split.tags[tag]!)
            }
            if let samples = split.samples {
                lines += ["", "### \(name) samples, worst first", "",
                          "| category | sample | frames | metrics |", "|---|---|---|---|"]
                let ordered = samples.sorted {
                    if $0.category != $1.category { return $0.category < $1.category }
                    return CorpusScoring.badness($0.metrics) > CorpusScoring.badness($1.metrics)
                }
                for s in ordered {
                    lines.append("| \(s.category) | \(s.id) | \(s.frameCount) | \(cell(s.metrics)) |")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// HEAD of the checkout this tool was built from, `-dirty` when tracked files differ.
    static func starSHA(
        directory: String = EvalCache.sourceDirectory
    ) throws -> String {
        func git(_ args: [String]) throws -> String {
            guard let data = EvalCache.runGit(args, in: directory) else {
                throw CorpusError("git \(args.joined(separator: " ")) failed in \(directory)")
            }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let sha = try git(["rev-parse", "HEAD"])
        let changes = try git(["status", "--porcelain", "--untracked-files=no"])
        return changes.isEmpty ? sha : sha + "-dirty"
    }
}

// MARK: - Subcommand

struct CorpusEval: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "corpus-eval",
        abstract: "Score star's horizon detection on the horizon corpus"
    )

    @Option(name: .long, help: "dev, holdout or all (holdout output is aggregates only)")
    var split: SplitChoice = .all

    @Flag(name: .long, help: "Use frames-reduced/ where present (the default)")
    var reduced = false

    @Flag(name: .long, help: "Use the original frames")
    var full = false

    @Option(name: .long, help: "Output directory")
    var out: String = "corpus-eval-out"

    @Option(name: .long, help: "Evaluate one dev sample id")
    var only: String?

    @Option(name: .shortAndLong, help: "Frames processed at once")
    var jobs: Int = 4

    @Option(name: .long, help: "Corpus root (default: $STAR_HORIZON_CORPUS, else /mammoth/star_horizon_test_data)")
    var corpusRoot: String?

    @Option(name: .long, help: "Manifest (default: horizon_test_bench/corpus/manifest.json)")
    var manifest: String?

    @Option(name: .long, help: "Score precomputed masks <dir>/<sample id>/<frame stem>.png (white = sky) instead of the shipped detector")
    var masksDir: String?

    @Option(name: .long, help: "Write the shipped detector's dev masks to <dir>/<sample id>/<frame stem>.png")
    var dumpMasks: String?

    @Option(name: .long, help: "Per-sample result cache (default: ~/Library/Caches/star-horizon-eval)")
    var cacheDir: String?

    @Flag(name: .long, help: "Do not read or write the per-sample result cache")
    var noCache = false

    @Flag(name: .long, help: "Also check the sha256 of every listed file")
    var verify = false

    func validate() throws {
        if reduced && full { throw ValidationError("--reduced and --full exclude each other") }
        if jobs < 1 { throw ValidationError("--jobs must be at least 1") }
    }

    mutating func run() async throws {
        var evaluator = CorpusEvaluator(full: full, jobs: jobs, masksDir: masksDir,
                                       dumpMasksDir: dumpMasks)
        if !noCache {
            evaluator.cacheDir = cacheDir ?? (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Caches/star-horizon-eval")
            evaluator.cacheCodeKey = EvalCache.codeFingerprint()
        }
        let results = try await evaluator.run(
            root: CorpusLoader.resolveRoot(option: corpusRoot),
            manifestPath: manifest ?? CorpusLoader.defaultManifestPath,
            split: split, only: only, verify: verify, outDir: out,
            starSHA: try CorpusEvaluator.starSHA(),
            progress: { print($0); fflush(stdout) })
        print(CorpusEvaluator.summary(results))
        print("Written to \(out)")
    }
}
