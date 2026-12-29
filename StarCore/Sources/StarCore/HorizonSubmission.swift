import Foundation
import StarCppBridge
import logging
#if canImport(CryptoKit)
import CryptoKit
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// Builds a horizon submission folder (schema 2, `StarCore/Schemas/horizon-submission-2.schema.json`)
// from an open sequence and its painted reference horizon.  Nothing here touches the network.
//
//   <staging>/<id>/submission.json
//   <staging>/<id>/overlay.jpg          the first masked frame with the mask's edge, for review
//   <staging>/<id>/frames/              masked frames (and full-resolution extras): the original
//                                       bytes, unless they carry location metadata
//   <staging>/<id>/frames-reduced/      extras sent only reduced: long edge 3200 at most,
//                                       lossless, same bit depth.  A file in frames/ gets no
//                                       reduced copy: ingest makes those.
//   <staging>/<id>/masks/               painted masks, 8-bit, white = sky
//   <staging>/<id>/auto-masks/          the automatic masks from before the user's edit
//   <staging>/<id>/interaction/         per painted frame, the painted band and the first mask

public enum HorizonSubmissionPrecision: String, Sendable, CaseIterable {
    case exact
    /// What the mask calls sky is sky, but some sky may be marked ground.
    case approximate
}

/// What one painted frame of a moving sequence says about itself.
public struct HorizonFrameDetails: Sendable, Equatable {
    /// nil = the set's precision.
    public var precision: HorizonSubmissionPrecision?
    /// The frame's whole list, replacing the set's.
    public var tags: [String]

    public init(precision: HorizonSubmissionPrecision? = nil, tags: [String] = []) {
        self.precision = precision
        self.tags = tags
    }
}

public struct HorizonSubmissionOptions: Sendable {
    public static let extraFrameChoices = [0, 1, 8, 24, 48]
    /// The most frames, painted and extra together, in a stationary submission.
    public static let maxStationaryFrames = 48
    /// The scene tags both apps offer, in the order they show and send them.
    public static let tagOrder = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
                                  "lit_foreground", "dark_foreground", "water", "city_lights"]

    /// Unpainted frames to add from a stationary sequence, one of `extraFrameChoices`; fewer
    /// are added when the painted frames leave less room under `maxStationaryFrames`.
    /// A moving sequence sends only its painted frames.
    public var extraFrames: Int
    /// Send the extras at full resolution, not reduced.
    public var fullResolutionExtras: Bool
    public var precision: HorizonSubmissionPrecision?
    public var tags: [String]
    public var notes: String
    /// The grant the submitter agreed to.
    public var licence: String
    /// The shoot this sequence belongs to; the sequence's name when nil.
    public var sceneGroup: String?
    /// The painted frames of a moving sequence to send, by index; nil = every one.  A
    /// stationary sequence ignores it.
    public var frames: [Int]?
    /// Per frame index of a moving sequence, where a frame differs from the set.  A
    /// stationary sequence ignores it.
    public var frameDetails: [Int: HorizonFrameDetails]

    public init(licence: String,
                extraFrames: Int = 0,
                fullResolutionExtras: Bool = false,
                precision: HorizonSubmissionPrecision? = nil,
                tags: [String] = [],
                notes: String = "",
                sceneGroup: String? = nil,
                frames: [Int]? = nil,
                frameDetails: [Int: HorizonFrameDetails] = [:])
    {
        self.licence = licence
        self.extraFrames = extraFrames
        self.fullResolutionExtras = fullResolutionExtras
        self.precision = precision
        self.tags = tags
        self.notes = notes
        self.sceneGroup = sceneGroup
        self.frames = frames
        self.frameDetails = frameDetails
    }
}

public enum HorizonSubmissionError: Error, Equatable, Sendable {
    case nothingPainted
    /// A chosen frame that has no painting.
    case notPainted(Int)
    case invalidExtraFrameCount(Int)
    case noFrames
    /// Not a JPEG, TIFF or PNG of 8 or 16 bits.
    case unsupportedFrame(String)
    case unreadable(String)
    /// A frame or mask whose size differs from the sequence's.
    case wrongSize(file: String, width: Int, height: Int)
    /// A mask that is all sky or all ground.
    case uniformMask(String)
    /// Two frames whose files differ only in extension or case.
    case duplicateName(String)
    case writeFailed(String)
}

/// What `write` would send.
public struct HorizonSubmissionPlan: Sendable, Equatable {
    /// Frame indices, ascending.
    public let maskedFrames: [Int]
    public let extraFrames: [Int]
    public let estimatedBytes: Int
}

public struct HorizonSubmission: Sendable, Equatable {
    /// A random UUID, to be shown to the user for deletion requests.
    public let id: String
    public let directory: URL
}

public struct HorizonSubmissionBuilder: Sendable {

    public static let reducedLongEdge = 3200
    public static let overlayLongEdge = 800

    let config: Config
    let imageSequence: ImageSequence

    public init(config: Config, imageSequence: ImageSequence) {
        self.config = config
        self.imageSequence = imageSequence
    }

    /// Choose the frames and estimate how many bytes `write` will produce.  Encodes a few
    /// frames and the masks into a temporary directory, which it removes.
    public func plan(_ options: HorizonSubmissionOptions) async throws -> HorizonSubmissionPlan {
        let layout = try await layout(options)
        let scratch = FileManager.default.temporaryDirectory
          .appendingPathComponent("star-horizon-estimate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var total = 0
        // generated frame files, by how they are made
        var unknown: [Treatment: [(frame: FrameEntry, output: Output)]] = [:]
        for frame in layout.frames {
            let output = frame.output
            if let bytes = output.bytes {
                total += bytes
            } else {
                unknown[output.treatment, default: []].append((frame, output))
            }
        }
        for (_, group) in unknown {
            var sampled = 0
            let samples = Set([0, group.count / 2, group.count - 1]).sorted()
            for (n, i) in samples.enumerated() {
                try Task.checkCancellation()
                let (frame, output) = group[i]
                let image = try await decode(frame, layout: layout)
                let url = scratch.appendingPathComponent(
                  "\(n)-\(output.file.pathLastComponent)")
                try await encode(image, output.treatment, to: url)
                sampled += try size(of: url)
                try? FileManager.default.removeItem(at: url)
            }
            total += sampled * group.count / samples.count
        }

        let masks = try await writeMasks(layout, into: scratch)
        for file in masks.masks.map(\.file) + masks.automatic.map(\.file)
              + masks.interaction.flatMap(\.files)
        {
            total += try size(of: scratch.appendingPathComponent(file))
        }
        total += try await writeOverlay(layout, into: scratch)
        let placeholder = String(repeating: "0", count: 64)
        total += try json(
          id: UUID().uuidString.lowercased(), layout: layout, options: options,
          frameSHAs: layout.frames.map { _ in placeholder }, masks: masks).count

        return HorizonSubmissionPlan(maskedFrames: layout.indices(role: "masked"),
                                     extraFrames: layout.indices(role: "extra"),
                                     estimatedBytes: total)
    }

    /// Write `<stagingDirectory>/<id>/`.  Nothing is left behind when it fails.
    public func write(_ options: HorizonSubmissionOptions,
                      to stagingDirectory: URL) async throws -> HorizonSubmission
    {
        let layout = try await layout(options)
        let id = UUID().uuidString.lowercased()
        let directory = stagingDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: directory) } }

        // masks first: a bad one is found before any frame is encoded
        let masks = try await writeMasks(layout, into: directory)

        var shas: [String] = []
        for frame in layout.frames {
            try Task.checkCancellation()
            // a masked frame is decoded even when only copied, to check the mask fits it
            var image: PixelatedImage?
            if frame.role == "masked" || frame.output.bytes == nil {
                image = try await decode(frame, layout: layout)
            }
            let url = directory.appendingPathComponent(frame.output.file)
            try createParent(of: url)
            switch frame.output.treatment {
            case .copy:
                try write(try await read(frame.source), to: url)
            case .stripJPEG:
                try write(try await strippedJPEG(frame.source), to: url)
            case .reencode, .reducedOnly:
                guard let image else { throw HorizonSubmissionError.unreadable(frame.name) }
                try await encode(image, frame.output.treatment, to: url)
            }
            shas.append(Self.sha256Hex(try await read(url.path)))
        }

        _ = try await writeOverlay(layout, into: directory)
        try write(try json(id: id, layout: layout, options: options, frameSHAs: shas, masks: masks),
                  to: directory.appendingPathComponent("submission.json"))
        finished = true
        return HorizonSubmission(id: id, directory: directory)
    }

    // MARK: - Layout

    private enum Treatment: Hashable, Sendable {
        /// The original bytes.
        case copy
        /// A JPEG with its metadata segments removed.
        case stripJPEG
        /// A TIFF or PNG decoded and written again, which leaves its metadata behind.
        case reencode
        /// An extra sent only reduced (at its own size when that is small).
        case reducedOnly
    }

    private struct Output: Sendable {
        let file: String
        let treatment: Treatment
        /// Known before writing for `copy` and `stripJPEG`.
        let bytes: Int?
    }

    private struct FrameEntry: Sendable {
        let index: Int
        let name: String
        let source: String
        let role: String
        let output: Output
        var file: String { output.file }
    }

    private struct MaskSource: Sendable {
        let file: String
        let source: String
        /// `all`, else a frame name.
        let appliesTo: String
        var paintedOn: [String]? = nil
    }

    /// A painted frame's interaction record on disk.
    private struct InteractionSource: Sendable {
        let frame: String
        let directory: URL
    }

    private struct Layout: Sendable {
        let kind: String
        let frameCount: Int
        let width: Int
        let height: Int
        let bitDepth: Int
        let format: String
        let frames: [FrameEntry]
        let masks: [MaskSource]
        let automaticMasks: [MaskSource]
        let interactions: [InteractionSource]

        func indices(role: String) -> [Int] {
            frames.filter { $0.role == role }.map(\.index)
        }
    }

    private func layout(_ options: HorizonSubmissionOptions) async throws -> Layout {
        guard HorizonSubmissionOptions.extraFrameChoices.contains(options.extraFrames) else {
            throw HorizonSubmissionError.invalidExtraFrameCount(options.extraFrames)
        }
        let paths = imageSequence.filenames
        guard !paths.isEmpty else { throw HorizonSubmissionError.noFrames }
        guard let referencePath = config.dirForImage(ofType: .userHorizon, atSize: .original)
        else { throw HorizonSubmissionError.nothingPainted }
        let references = Set((try? FileManager.default.contentsOfDirectory(atPath: referencePath))
                               ?? [])
        let names = paths.map { removePath(fromString: $0) }

        // frame index -> its painted file in horizonReference/
        var painted: [Int: String] = [:]
        for (index, name) in names.enumerated() {
            for candidate in [ImageAccessor.losslessIntermediateName(name), name]
              where candidate != HorizonAutomaticMask.staticName && references.contains(candidate)
            {
                painted[index] = "\(referencePath)/\(candidate)"
                break
            }
        }
        let moving = config.tripodHeadWasMoving
        // a stationary sequence's reference.tiff without a painted frame is the automatic merge
        guard !painted.isEmpty,
              moving || references.contains(HorizonAutomaticMask.staticName)
        else { throw HorizonSubmissionError.nothingPainted }

        var chosen = painted.keys.sorted()
        if moving, let frames = options.frames {
            chosen = Set(frames).sorted()
            guard !chosen.isEmpty else { throw HorizonSubmissionError.nothingPainted }
            if let missing = chosen.first(where: { painted[$0] == nil }) {
                throw HorizonSubmissionError.notPainted(missing)
            }
        }

        let limit = HorizonSubmissionOptions.maxStationaryFrames
        // a stationary sequence has one mask, so painted frames past the limit add nothing
        let masked = moving ? chosen : Self.evenlySpaced(limit, of: chosen)
        let unpainted = names.indices.filter { painted[$0] == nil }
        let extras = moving ? [] : Self.evenlySpaced(
          min(options.extraFrames, limit - masked.count), of: unpainted)

        let first = masked[0]
        let firstImage = try await decode(index: first, path: paths[first], name: names[first])
        let width = firstImage.width, height = firstImage.height

        var frames: [FrameEntry] = []
        var stems = Set<String>()
        for index in (masked + extras).sorted() {
            try Task.checkCancellation()
            let name = names[index]
            let stem = name.pathDeletingExtension
            guard stems.insert(stem.lowercased()).inserted else {
                throw HorizonSubmissionError.duplicateName(stem)
            }
            try await imageSequence.source.waitUntilAvailable(index)
            let path = paths[index]
            let data = try await read(path)
            guard let format = HorizonSubmissionMetadata.format(of: data) else {
                throw HorizonSubmissionError.unsupportedFrame(name)
            }
            let role = painted[index] != nil ? "masked" : "extra"
            // the name a re-encoded copy goes under
            let ext = name.pathFileExtension.lowercased()
            let lossless: String
            switch format {
            case .tiff: lossless = ext == "tif" || ext == "tiff" ? name : stem + ".tif"
            case .png:  lossless = ext == "png" ? name : stem + ".png"
            case .jpeg: lossless = stem + ".png"
            }

            let output: Output
            if role == "masked" || options.fullResolutionExtras {
                let located = await NativeWork.run {
                    HorizonSubmissionMetadata.carriesLocation(data)
                }
                if !located {
                    output = Output(file: "frames/\(name)", treatment: .copy, bytes: data.count)
                } else if format == .jpeg {
                    let stripped = try await strippedJPEG(path)
                    output = Output(file: "frames/\(name)", treatment: .stripJPEG,
                                    bytes: stripped.count)
                } else {
                    output = Output(file: "frames/\(lossless)", treatment: .reencode, bytes: nil)
                }
            } else {
                output = Output(file: "frames-reduced/\(lossless)", treatment: .reducedOnly,
                                bytes: nil)
            }
            frames.append(FrameEntry(index: index, name: name, source: path, role: role,
                                     output: output))
        }

        let automaticDir = HorizonAutomaticMask.directory(config)
        var masks: [MaskSource] = []
        var automatic: [MaskSource] = []
        func addAutomatic(_ sourceName: String, file: String, appliesTo: String) {
            let source = "\(automaticDir)/\(sourceName)"
            if FileManager.default.fileExists(atPath: source) {
                automatic.append(MaskSource(file: file, source: source, appliesTo: appliesTo))
            }
        }
        if moving {
            for index in masked {
                let name = names[index]
                let file = name.pathDeletingExtension + ".tif"
                masks.append(MaskSource(file: "masks/\(file)", source: painted[index]!,
                                        appliesTo: name))
                addAutomatic(ImageAccessor.losslessIntermediateName(name),
                             file: "auto-masks/\(file)", appliesTo: name)
            }
        } else {
            masks.append(MaskSource(
                           file: "masks/reference.tif",
                           source: "\(referencePath)/\(HorizonAutomaticMask.staticName)",
                           appliesTo: "all", paintedOn: masked.map { names[$0] }))
            addAutomatic(HorizonAutomaticMask.staticName, file: "auto-masks/reference.tif",
                         appliesTo: "all")
        }

        let interactions = masked.compactMap { index -> InteractionSource? in
            let directory = HorizonInteractionStore.directory(
              referenceDir: URL(fileURLWithPath: referencePath),
              frameFileName: ImageAccessor.losslessIntermediateName(names[index]))
            guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
            return InteractionSource(frame: names[index], directory: directory)
        }

        return Layout(kind: moving ? "moving" : "stationary",
                      frameCount: paths.count,
                      width: width, height: height,
                      bitDepth: firstImage.bitsPerComponent,
                      format: names[first].pathFileExtension.lowercased(),
                      frames: frames, masks: masks, automaticMasks: automatic,
                      interactions: interactions)
    }

    /// `count` of `items`, first and last included, evenly spaced; all of them when there are
    /// no more than that.
    static func evenlySpaced(_ count: Int, of items: [Int]) -> [Int] {
        guard count > 0 else { return [] }
        guard items.count > count else { return items }
        guard count > 1 else { return [items[0]] }
        return (0..<count).map {
            items[Int((Double($0) * Double(items.count - 1) / Double(count - 1)).rounded())]
        }
    }

    // MARK: - Frames

    private func decode(index: Int, path: String, name: String) async throws -> PixelatedImage {
        try await imageSequence.source.waitUntilAvailable(index)
        let image = try await NativeWork.runUnlessCancelled { PixelatedImage(filename: path) }
        guard let image else { throw HorizonSubmissionError.unreadable(name) }
        guard image.bitsPerComponent == 8 || image.bitsPerComponent == 16 else {
            throw HorizonSubmissionError.unsupportedFrame(name)
        }
        return image
    }

    private func decode(_ frame: FrameEntry, layout: Layout) async throws -> PixelatedImage {
        let image = try await decode(index: frame.index, path: frame.source, name: frame.name)
        guard image.width == layout.width, image.height == layout.height else {
            throw HorizonSubmissionError.wrongSize(file: frame.name, width: image.width,
                                                   height: image.height)
        }
        return image
    }

    /// Write `image` losslessly, shrunk (area averaged, same depth) for a reduced-only extra.
    private func encode(_ image: PixelatedImage, _ treatment: Treatment,
                        to url: URL) async throws
    {
        try createParent(of: url)
        let path = url.path
        let written = try await NativeWork.runUnlessCancelled { () -> Bool in
            var output = image
            if treatment != .reencode,
               max(image.width, image.height) > Self.reducedLongEdge
            {
                let size = Self.fit(width: image.width, height: image.height,
                                    longEdge: Self.reducedLongEdge)
                guard let scaled = image.downScaleTo(width: UInt(size.width),
                                                     height: UInt(size.height))
                else { return false }
                output = scaled
            }
            return output.writeTIFFEncoding(toFilename: path)
        }
        guard written else { throw HorizonSubmissionError.writeFailed(url.lastPathComponent) }
    }

    static func fit(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > longEdge else { return (width, height) }
        let scale = Double(longEdge) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    private func strippedJPEG(_ path: String) async throws -> Data {
        let data = try await read(path)
        let stripped = await NativeWork.run { () -> Data? in
            guard let stripped = HorizonSubmissionMetadata.strippedJPEG(data),
                  // never send a file that still says where it was taken
                  !HorizonSubmissionMetadata.carriesLocation(stripped)
            else { return nil }
            return stripped
        }
        guard let stripped else {
            throw HorizonSubmissionError.unsupportedFrame(removePath(fromString: path))
        }
        return stripped
    }

    // MARK: - Masks and overlay

    private struct MaskFile: Sendable {
        let file: String
        let sha256: String
        let appliesTo: String
        let paintedOn: [String]?

        var json: [String: Any] {
            var out: [String: Any] = ["file": file, "sha256": sha256, "applies_to": appliesTo]
            if let paintedOn { out["painted_on"] = paintedOn }
            return out
        }
    }

    private struct InteractionFile: Sendable {
        let frame: String
        let method: String
        let starVersion: String
        let band: MaskFile?
        let firstMask: MaskFile

        var files: [String] { (band.map { [$0.file] } ?? []) + [firstMask.file] }

        var json: [String: Any] {
            func entry(_ mask: MaskFile) -> [String: Any] {
                ["file": mask.file, "sha256": mask.sha256]
            }
            return ["frame": frame, "method": method, "star_version": starVersion,
                    "band": band.map(entry) as Any? ?? NSNull(), "first_mask": entry(firstMask)]
        }
    }

    private struct MaskFiles: Sendable {
        var masks: [MaskFile] = []
        var automatic: [MaskFile] = []
        var interaction: [InteractionFile] = []
    }

    /// A mask file as sky (true) or ground per pixel, thresholded at half its stored range.
    /// (Not `asHorizonMask`, which stretches a 16-bit image.)
    private static func sky(of image: PixelatedImage) -> [Bool]? {
        let count = image.width * image.height
        let channels = image.componentsPerPixel
        let colours = min(channels, 3)
        let row = image.bytesPerRow / (image.bitsPerComponent / 8)
        var sky = [Bool](repeating: false, count: count)
        func threshold<T: FixedWidthInteger>(_ buffer: UnsafeBufferPointer<T>) {
            let half = Int(T.max) / 2
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let offset = y * row + x * channels
                    var sum = 0
                    for c in 0..<colours { sum += Int(buffer[offset + c]) }
                    sky[y * image.width + x] = sum / colours > half
                }
            }
        }
        switch image.imageData {
        case .eightBit(let buffer): threshold(buffer)
        case .sixteenBit(let buffer): threshold(buffer)
        case .thirtyTwoBit: return nil
        }
        return sky
    }

    private static func image(_ pixels: [UInt8], width: Int, height: Int,
                              channels: Int) -> PixelatedImage?
    {
        var pixels = pixels
        return pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return PixelatedImage(mat: MatWrapper(
              width: width, height: height,
              cvType: MatWrapper.cvType(forBitsPerComponent: 8,
                                        componentsPerPixel: Int32(channels)),
              bytesPerRow: width * channels, data: base, takeOwnership: true))
        }
    }

    private func readMask(_ source: MaskSource,
                          layout: Layout) async throws -> (sky: [Bool], uniform: Bool)
    {
        let path = source.source
        let image = try await NativeWork.runUnlessCancelled { PixelatedImage(filename: path) }
        guard let image else { throw HorizonSubmissionError.unreadable(source.file) }
        guard image.width == layout.width, image.height == layout.height else {
            throw HorizonSubmissionError.wrongSize(file: source.file, width: image.width,
                                                   height: image.height)
        }
        let sky = try await NativeWork.runUnlessCancelled { Self.sky(of: image) }
        guard let sky, let first = sky.first else {
            throw HorizonSubmissionError.unreadable(source.file)
        }
        return (sky, !sky.contains(!first))
    }

    private func writeMask(_ source: MaskSource, sky: [Bool], layout: Layout,
                           into directory: URL) async throws -> MaskFile
    {
        let url = directory.appendingPathComponent(source.file)
        try createParent(of: url)
        let path = url.path
        let width = layout.width, height = layout.height
        let written = try await NativeWork.runUnlessCancelled { () -> Bool in
            Self.image(sky.map { $0 ? 255 : 0 }, width: width, height: height, channels: 1)?
              .writeTIFFEncoding(toFilename: path) ?? false
        }
        guard written else { throw HorizonSubmissionError.writeFailed(source.file) }
        return MaskFile(file: source.file, sha256: Self.sha256Hex(try await read(path)),
                        appliesTo: source.appliesTo, paintedOn: source.paintedOn)
    }

    /// One frame's interaction record, rewritten under `interaction/`.  Throws before
    /// writing anything when the record or one of its masks cannot be used.
    private func writeInteraction(_ source: InteractionSource, layout: Layout,
                                  into directory: URL) async throws -> InteractionFile
    {
        guard let record = HorizonInteractionStore.record(in: source.directory) else {
            throw HorizonSubmissionError.unreadable(HorizonInteractionStore.recordName)
        }
        let stem = source.frame.pathDeletingExtension
        func mask(_ name: String, _ suffix: String) -> MaskSource {
            MaskSource(file: "interaction/\(stem)-\(suffix).tif",
                       source: source.directory.appendingPathComponent(name).path,
                       appliesTo: source.frame)
        }
        let firstSource = mask(HorizonInteractionStore.firstName, "first")
        let first = try await readMask(firstSource, layout: layout).sky
        var band: (source: MaskSource, white: [Bool])?
        if record.method == .combinedBand {
            let bandSource = mask(HorizonInteractionStore.bandName, "band")
            band = (bandSource, try await readMask(bandSource, layout: layout).sky)
        }
        var bandFile: MaskFile?
        if let band {
            bandFile = try await writeMask(band.source, sky: band.white, layout: layout,
                                           into: directory)
        }
        return InteractionFile(
          frame: source.frame, method: record.method.rawValue, starVersion: record.starVersion,
          band: bandFile,
          firstMask: try await writeMask(firstSource, sky: first, layout: layout,
                                         into: directory))
    }

    /// The painted masks, which must fit and mark both sky and ground, and the automatic
    /// ones and the interaction records, which are sent as they were; one that cannot be
    /// used is left out.
    private func writeMasks(_ layout: Layout, into directory: URL) async throws -> MaskFiles {
        var masks: [MaskFile] = []
        for source in layout.masks {
            try Task.checkCancellation()
            let mask = try await readMask(source, layout: layout)
            guard !mask.uniform else { throw HorizonSubmissionError.uniformMask(source.file) }
            masks.append(try await writeMask(source, sky: mask.sky, layout: layout,
                                             into: directory))
        }
        var automatic: [MaskFile] = []
        for source in layout.automaticMasks {
            try Task.checkCancellation()
            do {
                let mask = try await readMask(source, layout: layout)
                automatic.append(try await writeMask(source, sky: mask.sky, layout: layout,
                                                     into: directory))
            } catch let error as HorizonSubmissionError {
                Log.w("leaving the automatic mask \(source.file) out of a horizon submission: \(error)")
            }
        }
        var interaction: [InteractionFile] = []
        for source in layout.interactions {
            try Task.checkCancellation()
            do {
                interaction.append(try await writeInteraction(source, layout: layout,
                                                              into: directory))
            } catch let error as HorizonSubmissionError {
                Log.w("leaving the interaction record of \(source.frame) out of a horizon "
                        + "submission: \(error)")
            }
        }
        return MaskFiles(masks: masks, automatic: automatic, interaction: interaction)
    }

    /// `overlay.jpg`: the first masked frame, long edge 800, with the mask's edge in red.
    /// Returns its size.
    private func writeOverlay(_ layout: Layout, into directory: URL) async throws -> Int {
        guard let frame = layout.frames.first(where: { $0.role == "masked" }),
              let source = layout.masks.first(where: {
                  $0.appliesTo == "all" || $0.appliesTo == frame.name
              })
        else { throw HorizonSubmissionError.nothingPainted }
        let image = try await decode(frame, layout: layout)
        let sky = try await readMask(source, layout: layout).sky
        let url = directory.appendingPathComponent("overlay.jpg")
        let path = url.path
        let width = layout.width, height = layout.height
        let written = try await NativeWork.runUnlessCancelled { () -> Bool in
            let size = Self.fit(width: width, height: height, longEdge: Self.overlayLongEdge)
            guard let small = size.width == width
                    ? image
                    : image.downScaleTo(width: UInt(size.width), height: UInt(size.height)),
                  let eight = small.mat.ensureEightBit(stretched: true).flatMap({ PixelatedImage(mat: $0) }),
                  case .eightBit(let buffer) = eight.imageData
            else { return false }
            let channels = eight.componentsPerPixel
            let w = size.width, h = size.height
            func isSky(_ x: Int, _ y: Int) -> Bool {
                sky[(y * height / h) * width + x * width / w]
            }
            var pixels = [UInt8](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let here = isSky(x, y)
                    let edge = (x + 1 < w && isSky(x + 1, y) != here)
                      || (x > 0 && isSky(x - 1, y) != here)
                      || (y + 1 < h && isSky(x, y + 1) != here)
                      || (y > 0 && isSky(x, y - 1) != here)
                    let from = y * eight.bytesPerRow + x * channels
                    for c in 0..<3 {
                        // BGR
                        pixels[(y * w + x) * 3 + c] = edge
                          ? (c == 2 ? 255 : 0)
                          : buffer[from + (channels >= 3 ? c : 0)]
                    }
                }
            }
            return Self.image(pixels, width: w, height: h, channels: 3)?
              .saveJpeg(withQuality: 85, filename: path, stretched: false) ?? false
        }
        guard written else { throw HorizonSubmissionError.writeFailed("overlay.jpg") }
        return try size(of: url)
    }

    // MARK: - submission.json

    private func json(id: String, layout: Layout, options: HorizonSubmissionOptions,
                      frameSHAs: [String], masks: MaskFiles) throws -> Data
    {
        let name = config.imageSequenceDirname.pathLastComponent
        let frames: [[String: Any]] = zip(layout.frames, frameSHAs).map { frame, sha in
            ["name": frame.name, "index": frame.index, "role": frame.role,
             "file": frame.file, "sha256": sha]
        }
        // A moving sequence's frames may differ: say so on the masks, and only then, so that a
        // uniform set looks like any other and one precision label covers it.
        var precision = options.precision
        var tags = options.tags
        var maskEntries = masks.masks.map(\.json)
        if layout.kind == "moving" {
            let sent = layout.frames.filter { $0.role == "masked" }
            let details = sent.map { frame -> HorizonFrameDetails in
                let own = options.frameDetails[frame.index]
                return HorizonFrameDetails(precision: own?.precision ?? options.precision,
                                           tags: Self.inTagOrder(own?.tags ?? options.tags))
            }
            let byName = Dictionary(uniqueKeysWithValues: zip(sent.map(\.name), details))
            let mixedPrecision = Set(details.map(\.precision)).count > 1
            let mixedTags = Set(details.map { Set($0.tags) }).count > 1
            precision = mixedPrecision ? .approximate : details.first?.precision
            tags = Self.inTagOrder(details.flatMap(\.tags))
            for (i, mask) in masks.masks.enumerated() {
                guard let own = byName[mask.appliesTo] else { continue }
                // unsaid only in an estimate: a set cannot be sent without a precision
                if mixedPrecision, let precision = own.precision {
                    maskEntries[i]["precision"] = precision.rawValue
                }
                if mixedTags { maskEntries[i]["tags"] = own.tags }
            }
        }
        let object: [String: Any] = [
            "schema": 2,
            "id": id,
            "source": "user-upload",
            "created": ISO8601DateFormatter().string(from: Date()),
            // the version that made the automatic mask
            "star_version": masks.automatic.isEmpty ? NSNull() : Config.latestVersion as Any,
            "licence": options.licence,
            "sequence": [
                "name": name,
                "kind": layout.kind,
                "frame_count": layout.frameCount,
                "width": layout.width,
                "height": layout.height,
                "bit_depth": layout.bitDepth,
                "format": layout.format,
            ] as [String: Any],
            "scene_group": options.sceneGroup.flatMap { $0.isEmpty ? nil : $0 } ?? name,
            "frames": frames,
            "masks": maskEntries,
            "auto_mask": masks.automatic.isEmpty
              ? NSNull() : masks.automatic.map(\.json) as Any,
            "interaction": masks.interaction.isEmpty
              ? NSNull() : masks.interaction.map(\.json) as Any,
            "precision": precision?.rawValue as Any? ?? NSNull(),
            "tags": tags,
            "notes": options.notes,
            "import_problems": [String](),
        ]
        var data = try JSONSerialization.data(
          withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    /// `tags` without repeats, the app's own in the order it shows them, any other after.
    static func inTagOrder(_ tags: [String]) -> [String] {
        let order = HorizonSubmissionOptions.tagOrder
        var seen = Set<String>()
        let unique = tags.filter { seen.insert($0).inserted }
        return order.filter(seen.contains) + unique.filter { !order.contains($0) }
    }

    // MARK: - Files

    private func read(_ path: String) async throws -> Data {
        try await NativeWork.run {
            do {
                return try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            } catch {
                throw HorizonSubmissionError.unreadable(removePath(fromString: path))
            }
        }
    }

    /// Writing the bytes, not copying the file, leaves extended attributes behind.
    private func write(_ data: Data, to url: URL) throws {
        do { try data.write(to: url) }
        catch { throw HorizonSubmissionError.writeFailed(url.lastPathComponent) }
    }

    private func createParent(of url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    }

    private func size(of url: URL) throws -> Int {
        guard let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size]
                as? NSNumber
        else { throw HorizonSubmissionError.writeFailed(url.lastPathComponent) }
        return size.intValue
    }

    // MARK: - sha256

    static func sha256Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return portableSHA256Hex(data)
        #endif
    }

    /// FIPS 180-4, for the platforms without CryptoKit.
    static func portableSHA256Hex(_ data: Data) -> String {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
            0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
            0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
            0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
            0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
            0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
            0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
            0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
            0xc67178f2]
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                           0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var w = [UInt32](repeating: 0, count: 64)
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        func compress(_ block: UnsafeRawBufferPointer) {
            for i in 0..<16 {
                w[i] = UInt32(bigEndian: block.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))
            }
            for i in 16..<64 {
                let s0 = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], last = h[7]
            for i in 0..<64 {
                let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
                let t1 = last &+ s1 &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
                let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
                let t2 = s0 &+ ((a & b) ^ (a & c) ^ (b & c))
                last = g; g = f; f = e; e = d &+ t1
                d = c; c = b; b = a; a = t1 &+ t2
            }
            for (i, v) in [a, b, c, d, e, f, g, last].enumerated() { h[i] = h[i] &+ v }
        }
        let whole = data.count / 64 * 64
        data.withUnsafeBytes { raw in
            for start in stride(from: 0, to: whole, by: 64) {
                compress(UnsafeRawBufferPointer(rebasing: raw[start..<(start + 64)]))
            }
        }
        var tail = [UInt8](data.suffix(data.count - whole))
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        let bits = UInt64(data.count) * 8
        for shift in stride(from: 56, through: 0, by: -8) {
            tail.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift)))
        }
        tail.withUnsafeBytes { raw in
            for start in stride(from: 0, to: raw.count, by: 64) {
                compress(UnsafeRawBufferPointer(rebasing: raw[start..<(start + 64)]))
            }
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}
