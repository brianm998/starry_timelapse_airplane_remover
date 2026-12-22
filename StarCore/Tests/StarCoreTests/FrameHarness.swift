import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// Builds a real `FrameAirplaneRemover` — and the whole stack of objects one needs — over synthetic
/// frames written to a scratch directory.
///
/// Everything at the frame level in this codebase hangs off `FrameAirplaneRemover`: the three
/// sub-processors (`FrameAlignmentProcessor`, `FrameHorizonProcessor`, `FrameOutlierProcessor`) each
/// hold a weak back-reference to it and read cross-domain values through it, and its `init` is
/// `async throws` and reaches the filesystem twice before returning.  That made ~7k lines of the
/// largest files in `StarCore` untestable in practice, since standing all of it up by hand is 60
/// lines of boilerplate per test.
///
/// What the real pipeline requires, and therefore what this reproduces:
///
///  * frames as actual image files on disk, sorted by name — `ImageSequence` globs a directory and
///    sorts, so frame index N is only frame N if the filenames sort that way.  Real runs use names
///    like `IMG_1234.tiff`; the zero-padded `frame_00.tiff` here sorts the same way.
///  * `Config.set(imageInfo:)` applied to the config *before* anything else reads it.  Leaving
///    `imageWidth`/`imageHeight`/`imageBytesPerPixel` at zero makes every op's
///    `estimatedMemoryBytes` zero, so `AsyncOperation` skips `reserve()` and the keypoint limiter
///    silently falls back — `Processor.readImageInfo` has a comment about exactly this.  A harness
///    that skipped it would test a configuration that never occurs.
///  * `ConfigManager` built on the main actor, since it is `@MainActor`-isolated.
///  * the doubly-linked `previousFrame`/`nextFrame` chain.  The horizon and alignment code walks it
///    for neighbours, and a single unlinked frame exercises a different path from a frame in the
///    middle of a sequence, so both are worth being able to build.
///
/// `ImageAccessor.init` creates every directory the config names, so constructing a harness lays
/// down the full output tree under `root`; `tearDown` removes it.
///
/// Frames are small (default 128x96) 16-bit three-channel TIFFs, matching the depth and channel
/// count of real frames — the 8-bit conversions in the C++ bridge are depth-sensitive, as the
/// `groundOnly`/`skyOnly` fix showed, so a harness built on 8-bit images would miss that class of
/// bug.  The image content is a synthetic night sky: a bright textured band above a chosen horizon
/// row, dark noise below, plus a few point stars.
final class FrameHarness {

    let root: URL
    let sequenceDir: URL
    let config: Config
    let configManager: ConfigManager
    let imageSequence: ImageSequence
    let imageAccessor: ImageAccessor
    let frames: [FrameAirplaneRemover]

    var frame: FrameAirplaneRemover { frames[0] }

    /// The synthetic horizon row used when writing the frames, so a test can compare a detected
    /// horizon against the truth it was built from.
    let horizonRow: Int

    private init(root: URL,
                 sequenceDir: URL,
                 config: Config,
                 configManager: ConfigManager,
                 imageSequence: ImageSequence,
                 imageAccessor: ImageAccessor,
                 frames: [FrameAirplaneRemover],
                 horizonRow: Int) {
        self.root = root
        self.sequenceDir = sequenceDir
        self.config = config
        self.configManager = configManager
        self.imageSequence = imageSequence
        self.imageAccessor = imageAccessor
        self.frames = frames
        self.horizonRow = horizonRow
    }

    // MARK: - construction

    /// Stand up `frameCount` frames and link them.
    ///
    /// - Parameter shiftPerFrame: how many rows the horizon moves between consecutive frames.  Zero
    ///   is a tripod sequence, non-zero stands in for a moving-camera one, which is the case the
    ///   homography paths care about.
    /// - Parameter staticStars: a tripod sky: many bright 3x3 stars at the same place in every
    ///   frame, enough for star alignment to find keypoints and a homography.  The default single
    ///   pixel stars drift per frame and do not align, which the per-frame tests do not need.
    /// - Parameter frameWriter: replaces the synthetic sky with the image to write for each frame
    ///   index, for a test that needs another depth or flat content.  The sequence format is read
    ///   from what is written, as a real run reads it, so an 8-bit writer is an 8-bit sequence.
    /// - Parameter sourceExtension: the frames' file type, `"jpg"` for a JPEG sequence (use an 8-bit
    ///   `frameWriter`: JPEG holds no more).
    /// - Parameter frameSizes: per-frame width/height overrides, for a sequence with a stray
    ///   frame of another size.  The sequence format is still read from frame 0, as in a real run.
    static func make(frameCount: Int = 3,
                     width: Int = 128,
                     height: Int = 96,
                     horizonRow: Int? = nil,
                     shiftPerFrame: Int = 0,
                     writePreviews: Bool = false,
                     frameSizes: [Int: (width: Int, height: Int)] = [:],
                     staticStars: Bool = false,
                     frameWriter: ((Int) -> PixelatedImage)? = nil,
                     sourceExtension: String = "tiff",
                     named name: String = "harness",
                     configure: ((inout Config, _ sequenceDir: String) -> Void)? = nil,
                     file: StaticString = #filePath,
                     line: UInt = #line) async throws -> FrameHarness {

        let root = FileManager.default.temporaryDirectory
          .appendingPathComponent("FrameHarness-\(name)-\(UUID().uuidString)")
        let sequenceDir = root.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: sequenceDir,
                                                withIntermediateDirectories: true)

        let truthRow = horizonRow ?? height / 2

        for index in 0..<frameCount {
            let size = frameSizes[index] ?? (width: width, height: height)
            let image = frameWriter?(index) ?? syntheticFrame(width: size.width,
                                       height: size.height,
                                       horizonRow: truthRow * size.height / height + index * shiftPerFrame,
                                       seed: index,
                                       staticStars: staticStars)
            // zero padded so the glob's lexicographic sort matches frame order
            let path = sequenceDir.appendingPathComponent(String(format: "frame_%03d.\(sourceExtension)", index)).path
            image.mat.write(to: path)
        }

        var config = Config(
          outputPath: root.path,
          imageSequenceName: "seq",
          imageSequencePath: root.path,
          writeOutlierGroupFiles: false,
          writeFramePreviewFiles: writePreviews,
          writeFrameProcessedPreviewFiles: writePreviews,
          writeFrameThumbnailFiles: writePreviews
        )

        configure?(&config, sequenceDir.path)

        let imageSequence = try ImageSequence(dirname: sequenceDir.path,
                                             supportedImageFileTypes: [".\(sourceExtension)"])
        let filenames = await imageSequence.filenames
        XCTAssertEqual(filenames.count, frameCount,
                       "the harness wrote \(frameCount) frames but ImageSequence found " +
                       "\(filenames.count) — a frame failed to encode",
                       file: file, line: line)

        // as Processor.readImageInfo does, and for the reason documented there
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)

        let configManager = await MainActor.run {
            ConfigManager(configFilename: root.appendingPathComponent("config.json").path,
                          config: config)
        }

        var frameIndexToBaseNameMap: [Int: String] = [:]
        for (index, filename) in filenames.enumerated() {
            frameIndexToBaseNameMap[index] = removePath(fromString: filename)
        }

        let imageAccessor = ImageAccessor(
          config: config,
          imageSequence: imageSequence,
          frameIndexToBaseNameMap: frameIndexToBaseNameMap
        )

        var frames: [FrameAirplaneRemover] = []
        for (index, filename) in filenames.enumerated() {
            let frame = try await FrameAirplaneRemover(
              with: configManager,
              initialConfig: config,
              width: imageInfo.imageWidth,
              height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel,
              callbacks: Callbacks(),
              imageSequence: imageSequence,
              atIndex: index,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: removePath(fromString: filename),
              writeOutputFiles: true,
              imageAccessor: imageAccessor
            )
            frames.append(frame)
        }

        // the horizon and alignment code walks previousFrame/nextFrame for neighbours; an unlinked
        // chain silently takes the no-neighbour path everywhere
        for (index, frame) in frames.enumerated() {
            if index > 0 { await frame.setPreviousFrame(frames[index - 1]) }
            if index < frames.count - 1 { await frame.setNextFrame(frames[index + 1]) }
        }

        return FrameHarness(root: root,
                            sequenceDir: sequenceDir,
                            config: config,
                            configManager: configManager,
                            imageSequence: imageSequence,
                            imageAccessor: imageAccessor,
                            frames: frames,
                            horizonRow: truthRow)
    }

    /// A second `FrameAirplaneRemover` over the same tree and the current config, as reopening
    /// the sequence builds it.  Not linked to the other frames.
    func reopenFrame(_ index: Int = 0) async throws -> FrameAirplaneRemover {
        let filename = await imageSequence.filenames[index]
        let manager = configManager
        let config = await MainActor.run { manager.config() }
        return try await FrameAirplaneRemover(
          with: configManager,
          initialConfig: config,
          width: config.imageWidth,
          height: config.imageHeight,
          componentsPerPixel: frames[index].componentsPerPixel,
          callbacks: Callbacks(),
          imageSequence: imageSequence,
          atIndex: index,
          outputFilename: "\(config.outputPath)/\(config.basename)",
          baseName: removePath(fromString: filename),
          writeOutputFiles: true,
          imageAccessor: imageAccessor
        )
    }

    /// Remove the whole scratch tree.  Call from `tearDown`.
    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Mutate the managed config, as the gui does when the user changes a setting.
    ///
    /// `save: false` because the harness's json path is inside the scratch tree and nothing reads it
    /// back — `ConfigManager.save()` resolves unprefixed names against `tempOutputPath`, which would
    /// write somewhere unhelpful.
    func updateConfig(_ mutate: @escaping @Sendable (inout Config) -> Void) async {
        // hoisted so the closure captures the manager rather than the whole harness, which is not
        // Sendable
        let manager = configManager
        await MainActor.run {
            var updated = manager.config()
            mutate(&updated)
            manager.update(updated, save: false)
        }
    }

    /// The `horizonReference/` directory the horizon code derives from the merged-horizon path, and
    /// the filename it uses for this frame.  Tests need both to plant or inspect reference masks.
    func horizonReferenceDirectory(frameIndex: Int = 0) -> (directory: URL, frameFileName: String)? {
        guard let mergedPath = imageAccessor.nameForImage(frameIndex: frameIndex,
                                                         ofType: .mergedHorizon,
                                                         atSize: .original)
        else { return nil }
        let mergedURL = URL(fileURLWithPath: mergedPath)
        return (mergedURL.deletingLastPathComponent()
                         .deletingLastPathComponent()
                         .appendingPathComponent("horizonReference"),
                mergedURL.lastPathComponent)
    }

    /// Plant a horizon mask where the reference loader will find it.  `perFrame: false` writes the
    /// global `reference.tiff` a static sequence uses; true writes this frame's own file.
    @discardableResult
    func plantReferenceMask(_ image: PixelatedImage,
                            perFrame: Bool,
                            frameIndex: Int = 0) throws -> String {
        guard let (directory, frameFileName) = horizonReferenceDirectory(frameIndex: frameIndex)
        else { throw "could not derive the horizonReference directory" }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = perFrame ? frameFileName : "reference.tiff"
        let path = directory.appendingPathComponent(name).path
        image.writeTIFFEncoding(toFilename: path)
        return path
    }

    /// Plant an image where `ImageAccessor` will load it for the given type — used to stand in for a
    /// cached `mergedHorizon` or raw `horizon` without running detection.
    @discardableResult
    func plantImage(_ image: PixelatedImage,
                    ofType type: FrameViewMode,
                    frameIndex: Int = 0) throws -> String {
        guard let path = imageAccessor.nameForImage(frameIndex: frameIndex,
                                                    ofType: type,
                                                    atSize: .original)
        else { throw "could not derive a path for \(type)" }
        try ensureParentDirectoriesExist(for: path)
        image.writeTIFFEncoding(toFilename: path)
        return path
    }

    // MARK: - synthetic images

    /// A night-sky-ish 16-bit three-channel frame: a bright, gently textured sky above `horizonRow`,
    /// dark noise below it, and a handful of point stars.
    ///
    /// The gradient matters — a uniform sky over uniform ground gives the gradient- and
    /// texture-based detectors nothing to disagree about, so every method returns the same answer
    /// and the confidence weighting never gets exercised.  `seed` varies the noise per frame so
    /// neighbouring frames are not byte-identical, which is what the alignment diffing assumes.
    static func syntheticFrame(width: Int,
                               height: Int,
                               horizonRow: Int,
                               seed: Int = 0,
                               staticStars: Bool = false) -> PixelatedImage {
        let components = 3
        let count = width * height * components
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)

        // a small deterministic PRNG — Int.random would make failures unreproducible
        var state = UInt64(truncatingIfNeeded: seed &* 6364136223846793005 &+ 1442695040888963407)
        func next() -> UInt16 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt16(truncatingIfNeeded: state >> 33)
        }

        let clampedHorizon = max(0, min(height, horizonRow))

        for y in 0..<height {
            let isSky = y < clampedHorizon
            for x in 0..<width {
                let base: Int
                if isSky {
                    // brightens gently towards the top, plus mild noise
                    let gradient = 22000 - (y * 8000) / max(1, clampedHorizon)
                    base = gradient + Int(next() % 900)
                } else {
                    // ground: darker, with more texture than the sky
                    let depth = y - clampedHorizon
                    base = 3200 + depth * 40 + Int(next() % 2600)
                }
                let value = UInt16(clamping: base)
                for c in 0..<components {
                    data[(y * width + x) * components + c] = value
                }
            }
        }

        if staticStars, clampedHorizon > 8 {
            // a fixed pattern, scaled to the frame, so a half size frame is the same sky
            var star = UInt64(12345)
            for _ in 0..<max(80, width * height / 1500) {
                star = star &* 6364136223846793005 &+ 1442695040888963407
                let sx = 2 + Int((star >> 33) % UInt64(max(1, width - 4)))
                star = star &* 6364136223846793005 &+ 1442695040888963407
                let sy = 2 + Int((star >> 33) % UInt64(max(1, clampedHorizon - 4)))
                for dy in -1...1 { for dx in -1...1 {
                    for c in 0..<components {
                        data[((sy + dy) * width + sx + dx) * components + c] = 62000
                    }
                } }
            }
        }

        // point stars, well above the horizon so they cannot be confused for ground texture
        if clampedHorizon > 4 {
            for i in 0..<12 {
                let sx = (i * 37 + seed * 5) % width
                let sy = (i * 11 + seed * 3) % max(1, clampedHorizon - 2)
                for c in 0..<components {
                    data[(sy * width + sx) * components + c] = 62000
                }
            }
        }

        let mat = MatWrapper(width: width, height: height,
                            cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                      componentsPerPixel: Int32(components)),
                            bytesPerRow: width * components * 2,
                            data: UnsafeMutableRawPointer(data),
                            takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    /// A binary horizon mask in the codebase's convention: white (255) above `horizonRow` is sky,
    /// black (0) below is ground.  Single channel 8-bit, which is what every OpenCV call downstream
    /// requires.
    static func syntheticMask(width: Int,
                              height: Int,
                              horizonAt: (Int) -> Int) -> PixelatedImage {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                data[y * width + x] = y < horizonAt(x) ? 255 : 0
            }
        }
        let mat = MatWrapper(width: width, height: height,
                            cvType: MatWrapper.cvType(forBitsPerComponent: 8,
                                                      componentsPerPixel: 1),
                            bytesPerRow: width,
                            data: UnsafeMutableRawPointer(data),
                            takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    static func flatMask(width: Int, height: Int, at horizonRow: Int) -> PixelatedImage {
        syntheticMask(width: width, height: height) { _ in horizonRow }
    }

    /// A 16-bit single-channel binary mask: 65535 above `horizonRow` is sky, 0 below is ground.
    ///
    /// Needed to exercise the 16-bit branches of the mask readers, which threshold at 32767 — a
    /// 16-bit *frame* will not do, because a night sky's values sit well below half scale and would
    /// read as ground.
    static func sixteenBitMask(width: Int, height: Int, at horizonRow: Int) -> PixelatedImage {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                data[y * width + x] = y < horizonRow ? 65535 : 0
            }
        }
        let mat = MatWrapper(width: width, height: height,
                            cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                      componentsPerPixel: 1),
                            bytesPerRow: width * 2,
                            data: UnsafeMutableRawPointer(data),
                            takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    /// A single-channel 8-bit image, black except for the rows named in `rows`, which are filled to
    /// the given value.  Used to stand in for a Canny edge result: white rows are edges.
    static func grayImage(width: Int, height: Int, rows: [Int: UInt8]) -> PixelatedImage {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height)
        for y in 0..<height {
            let value = rows[y] ?? 0
            for x in 0..<width { data[y * width + x] = value }
        }
        let mat = MatWrapper(width: width, height: height,
                            cvType: MatWrapper.cvType(forBitsPerComponent: 8,
                                                      componentsPerPixel: 1),
                            bytesPerRow: width,
                            data: UnsafeMutableRawPointer(data),
                            takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    // MARK: - writing fixtures into the harness tree

    /// Write an image to a scratch path under `root` and return the path, for the APIs that take
    /// filenames rather than images.
    func writeScratch(_ image: PixelatedImage, named name: String) -> String {
        let dir = root.appendingPathComponent("scratch")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(name).path
        image.mat.write(to: path)
        return path
    }
}

/// A base class that owns a harness and tears it down, so the per-file boilerplate is one override.
class FrameHarnessTestCase: XCTestCase {
    var harness: FrameHarness?

    override func tearDown() {
        harness?.cleanUp()
        harness = nil
        super.tearDown()
    }
}
