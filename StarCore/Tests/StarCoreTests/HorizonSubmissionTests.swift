import XCTest
import Foundation
import StarCppBridge
#if canImport(ImageIO)
import ImageIO
#endif
@testable import StarCore

/// The packager that turns a sequence and its painted horizon into a submission folder, the
/// location cleaner under it, and the capture of the automatic mask.
final class HorizonSubmissionTests: XCTestCase {

    private var root: URL!
    private var harness: FrameHarness?

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
          .appendingPathComponent("HorizonSubmission-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        harness?.cleanUp()
        harness = nil
    }

    // MARK: - Fixtures

    /// Noise, so that nothing compresses away to nothing.
    private func frameImage(width: Int, height: Int, bits: Int, seed: Int) throws -> PixelatedImage {
        var state = UInt64(seed + 1) &* 0x9E3779B97F4A7C15
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 40)
        }
        let count = width * height * 3
        func wrap(_ base: UnsafeMutableRawPointer) -> MatWrapper {
            MatWrapper(width: width, height: height,
                       cvType: MatWrapper.cvType(forBitsPerComponent: Int32(bits),
                                                 componentsPerPixel: 3),
                       bytesPerRow: width * 3 * bits / 8, data: base, takeOwnership: true)
        }
        let mat: MatWrapper
        if bits == 8 {
            var pixels = (0..<count).map { _ in UInt8(next() % 200) }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        } else {
            var pixels = (0..<count).map { _ in UInt16(next() % 50000) }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        }
        return try XCTUnwrap(PixelatedImage(mat: mat))
    }

    /// Sky above `row`, as the painter saves it.
    private func maskImage(width: Int, height: Int, row: Int) throws -> PixelatedImage {
        let mat = PixelatedImageBridge.binaryHorizonMask(
          width: Int32(width), height: Int32(height),
          horizonY: [Int?](repeating: row, count: width))
        return try XCTUnwrap(PixelatedImage(mat: mat))
    }

    private struct Sequence {
        var config: Config
        let imageSequence: ImageSequence
        let paths: [String]
        let width: Int
        let height: Int

        var builder: HorizonSubmissionBuilder {
            HorizonSubmissionBuilder(config: config, imageSequence: imageSequence)
        }
        var referenceDir: String { "\(config.tempOutputPath)/horizonReference" }
        var automaticDir: String { "\(config.tempOutputPath)/horizonAuto" }
    }

    private func makeSequence(frames: Int = 3, width: Int = 96, height: Int = 64,
                              bits: Int = 8, ext: String = "png", moving: Bool = false,
                              named name: String = "shoot") throws -> Sequence
    {
        let base = root.appendingPathComponent(UUID().uuidString)
        let dir = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var paths: [String] = []
        for i in 0..<frames {
            let path = dir.appendingPathComponent(String(format: "frame_%03d.\(ext)", i)).path
            XCTAssertTrue(try frameImage(width: width, height: height, bits: bits, seed: i)
                            .mat.write(to: path))
            paths.append(path)
        }
        var config = Config(outputPath: base.path, imageSequenceName: name,
                            imageSequencePath: base.path, writeOutlierGroupFiles: false,
                            writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false,
                            writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        config.tripodHeadWasMoving = moving
        let imageSequence = try ImageSequence(dirname: dir.path,
                                              supportedImageFileTypes: [".\(ext)"])
        return Sequence(config: config, imageSequence: imageSequence, paths: paths,
                        width: width, height: height)
    }

    private func write(_ image: PixelatedImage, _ directory: String, _ name: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        XCTAssertTrue(image.writeTIFFEncoding(toFilename: "\(directory)/\(name)"))
    }

    /// What `saveHorizonReferenceMask` leaves behind.
    private func paint(_ s: Sequence, frames: [Int]) throws {
        for i in frames {
            let mask = try maskImage(width: s.width, height: s.height, row: s.height / 2 + i % 3)
            let name = ImageAccessor.losslessIntermediateName(removePath(fromString: s.paths[i]))
            try write(mask, s.referenceDir, name)
            if !s.config.tripodHeadWasMoving {
                try write(mask, s.referenceDir, "reference.tiff")
            }
        }
    }

    private func readJSON(_ submission: HorizonSubmission) throws -> [String: Any] {
        let data = try Data(contentsOf: submission.directory
                              .appendingPathComponent("submission.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func files(_ submission: HorizonSubmission) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = submission.directory.path
        for name in try FileManager.default.subpathsOfDirectory(atPath: base) {
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: "\(base)/\(name)", isDirectory: &isDirectory)
            if !isDirectory.boolValue {
                out[name] = try Data(contentsOf: URL(fileURLWithPath: "\(base)/\(name)"))
            }
        }
        return out
    }

    private func staging() -> URL { root.appendingPathComponent("staging") }

    private func list(_ json: [String: Any], _ key: String) throws -> [[String: Any]] {
        try XCTUnwrap(json[key] as? [[String: Any]], key)
    }

    private func assertThrows(_ expected: HorizonSubmissionError,
                              _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async
    {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? HorizonSubmissionError, expected, "\(error)",
                           file: file, line: line)
        }
    }

    // MARK: - Schema

    private func schema() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("Schemas/horizon-submission-2.schema.json")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func assertValid(_ submission: HorizonSubmission,
                             file: StaticString = #filePath, line: UInt = #line) throws
    {
        let json = try readJSON(submission)
        XCTAssertEqual(try SchemaCheck.errors(json, try schema()), [], file: file, line: line)
        XCTAssertEqual(json["id"] as? String, submission.id, file: file, line: line)
        XCTAssertEqual(submission.directory.lastPathComponent, submission.id,
                       file: file, line: line)
        XCTAssertNotNil(UUID(uuidString: submission.id), file: file, line: line)
        let written = try files(submission)
        var entries = try list(json, "frames")
        entries += try list(json, "masks")
        entries += (json["auto_mask"] as? [[String: Any]]) ?? []
        for record in (json["interaction"] as? [[String: Any]]) ?? [] {
            for key in ["band", "first_mask"] {
                if let entry = record[key] as? [String: Any] { entries.append(entry) }
            }
        }
        for entry in entries {
            let name = try XCTUnwrap(entry["file"] as? String)
            let data = try XCTUnwrap(written[name], name, file: file, line: line)
            XCTAssertEqual(entry["sha256"] as? String, HorizonSubmissionBuilder.sha256Hex(data),
                           name, file: file, line: line)
        }
        let text = String(decoding: try XCTUnwrap(written["submission.json"]), as: UTF8.self)
        for local in [root.path, root.lastPathComponent, NSHomeDirectory()] {
            XCTAssertFalse(text.contains(local), "local path \(local)", file: file, line: line)
        }
    }

    func testAStationarySubmissionMatchesTheSchema() async throws {
        let s = try makeSequence(frames: 20)
        try paint(s, frames: [3, 7])
        try write(try maskImage(width: s.width, height: s.height, row: 10),
                  s.automaticDir, "reference.tiff")

        let submission = try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8, precision: .approximate,
                                   tags: ["trees"], notes: "windy"),
          to: staging())

        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertEqual(json["source"] as? String, "user-upload")
        XCTAssertEqual(json["licence"] as? String, "CC0")
        XCTAssertEqual(json["precision"] as? String, "approximate")
        XCTAssertEqual(json["tags"] as? [String], ["trees"])
        XCTAssertEqual(json["notes"] as? String, "windy")
        XCTAssertEqual(json["scene_group"] as? String, "shoot")
        XCTAssertEqual(json["star_version"] as? String, Config.latestVersion)
        let sequence = try XCTUnwrap(json["sequence"] as? [String: Any])
        XCTAssertEqual(sequence["kind"] as? String, "stationary")
        XCTAssertEqual(sequence["name"] as? String, "shoot")
        XCTAssertEqual(sequence["frame_count"] as? Int, 20)
        XCTAssertEqual(sequence["width"] as? Int, 96)
        XCTAssertEqual(sequence["height"] as? Int, 64)
        XCTAssertEqual(sequence["bit_depth"] as? Int, 8)
        XCTAssertEqual(sequence["format"] as? String, "png")

        let frames = try list(json, "frames")
        XCTAssertEqual(frames.count, 10)
        XCTAssertEqual(frames.compactMap { $0["index"] as? Int },
                       frames.compactMap { $0["index"] as? Int }.sorted())
        for frame in frames {
            let index = try XCTUnwrap(frame["index"] as? Int)
            let name = String(format: "frame_%03d.png", index)
            XCTAssertEqual(frame["name"] as? String, name)
            let masked = index == 3 || index == 7
            XCTAssertEqual(frame["role"] as? String, masked ? "masked" : "extra")
            XCTAssertEqual(frame["file"] as? String,
                           (masked ? "frames/" : "frames-reduced/") + name)
        }
        let masks = try list(json, "masks")
        XCTAssertEqual(masks.count, 1)
        XCTAssertEqual(masks[0]["file"] as? String, "masks/reference.tif")
        XCTAssertEqual(masks[0]["applies_to"] as? String, "all")
        XCTAssertEqual(masks[0]["painted_on"] as? [String], ["frame_003.png", "frame_007.png"])
        let automatic = try list(json, "auto_mask")
        XCTAssertEqual(automatic.map { $0["file"] as? String }, ["auto-masks/reference.tif"])
        XCTAssertEqual(automatic[0]["applies_to"] as? String, "all")
    }

    func testAMovingSubmissionMatchesTheSchema() async throws {
        let s = try makeSequence(frames: 6, ext: "tiff", moving: true)
        try paint(s, frames: [1, 4])
        try write(try maskImage(width: s.width, height: s.height, row: 10),
                  s.automaticDir, "frame_001.tiff")
        // a leftover of a static run is not a moving sequence's mask
        try write(try maskImage(width: s.width, height: s.height, row: 5),
                  s.referenceDir, "reference.tiff")

        let submission = try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 24, sceneGroup: "ridge"),
          to: staging())

        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertTrue(json["precision"] is NSNull)
        XCTAssertEqual(json["scene_group"] as? String, "ridge")
        XCTAssertEqual((json["sequence"] as? [String: Any])?["kind"] as? String, "moving")
        let frames = try list(json, "frames")
        XCTAssertEqual(frames.map { $0["index"] as? Int }, [1, 4], "no extras when moving")
        XCTAssertEqual(frames.map { $0["role"] as? String }, ["masked", "masked"])
        let masks = try list(json, "masks")
        XCTAssertEqual(masks.map { $0["file"] as? String },
                       ["masks/frame_001.tif", "masks/frame_004.tif"])
        XCTAssertEqual(masks.map { $0["applies_to"] as? String },
                       ["frame_001.tiff", "frame_004.tiff"])
        XCTAssertNil(masks[0]["painted_on"])
        let automatic = try list(json, "auto_mask")
        XCTAssertEqual(automatic.map { $0["file"] as? String }, ["auto-masks/frame_001.tif"])
        XCTAssertEqual(automatic[0]["applies_to"] as? String, "frame_001.tiff")
        // each mask is the one painted on its frame, 8 bit gray, frame sized
        for (i, mask) in zip([1, 4], masks) {
            let image = try XCTUnwrap(PixelatedImage(filename: submission.directory
              .appendingPathComponent(mask["file"] as! String).path))
            XCTAssertEqual([image.width, image.height, image.bitsPerComponent,
                            image.componentsPerPixel], [96, 64, 8, 1])
            XCTAssertEqual(CombinedHorizonDetector.extractHorizonY(from: image)[0], 32 + i % 3)
        }
    }

    func testNoCapturedMaskIsANullAutoMask() async throws {
        let s = try makeSequence()
        try paint(s, frames: [0])
        let submission = try await s.builder.write(HorizonSubmissionOptions(licence: "CC0"),
                                                   to: staging())
        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertTrue(json["auto_mask"] is NSNull)
        XCTAssertTrue(json["star_version"] is NSNull)
        XCTAssertTrue(json["interaction"] is NSNull)
    }

    func testTheValidatorRejectsWhatTheSchemaForbids() async throws {
        let s = try makeSequence()
        try paint(s, frames: [0])
        let good = try readJSON(try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0"), to: staging()))
        let schema = try schema()
        XCTAssertEqual(try SchemaCheck.errors(good, schema), [])

        func frame(_ json: inout [String: Any], _ key: String, _ value: Any) {
            var frames = json["frames"] as! [[String: Any]]
            frames[0][key] = value
            json["frames"] = frames
        }
        let breakages: [(String, (inout [String: Any]) -> Void)] = [
            ("missing key", { $0["masks"] = nil }),
            ("extra key", { $0["local_path"] = "/x" }),
            ("wrong schema", { $0["schema"] = 1 }),
            ("no interaction key", { $0["interaction"] = nil }),
            ("empty interaction", { $0["interaction"] = [[String: Any]]() }),
            ("wrong type", { $0["tags"] = "trees" }),
            ("bad enum", { $0["precision"] = "rough" }),
            ("no frames", { $0["frames"] = [[String: Any]]() }),
            ("bad sha", { frame(&$0, "sha256", "abc") }),
            ("negative index", { frame(&$0, "index", -1) }),
            ("escaping file", { frame(&$0, "file", "frames/../x") }),
        ]
        for (label, breakage) in breakages {
            var json = good
            breakage(&json)
            XCTAssertFalse(try SchemaCheck.errors(json, schema).isEmpty, label)
        }
        XCTAssertThrowsError(try SchemaCheck.errors(good, ["maxLength": 3]), "unknown keyword")
    }

    func testNothingPaintedIsRefused() async throws {
        let s = try makeSequence()
        let options = HorizonSubmissionOptions(licence: "CC0")
        await assertThrows(.nothingPainted) { _ = try await s.builder.plan(options) }
        // the automatic merge of a stationary sequence, alone
        try write(try maskImage(width: s.width, height: s.height, row: 20),
                  s.referenceDir, "reference.tiff")
        await assertThrows(.nothingPainted) { _ = try await s.builder.plan(options) }
        await assertThrows(.nothingPainted) {
            _ = try await s.builder.write(options, to: self.staging())
        }
        let moving = try makeSequence(moving: true)
        try write(try maskImage(width: s.width, height: s.height, row: 20),
                  moving.referenceDir, "reference.tiff")
        await assertThrows(.nothingPainted) { _ = try await moving.builder.plan(options) }
    }

    func testBadMasksAndOptionsAreRefusedAndLeaveNothing() async throws {
        let s = try makeSequence()
        let options = HorizonSubmissionOptions(licence: "CC0")
        await assertThrows(.invalidExtraFrameCount(5)) {
            _ = try await s.builder.plan(HorizonSubmissionOptions(licence: "CC0", extraFrames: 5))
        }
        try paint(s, frames: [0])
        try write(try maskImage(width: 48, height: 32, row: 10), s.referenceDir, "reference.tiff")
        await assertThrows(.wrongSize(file: "masks/reference.tif", width: 48, height: 32)) {
            _ = try await s.builder.write(options, to: self.staging())
        }
        try write(try maskImage(width: s.width, height: s.height, row: s.height),
                  s.referenceDir, "reference.tiff")
        await assertThrows(.uniformMask("masks/reference.tif")) {
            _ = try await s.builder.write(options, to: self.staging())
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging().path), [])
    }

    // MARK: - Formats

    private func assertPackages(bits: Int, ext: String,
                                file: StaticString = #filePath, line: UInt = #line) async throws
    {
        let s = try makeSequence(frames: 3, width: 3300, height: 66, bits: bits, ext: ext)
        try paint(s, frames: [1])
        let submission = try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8), to: staging())
        try assertValid(submission, file: file, line: line)
        let written = try files(submission)

        let name = "frame_001.\(ext)"
        XCTAssertEqual(written["frames/\(name)"],
                       try Data(contentsOf: URL(fileURLWithPath: s.paths[1])),
                       "the original, byte for byte", file: file, line: line)
        let reducedExt = ext == "jpg" ? "png" : ext
        // only the extras are reduced: the painted frame goes once, at full resolution
        let reduced = ["frames-reduced/frame_000.\(reducedExt)",
                       "frames-reduced/frame_002.\(reducedExt)"]
        for path in reduced {
            let image = try XCTUnwrap(PixelatedImage(
              filename: submission.directory.appendingPathComponent(path).path), path,
              file: file, line: line)
            XCTAssertEqual([image.width, image.height, image.bitsPerComponent,
                            image.componentsPerPixel], [3200, 64, bits, 3], path,
                           file: file, line: line)
        }
        XCTAssertEqual(Set(written.keys.filter { $0.hasPrefix("frames") }),
                       Set(reduced + ["frames/\(name)"]), file: file, line: line)
        let json = try readJSON(submission)
        XCTAssertEqual((json["sequence"] as? [String: Any])?["bit_depth"] as? Int, bits,
                       file: file, line: line)
        XCTAssertEqual((json["sequence"] as? [String: Any])?["format"] as? String, ext,
                       file: file, line: line)
        let overlay = try XCTUnwrap(PixelatedImage(
          filename: submission.directory.appendingPathComponent("overlay.jpg").path))
        XCTAssertEqual([overlay.width, overlay.height], [800, 16], file: file, line: line)
    }

    func testEightBitJPEGPackages() async throws { try await assertPackages(bits: 8, ext: "jpg") }
    func testEightBitTIFFPackages() async throws { try await assertPackages(bits: 8, ext: "tif") }
    func testSixteenBitTIFFPackages() async throws {
        try await assertPackages(bits: 16, ext: "tiff")
    }

    // MARK: - Selection

    func testExtraFramesAreEvenlySpacedUnpaintedFrames() async throws {
        let s = try makeSequence(frames: 60)
        try paint(s, frames: [0, 30])
        let unpainted = (0..<60).filter { $0 != 0 && $0 != 30 }
        for count in HorizonSubmissionOptions.extraFrameChoices {
            let plan = try await s.builder.plan(
              HorizonSubmissionOptions(licence: "CC0", extraFrames: count))
            XCTAssertEqual(plan.maskedFrames, [0, 30])
            // two painted frames leave room for 46 of the 48
            XCTAssertEqual(plan.extraFrames.count, min(count, 46))
            XCTAssertTrue(Set(plan.extraFrames).isSubset(of: Set(unpainted)))
            if count == 1 {
                XCTAssertEqual(plan.extraFrames, [1], "one extra is the first unpainted frame")
            } else if count > 1 {
                XCTAssertEqual(plan.extraFrames.first, 1)
                XCTAssertEqual(plan.extraFrames.last, 59)
                let positions = plan.extraFrames.map { unpainted.firstIndex(of: $0)! }
                let gaps = zip(positions.dropFirst(), positions).map(-)
                XCTAssertLessThanOrEqual(gaps.max()! - gaps.min()!, 1, "\(count): \(gaps)")
            }
        }
        XCTAssertEqual(HorizonSubmissionBuilder.evenlySpaced(48, of: [2, 3, 4]), [2, 3, 4])
    }

    /// The relay takes at most 48 frames of a stationary sequence, painted and extra together.
    func testAStationarySubmissionNeverExceeds48Frames() async throws {
        let s = try makeSequence(frames: 60, width: 16, height: 16)
        try paint(s, frames: Array(0..<10))
        let some = try await s.builder.plan(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 48))
        XCTAssertEqual(some.maskedFrames, Array(0..<10))
        XCTAssertEqual(some.extraFrames.count, 38)

        try paint(s, frames: Array(0..<55))
        let all = try await s.builder.plan(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8))
        XCTAssertEqual(all.maskedFrames.count, 48)
        XCTAssertEqual(all.maskedFrames.first, 0)
        XCTAssertEqual(all.maskedFrames.last, 54)
        XCTAssertEqual(all.extraFrames, [])
    }

    /// Every painted frame of a moving sequence has a mask of its own, so all of them go.
    func testAMovingSubmissionSendsEveryPaintedFrame() async throws {
        let s = try makeSequence(frames: 50, width: 16, height: 16, moving: true)
        try paint(s, frames: Array(0..<50))
        let plan = try await s.builder.plan(HorizonSubmissionOptions(licence: "CC0"))
        XCTAssertEqual(plan.maskedFrames.count, 50)
    }

    func testExtrasAreReducedOnlyUnlessFullResolutionIsAsked() async throws {
        let s = try makeSequence(frames: 4, ext: "jpg")
        try paint(s, frames: [0])
        let reducedOnly = try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8), to: staging())
        var names = Set(try files(reducedOnly).keys.filter { $0.hasPrefix("frames") })
        // a frame goes in one folder only, and a small reduced-only one keeps its size
        XCTAssertEqual(names, ["frames/frame_000.jpg", "frames-reduced/frame_001.png",
                               "frames-reduced/frame_002.png", "frames-reduced/frame_003.png"])
        let small = try XCTUnwrap(PixelatedImage(filename: reducedOnly.directory
          .appendingPathComponent("frames-reduced/frame_001.png").path))
        XCTAssertEqual([small.width, small.height], [96, 64])

        let full = try await s.builder.write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8, fullResolutionExtras: true),
          to: staging())
        try assertValid(full)
        names = Set(try files(full).keys.filter { $0.hasPrefix("frames") })
        XCTAssertEqual(names, Set((0..<4).map { "frames/frame_00\($0).jpg" }))
        XCTAssertNotEqual(full.id, reducedOnly.id)
    }

    func testFramesSharingAStemAreRefused() async throws {
        let s = try makeSequence(frames: 2)
        let dir = (s.paths[0] as NSString).deletingLastPathComponent
        try FileManager.default.copyItem(atPath: s.paths[0], toPath: "\(dir)/frame_000.tif")
        // Discovery now refuses such a folder, so no sequence can reach the builder's own check.
        XCTAssertThrowsError(try ImageSequence(dirname: dir,
                                               supportedImageFileTypes: [".png", ".tif"])) { error in
            XCTAssertTrue("\(error)".contains("frame_000.png"), "\(error)")
            XCTAssertTrue("\(error)".contains("frame_000.tif"), "\(error)")
        }
    }

    // MARK: - Estimate

    func testTheEstimateIsWithinTenPercent() async throws {
        let s = try makeSequence(frames: 30, width: 3400, height: 80, ext: "jpg")
        try paint(s, frames: [2, 11])
        try write(try maskImage(width: s.width, height: s.height, row: 20),
                  s.automaticDir, "reference.tiff")
        for options in [
          HorizonSubmissionOptions(licence: "CC0"),
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8),
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 24, fullResolutionExtras: true),
        ] {
            let plan = try await s.builder.plan(options)
            let submission = try await s.builder.write(options, to: staging())
            let actual = try files(submission).values.reduce(0) { $0 + $1.count }
            XCTAssertEqual(Double(plan.estimatedBytes), Double(actual),
                           accuracy: 0.1 * Double(actual),
                           "extras \(options.extraFrames) full \(options.fullResolutionExtras)")
        }
    }

    // MARK: - Chosen frames and per-frame details

    /// Three painted frames of a moving sequence, each with an automatic mask and an
    /// interaction record of its own.
    private func paintedMovingSequence() throws -> Sequence {
        let s = try makeSequence(frames: 4, moving: true)
        try paint(s, frames: [0, 1, 2])
        for i in 0..<3 {
            let name = ImageAccessor.losslessIntermediateName(removePath(fromString: s.paths[i]))
            try write(try maskImage(width: s.width, height: s.height, row: 10),
                      s.automaticDir, name)
            HorizonInteractionStore.write(
              HorizonPaintInteraction(firstHorizonY: [Int?](repeating: 20, count: s.width)),
              to: HorizonInteractionStore.directory(
                referenceDir: URL(fileURLWithPath: s.referenceDir), frameFileName: name),
              viewWidth: s.width, viewHeight: s.height, width: s.width, height: s.height)
        }
        return s
    }

    private func submitted(_ s: Sequence,
                           _ options: HorizonSubmissionOptions) async throws -> [String: Any]
    {
        let submission = try await s.builder.write(options, to: staging())
        try assertValid(submission)
        return try readJSON(submission)
    }

    func testChosenFramesLimitEverythingSent() async throws {
        let s = try paintedMovingSequence()
        let options = HorizonSubmissionOptions(licence: "CC0", precision: .exact, frames: [2, 0, 2])

        let plan = try await s.builder.plan(options)
        XCTAssertEqual(plan.maskedFrames, [0, 2])
        let all = try await s.builder.plan(HorizonSubmissionOptions(licence: "CC0"))
        XCTAssertEqual(all.maskedFrames, [0, 1, 2])
        XCTAssertLessThan(plan.estimatedBytes, all.estimatedBytes)

        let submission = try await s.builder.write(options, to: staging())
        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertEqual(try list(json, "frames").map { $0["index"] as? Int }, [0, 2])
        for key in ["masks", "auto_mask"] {
            XCTAssertEqual(try list(json, key).map { $0["applies_to"] as? String },
                           ["frame_000.png", "frame_002.png"], key)
        }
        XCTAssertEqual(try list(json, "interaction").map { $0["frame"] as? String },
                       ["frame_000.png", "frame_002.png"])
        XCTAssertEqual(try files(submission).keys.filter { $0.contains("frame_001") }, [])
        let actual = try files(submission).values.reduce(0) { $0 + $1.count }
        XCTAssertEqual(Double(plan.estimatedBytes), Double(actual), accuracy: 0.1 * Double(actual))
    }

    func testAChosenFrameMustBePainted() async throws {
        let s = try paintedMovingSequence()
        for index in [3, 99, -1] {
            await assertThrows(.notPainted(index)) {
                _ = try await s.builder.plan(
                  HorizonSubmissionOptions(licence: "CC0", frames: [0, index]))
            }
        }
        let none = HorizonSubmissionOptions(licence: "CC0", frames: [])
        await assertThrows(.nothingPainted) { _ = try await s.builder.plan(none) }
        await assertThrows(.nothingPainted) {
            _ = try await s.builder.write(none, to: self.staging())
        }
    }

    func testMixedPrecisionsAreWrittenOnEveryMask() async throws {
        let s = try paintedMovingSequence()
        let json = try await submitted(s, HorizonSubmissionOptions(
          licence: "CC0", precision: .exact,
          frameDetails: [1: HorizonFrameDetails(precision: .approximate)]))
        XCTAssertEqual(json["precision"] as? String, "approximate")
        XCTAssertEqual(try list(json, "masks").map { $0["precision"] as? String },
                       ["exact", "approximate", "exact"])
        // nothing was said of tags, so a frame with details has none, like the set
        XCTAssertTrue(try list(json, "masks").allSatisfy { $0["tags"] == nil })
    }

    func testAUniformSetHasNoPerMaskKeys() async throws {
        let s = try paintedMovingSequence()
        // the frames agree with each other, though not with the set; frame 3 is not sent
        let same = HorizonFrameDetails(precision: .exact, tags: ["snow", "moon"])
        let json = try await submitted(s, HorizonSubmissionOptions(
          licence: "CC0", precision: .approximate, tags: ["trees_near"],
          frameDetails: [0: same, 1: same, 2: same,
                         3: HorizonFrameDetails(precision: .approximate, tags: ["water"])]))
        XCTAssertEqual(json["precision"] as? String, "exact")
        XCTAssertEqual(json["tags"] as? [String], ["snow", "moon"])
        for mask in try list(json, "masks") {
            XCTAssertEqual(Set(mask.keys), ["file", "sha256", "applies_to"])
        }
    }

    func testMixedTagsAreAUnionAtTheTopAndAListOnEveryMask() async throws {
        let s = try paintedMovingSequence()
        let json = try await submitted(s, HorizonSubmissionOptions(
          licence: "CC0", precision: .exact, tags: ["water", "trees_near"],
          frameDetails: [1: HorizonFrameDetails(tags: ["city_lights", "snow"]),
                         2: HorizonFrameDetails(precision: .exact)]))
        XCTAssertEqual(json["tags"] as? [String],
                       ["trees_near", "snow", "water", "city_lights"])
        XCTAssertEqual(try list(json, "masks").map { $0["tags"] as? [String] },
                       [["trees_near", "water"], ["snow", "city_lights"], []])
        XCTAssertEqual(json["precision"] as? String, "exact")
        XCTAssertTrue(try list(json, "masks").allSatisfy { $0["precision"] == nil })
    }

    func testAStationarySequenceIgnoresChosenFramesAndDetails() async throws {
        let s = try makeSequence(frames: 4)
        try paint(s, frames: [0, 2])
        for frames in [[], [3], [0]] {
            let json = try await submitted(s, HorizonSubmissionOptions(
              licence: "CC0", precision: .exact, tags: ["snow"], frames: frames,
              frameDetails: [0: HorizonFrameDetails(precision: .approximate, tags: ["moon"])]))
            XCTAssertEqual(try list(json, "frames").map { $0["index"] as? Int }, [0, 2])
            XCTAssertEqual(json["precision"] as? String, "exact")
            XCTAssertEqual(json["tags"] as? [String], ["snow"])
            XCTAssertEqual(Set(try list(json, "masks")[0].keys),
                           ["file", "sha256", "applies_to", "painted_on"])
        }
    }

    /// The order StarCore sends tags in is the one the apps show them in.
    func testTheTagOrderIsTheApps() throws {
        let url = URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .deletingLastPathComponent()
          .appendingPathComponent("gherkin/ui/vectors/horizonSubmission.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url))
                                   as? [String: Any])
        XCTAssertEqual(json["tags"] as? [String], HorizonSubmissionOptions.tagOrder)
    }

    // MARK: - Location

    #if canImport(ImageIO)
    /// Rewrite `path` through ImageIO with a GPS position.
    private func addGPS(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let type = try XCTUnwrap(CGImageSourceGetType(source))
        let destination = try XCTUnwrap(
          CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil))
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 37.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 118.25, kCGImagePropertyGPSLongitudeRef: "W",
        ]
        CGImageDestinationAddImage(destination, image,
                                   [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertTrue(try hasGPS(Data(contentsOf: url)), "the fixture carries GPS: \(path)")
    }

    private func hasGPS(_ data: Data) throws -> Bool {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(
          CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    private func pixels(_ path: String) throws -> Data {
        let image = try XCTUnwrap(PixelatedImage(filename: path), path)
        switch image.imageData {
        case .eightBit(let buffer): return Data(buffer: buffer)
        case .sixteenBit(let buffer): return Data(buffer: buffer)
        case .thirtyTwoBit(let buffer): return Data(buffer: buffer)
        }
    }

    /// The bytes from the first start-of-scan marker on.
    private func scanData(_ data: Data) throws -> Data {
        let start = try XCTUnwrap(data.range(of: Data([0xFF, 0xDA])))
        let end = try XCTUnwrap(data.range(of: Data([0xFF, 0xD9]), options: .backwards))
        return Data(data[start.lowerBound..<end.upperBound])
    }

    private func assertNoGPS(bits: Int, ext: String,
                             file: StaticString = #filePath, line: UInt = #line) async throws
    {
        let s = try makeSequence(frames: 3, width: 3300, height: 66, bits: bits, ext: ext)
        for path in s.paths { try addGPS(path) }
        try paint(s, frames: [1])
        let options = HorizonSubmissionOptions(licence: "CC0", extraFrames: 8,
                                               fullResolutionExtras: true)
        let plan = try await s.builder.plan(options)
        let submission = try await s.builder.write(options, to: staging())
        try assertValid(submission, file: file, line: line)
        let written = try files(submission)
        for (name, data) in written where name != "submission.json" {
            XCTAssertFalse(try hasGPS(data), name, file: file, line: line)
            XCTAssertFalse(HorizonSubmissionMetadata.carriesLocation(data), name,
                           file: file, line: line)
        }
        for i in 0..<3 {
            let name = "frames/frame_00\(i).\(ext)"
            let original = try Data(contentsOf: URL(fileURLWithPath: s.paths[i]))
            let cleaned = try XCTUnwrap(written[name], name, file: file, line: line)
            XCTAssertNotEqual(cleaned, original, file: file, line: line)
            let output = submission.directory.appendingPathComponent(name).path
            XCTAssertEqual(try pixels(output), try pixels(s.paths[i]), name,
                           file: file, line: line)
            XCTAssertEqual(PixelatedImage(filename: output)?.bitsPerComponent, bits,
                           file: file, line: line)
            if ext == "jpg" {
                XCTAssertEqual(try scanData(cleaned), try scanData(original),
                               "the image data is not re-encoded", file: file, line: line)
            }
        }
        let actual = written.values.reduce(0) { $0 + $1.count }
        XCTAssertEqual(Double(plan.estimatedBytes), Double(actual),
                       accuracy: 0.1 * Double(actual), file: file, line: line)
    }

    func testNoGPSSurvivesFromAJPEG() async throws { try await assertNoGPS(bits: 8, ext: "jpg") }
    func testNoGPSSurvivesFromAnEightBitTIFF() async throws {
        try await assertNoGPS(bits: 8, ext: "tif")
    }
    func testNoGPSSurvivesFromASixteenBitTIFF() async throws {
        try await assertNoGPS(bits: 16, ext: "tif")
    }
    func testNoGPSSurvivesFromAPNG() async throws {
        let s = try makeSequence(frames: 1)
        try addGPS(s.paths[0])
        try paint(s, frames: [0])
        let submission = try await s.builder.write(HorizonSubmissionOptions(licence: "CC0"),
                                                   to: staging())
        for (name, data) in try files(submission) where name != "submission.json" {
            XCTAssertFalse(try hasGPS(data), name)
        }
        let output = submission.directory.appendingPathComponent("frames/frame_000.png").path
        XCTAssertEqual(try pixels(output), try pixels(s.paths[0]))
    }
    #endif

    /// A JPEG with the given segments ahead of its tables and `trailer` after its end.
    private func jpeg(segments: [(UInt8, String)] = [], trailer: String = "") throws -> Data {
        let path = root.appendingPathComponent("\(UUID().uuidString).jpg").path
        XCTAssertTrue(try frameImage(width: 32, height: 24, bits: 8, seed: 1).mat.write(to: path))
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        var out = Data([0xFF, 0xD8])
        for (marker, text) in segments {
            let length = text.utf8.count + 2
            out.append(contentsOf: [0xFF, marker, UInt8(length >> 8), UInt8(length & 0xFF)])
            out.append(contentsOf: Array(text.utf8))
        }
        out.append(data.dropFirst(2))
        out.append(contentsOf: Array(trailer.utf8))
        return out
    }

    func testLocationIsFoundBeyondExif() throws {
        let xmp = "http://ns.adobe.com/xap/1.0/\0<x exif:GPSLatitude=\"37,30N\"/>"
        let extended = "http://ns.adobe.com/xmp/extension/\0" + String(repeating: "A", count: 40)
        XCTAssertFalse(HorizonSubmissionMetadata.carriesLocation(try jpeg()))
        XCTAssertFalse(HorizonSubmissionMetadata.carriesLocation(
          try jpeg(segments: [(0xE1, "http://ns.adobe.com/xap/1.0/\0<x/>"), (0xFE, "hello")])))
        for data in [
          try jpeg(segments: [(0xE1, xmp)]),
          try jpeg(segments: [(0xE1, extended + "<x exif:GP"), (0xE1, extended + "SLatitude/>")]),
          try jpeg(segments: [(0xE1, "Exif\0\0not a tiff")]),
          try jpeg(segments: [(0xFE, "GPS 37.5 -118.25")]),
          try jpeg(trailer: "\u{1}Exif\0\0more"),
          try jpeg(trailer: "....ftypmp42"),
        ] {
            XCTAssertTrue(HorizonSubmissionMetadata.carriesLocation(data))
            let stripped = try XCTUnwrap(HorizonSubmissionMetadata.strippedJPEG(data))
            XCTAssertFalse(HorizonSubmissionMetadata.carriesLocation(stripped))
            XCTAssertEqual(stripped, try XCTUnwrap(
              HorizonSubmissionMetadata.strippedJPEG(try jpeg())))
        }
        // what cannot be parsed counts as location
        let truncated = Data(try jpeg().dropLast(10))
        XCTAssertTrue(HorizonSubmissionMetadata.carriesLocation(truncated))
        XCTAssertNil(HorizonSubmissionMetadata.strippedJPEG(truncated))
        XCTAssertTrue(HorizonSubmissionMetadata.carriesLocation(
          Data([0x49, 0x49, 43, 0, 8, 0, 0, 0, 0, 0, 0, 0])), "BigTIFF")
        XCTAssertTrue(HorizonSubmissionMetadata.carriesLocation(
          Data([0x49, 0x49, 42, 0, 200, 0, 0, 0])), "an IFD past the end")
        XCTAssertTrue(HorizonSubmissionMetadata.carriesLocation(Data("GIF89a".utf8)))
    }

    func testPNGTextChunksAreSearched() {
        func png(_ type: String, _ text: String) -> Data {
            func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
                [0, 0, 0, UInt8(body.count)] + Array(type.utf8) + body + [0, 0, 0, 0]
            }
            return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
                          + chunk(type, Array(text.utf8)) + chunk("IEND", []))
        }
        func located(_ data: Data) -> Bool { HorizonSubmissionMetadata.carriesLocation(data) }
        XCTAssertFalse(located(png("tEXt", "Comment\0hi")))
        XCTAssertTrue(located(png("tEXt", "Comment\0GPS 1 2")))
        XCTAssertTrue(located(png("tEXt", "Raw profile type exif\0abcd")))
        XCTAssertTrue(located(png("zTXt", "Comment\0\0xx")))
        XCTAssertTrue(located(png("iTXt", "Comment\0\u{1}\0\0\0xx")))
        XCTAssertFalse(located(png("iTXt", "Comment\0\0\0\0\0hi")))
    }

    func testThePortableSHA256Matches() {
        XCTAssertEqual(HorizonSubmissionBuilder.portableSHA256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        for count in [0, 1, 55, 56, 63, 64, 65, 1000] {
            let data = Data((0..<count).map { UInt8($0 % 251) })
            XCTAssertEqual(HorizonSubmissionBuilder.portableSHA256Hex(data),
                           HorizonSubmissionBuilder.sha256Hex(data), "\(count)")
        }
    }

    // MARK: - Capture of the automatic mask

    private func captureHarness(moving: Bool) async throws -> FrameHarness {
        let h = try await FrameHarness.make(frameCount: 3, width: 64, height: 48,
                                            named: "submission")
        harness = h
        await h.updateConfig { $0.tripodHeadWasMoving = moving }
        return h
    }

    private func horizonRow(_ path: String) -> Int? {
        PixelatedImage(filename: path).flatMap {
            CombinedHorizonDetector.extractHorizonY(from: $0)[0]
        }
    }

    private func assertCaptureAndSubmit(moving: Bool, seedBySaving: Bool) async throws {
        let h = try await captureHarness(moving: moving)
        let frame = h.frames[1]
        let config = await h.configManager.config()
        let name = moving ? "frame_001.tiff" : "reference.tiff"
        let captured = "\(config.tempOutputPath)/horizonAuto/\(name)"
        try h.plantImage(try maskImage(width: 64, height: 48, row: 10), ofType: .horizon,
                         frameIndex: 1)
        try h.plantImage(try maskImage(width: 64, height: 48, row: 20), ofType: .mergedHorizon,
                         frameIndex: 1)
        // a stationary sequence's own merge, which the painter prefers to the merged mask
        if !moving {
            try h.plantReferenceMask(try maskImage(width: 64, height: 48, row: 24),
                                     perFrame: false)
        }
        let automatic = moving ? 20 : 24

        if !seedBySaving {
            _ = try await frame.loadBestExistingHorizonAsViewY(viewWidth: 64, viewHeight: 48)
            XCTAssertEqual(horizonRow(captured), automatic)
        }
        for painted in [30, 36] {
            try await frame.saveHorizonReferenceMask(
              paintedYPerColumn: [Int?](repeating: painted, count: 64),
              viewWidth: 64, viewHeight: 48)
            _ = try await frame.loadBestExistingHorizonAsViewY(viewWidth: 64, viewHeight: 48)
            XCTAssertEqual(horizonRow(captured), automatic, "painted data never replaces it")
        }

        let submission = try await HorizonSubmissionBuilder(config: config,
                                                            imageSequence: h.imageSequence)
          .write(HorizonSubmissionOptions(licence: "CC0"), to: staging())
        let json = try readJSON(submission)
        let entry = try XCTUnwrap(try list(json, "auto_mask").first)
        XCTAssertEqual(entry["applies_to"] as? String, moving ? "frame_001.tiff" : "all")
        XCTAssertEqual(json["star_version"] as? String, Config.latestVersion)
        let sent = submission.directory.appendingPathComponent(entry["file"] as! String).path
        XCTAssertEqual(horizonRow(sent), automatic)
        let mask = try XCTUnwrap(try list(json, "masks").first)["file"] as! String
        XCTAssertEqual(horizonRow(submission.directory.appendingPathComponent(mask).path), 36)
        let line = await frame.loadAutomaticHorizonAsViewY(viewWidth: 32, viewHeight: 24)
        XCTAssertEqual(line, [Int?](repeating: automatic / 2, count: 32),
                       "the kept line, in the view's size")
    }

    func testReadingTheAutomaticHorizonComputesAndWritesNothing() async throws {
        for moving in [false, true] {
            let h = try await captureHarness(moving: moving)
            let config = await h.configManager.config()
            try h.plantImage(try maskImage(width: 64, height: 48, row: 20),
                             ofType: .mergedHorizon, frameIndex: 1)
            let line = await h.frames[1].loadAutomaticHorizonAsViewY(viewWidth: 64, viewHeight: 48)
            XCTAssertNil(line, "nothing was kept, whatever masks there are")
            XCTAssertFalse(FileManager.default.fileExists(
                             atPath: "\(config.tempOutputPath)/horizonAuto"))
        }
    }

    func testCaptureWhenTheStationaryPainterIsSeeded() async throws {
        try await assertCaptureAndSubmit(moving: false, seedBySaving: false)
    }
    func testCaptureBeforeTheFirstStationarySave() async throws {
        try await assertCaptureAndSubmit(moving: false, seedBySaving: true)
    }
    func testCaptureWhenTheMovingPainterIsSeeded() async throws {
        try await assertCaptureAndSubmit(moving: true, seedBySaving: false)
    }
    func testCaptureBeforeTheFirstMovingSave() async throws {
        try await assertCaptureAndSubmit(moving: true, seedBySaving: true)
    }

    func testCaptureFollowsTheAutomaticMaskUntilThePainting() async throws {
        let h = try await captureHarness(moving: true)
        let config = await h.configManager.config()
        let captured = "\(config.tempOutputPath)/horizonAuto/frame_000.tiff"
        _ = try await h.frame.loadBestExistingHorizonAsViewY(viewWidth: 64, viewHeight: 48)
        XCTAssertFalse(FileManager.default.fileExists(atPath: captured), "nothing is computed")
        for row in [10, 20] {
            try h.plantImage(try maskImage(width: 64, height: 48, row: row), ofType: .horizon)
            _ = try await h.frame.loadBestExistingHorizonAsViewY(viewWidth: 64, viewHeight: 48)
            XCTAssertEqual(horizonRow(captured), row, "a newer automatic mask replaces it")
        }
    }

    // MARK: - The interaction record

    private func columns(_ row: Int) -> [Int?] { [Int?](repeating: row, count: 64) }

    /// A band painted from row 8 to 40, the first horizon found in it at row 20.
    private var banded: HorizonPaintInteraction {
        var top = columns(8)
        top[0] = nil   // a column the brush missed
        return HorizonPaintInteraction(firstHorizonY: columns(20), bandTopY: top,
                                       bandBottomY: columns(40))
    }

    private func save(_ frame: FrameAirplaneRemover, row: Int,
                      _ interaction: HorizonPaintInteraction?) async throws
    {
        try await frame.saveHorizonReferenceMask(
          paintedYPerColumn: columns(row), viewWidth: 64, viewHeight: 48,
          interaction: interaction)
    }

    private func recordDirectory(_ h: FrameHarness, frame: Int) throws -> URL {
        let (directory, name) = try XCTUnwrap(h.horizonReferenceDirectory(frameIndex: frame))
        return HorizonInteractionStore.directory(referenceDir: directory, frameFileName: name)
    }

    private func submit(_ h: FrameHarness) async throws -> HorizonSubmission {
        let config = await h.configManager.config()
        return try await HorizonSubmissionBuilder(config: config, imageSequence: h.imageSequence)
          .write(HorizonSubmissionOptions(licence: "CC0"), to: staging())
    }

    private func assertBandedSubmission(moving: Bool) async throws {
        let h = try await captureHarness(moving: moving)
        try await save(h.frames[1], row: 30, banded)

        let submission = try await submit(h)

        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertEqual(json["schema"] as? Int, 2)
        let records = try list(json, "interaction")
        XCTAssertEqual(records.count, 1)
        let record = records[0]
        XCTAssertEqual(record["frame"] as? String, "frame_001.tiff")
        XCTAssertEqual(record["method"] as? String, "combined-band")
        XCTAssertEqual(record["star_version"] as? String, Config.latestVersion)
        func sent(_ value: Any?) throws -> String {
            let file = try XCTUnwrap((value as? [String: Any])?["file"] as? String)
            return submission.directory.appendingPathComponent(file).path
        }
        XCTAssertEqual(horizonRow(try sent(record["first_mask"])), 20)
        let corrected = try XCTUnwrap(try list(json, "masks").first)
        XCTAssertEqual(horizonRow(try sent(corrected)), 30)
        let band = try XCTUnwrap(PixelatedImage(filename: try sent(record["band"])))
        XCTAssertEqual([band.width, band.height, band.bitsPerComponent, band.componentsPerPixel],
                       [64, 48, 8, 1])
        guard case .eightBit(let pixels) = band.imageData else { return XCTFail("not 8 bit") }
        for y in 0..<48 {
            XCTAssertEqual(pixels[y * 64 + 32], (8...40).contains(y) ? 255 : 0, "row \(y)")
            XCTAssertEqual(pixels[y * 64], 0, "nothing is filled in where nothing was painted")
        }

        // what the schema forbids in a record
        let schema = try schema()
        let breakages: [(String, (inout [String: Any]) -> Void)] = [
            ("missing band", { $0["band"] = nil }),
            ("missing first mask", { $0["first_mask"] = nil }),
            ("null first mask", { $0["first_mask"] = NSNull() }),
            ("bad method", { $0["method"] = "guess" }),
            ("empty version", { $0["star_version"] = "" }),
            ("extra key", { $0["path"] = "/x" }),
            ("outside interaction", { $0["band"] = ["file": "masks/x.tif",
                                                    "sha256": String(repeating: "0", count: 64)] }),
            ("bad sha", { $0["first_mask"] = ["file": "interaction/x.tif", "sha256": "abc"] }),
        ]
        for (label, breakage) in breakages {
            var broken = record
            breakage(&broken)
            var whole = json
            whole["interaction"] = [broken]
            XCTAssertFalse(try SchemaCheck.errors(whole, schema).isEmpty, label)
        }
    }

    func testABandPaintedStationarySaveIsSubmitted() async throws {
        try await assertBandedSubmission(moving: false)
    }
    func testABandPaintedMovingSaveIsSubmitted() async throws {
        try await assertBandedSubmission(moving: true)
    }

    func testASeededSaveIsRecordedOnlyOnAnUnpaintedFrame() async throws {
        for moving in [false, true] {
            let h = try await captureHarness(moving: moving)
            let frame = h.frames[1]
            let directory = try recordDirectory(h, frame: 1)

            try await save(frame, row: 30, HorizonPaintInteraction(firstHorizonY: columns(12)))
            let record = try XCTUnwrap(HorizonInteractionStore.record(in: directory), "\(moving)")
            XCTAssertEqual(record.method, .automatic)
            XCTAssertEqual(record.starVersion, Config.latestVersion)
            let first = directory.appendingPathComponent("first.tif").path
            XCTAssertEqual(horizonRow(first), 12)
            XCTAssertFalse(FileManager.default.fileExists(
                             atPath: directory.appendingPathComponent("band.tif").path))

            // re-opened: what the painter was seeded with is now the user's own horizon
            try await save(frame, row: 34, HorizonPaintInteraction(firstHorizonY: columns(30)))
            try await save(frame, row: 35, nil)
            XCTAssertEqual(horizonRow(first), 12, "\(moving)")

            // a repaint from a band is a new first attempt
            try await save(frame, row: 36, banded)
            XCTAssertEqual(HorizonInteractionStore.record(in: directory)?.method, .combinedBand)
            XCTAssertEqual(horizonRow(first), 20)

            let submitted = try await submit(h)
            try assertValid(submitted)
            XCTAssertEqual(try list(try readJSON(submitted), "interaction").count, 1)
            h.cleanUp()
        }
    }

    func testASaveWithoutAnInteractionDropsAStaleRecord() async throws {
        let h = try await captureHarness(moving: true)
        try await save(h.frames[1], row: 30, banded)
        let (referenceDir, name) = try XCTUnwrap(h.horizonReferenceDirectory(frameIndex: 1))
        // the painting is cleared, which leaves the record behind
        try FileManager.default.removeItem(at: referenceDir.appendingPathComponent(name))
        try await save(h.frames[1], row: 30, nil)
        XCTAssertFalse(FileManager.default.fileExists(
                         atPath: try recordDirectory(h, frame: 1).path))
        let json = try readJSON(try await submit(h))
        XCTAssertTrue(json["interaction"] is NSNull)
    }

    func testTheInteractionFolderDoesNotMarkAStationarySequencePainted() async throws {
        let h = try await captureHarness(moving: false)
        try h.plantReferenceMask(try maskImage(width: 64, height: 48, row: 30), perFrame: false)
        let (referenceDir, _) = try XCTUnwrap(h.horizonReferenceDirectory())
        HorizonInteractionStore.write(banded, to: try recordDirectory(h, frame: 0),
                                      viewWidth: 64, viewHeight: 48, width: 64, height: 48)
        let config = await h.configManager.config()
        XCTAssertFalse(HorizonAutomaticMask.staticReferenceIsPainted(config: config,
                                                                     referenceDir: referenceDir))
        let removed = await FrameGraphBuilder.removeAutomaticStaticReference(config: config)
        XCTAssertTrue(removed)
    }

    func testAnUnusableRecordIsLeftOut() async throws {
        let h = try await captureHarness(moving: true)
        for i in 0..<3 { try await save(h.frames[i], row: 30, banded) }
        try Data("junk".utf8).write(
          to: try recordDirectory(h, frame: 0).appendingPathComponent("record.json"))
        try FileManager.default.removeItem(
          at: try recordDirectory(h, frame: 1).appendingPathComponent("band.tif"))

        let submission = try await submit(h)

        try assertValid(submission)
        let json = try readJSON(submission)
        XCTAssertEqual(try list(json, "interaction").map { $0["frame"] as? String },
                       ["frame_002.tiff"])
        XCTAssertEqual(try files(submission).keys.filter { $0.hasPrefix("interaction/") }.sorted(),
                       ["interaction/frame_002-band.tif", "interaction/frame_002-first.tif"])
    }

    func testAnInteractionOfTheWrongSizeIsNotKept() async throws {
        let h = try await captureHarness(moving: true)
        try await save(h.frame, row: 30, HorizonPaintInteraction(firstHorizonY: [10, 10]))
        XCTAssertFalse(FileManager.default.fileExists(
                         atPath: try recordDirectory(h, frame: 0).path))
    }

    func testNothingIsCapturedOnAStationarySequenceAlreadyPainted() async throws {
        let h = try await captureHarness(moving: false)
        try h.plantImage(try maskImage(width: 64, height: 48, row: 20), ofType: .mergedHorizon,
                         frameIndex: 2)
        try h.plantReferenceMask(try maskImage(width: 64, height: 48, row: 30), perFrame: true)
        try h.plantReferenceMask(try maskImage(width: 64, height: 48, row: 30), perFrame: false)
        _ = try await h.frames[2].loadBestExistingHorizonAsViewY(viewWidth: 64, viewHeight: 48)
        let config = await h.configManager.config()
        XCTAssertFalse(FileManager.default.fileExists(
                         atPath: "\(config.tempOutputPath)/horizonAuto/reference.tiff"))
    }
}

/// Just enough of JSON Schema for the submission schema.  A keyword it does not know is an
/// error, so the schema cannot grow a rule that nothing checks.
private enum SchemaCheck {
    struct Unknown: Error { let keyword: String }

    static func errors(_ value: Any, _ schema: [String: Any], at path: String = "$") throws
      -> [String]
    {
        var out: [String] = []
        for (keyword, rule) in schema {
            switch keyword {
            case "$schema", "title":
                break
            case "type":
                let types = rule as? [String] ?? [rule as! String]
                if !types.contains(where: { isType(value, $0) }) {
                    out.append("\(path): not \(types)")
                }
            case "const":
                if !same(value, rule) { out.append("\(path): not \(rule)") }
            case "enum":
                if !(rule as! [Any]).contains(where: { same(value, $0) }) {
                    out.append("\(path): not one of the allowed values")
                }
            case "required":
                if let object = value as? [String: Any] {
                    for key in rule as! [String] where object[key] == nil {
                        out.append("\(path): no \(key)")
                    }
                }
            case "properties":
                if let object = value as? [String: Any] {
                    for (key, child) in rule as! [String: [String: Any]] {
                        if let v = object[key] {
                            out += try errors(v, child, at: "\(path).\(key)")
                        }
                    }
                }
            case "additionalProperties":
                guard rule as? Bool == false else { throw Unknown(keyword: keyword) }
                if let object = value as? [String: Any] {
                    let known = schema["properties"] as? [String: Any] ?? [:]
                    for key in object.keys where known[key] == nil {
                        out.append("\(path): unexpected \(key)")
                    }
                }
            case "items":
                if let array = value as? [Any] {
                    for (i, v) in array.enumerated() {
                        out += try errors(v, rule as! [String: Any], at: "\(path)[\(i)]")
                    }
                }
            case "minItems":
                if let array = value as? [Any], array.count < rule as! Int {
                    out.append("\(path): too few items")
                }
            case "minimum":
                if let number = value as? NSNumber, number.doubleValue < (rule as! NSNumber).doubleValue {
                    out.append("\(path): below \(rule)")
                }
            case "minLength":
                if let text = value as? String, text.count < rule as! Int {
                    out.append("\(path): too short")
                }
            case "pattern":
                if let text = value as? String,
                   text.range(of: rule as! String, options: .regularExpression) == nil
                {
                    out.append("\(path): '\(text)' does not match \(rule)")
                }
            default:
                throw Unknown(keyword: keyword)
            }
        }
        return out
    }

    private static func isType(_ value: Any, _ type: String) -> Bool {
        switch type {
        case "object": return value is [String: Any]
        case "array": return value is [Any]
        case "string": return value is String
        case "null": return value is NSNull
        case "integer":
            guard let number = value as? NSNumber else { return false }
            return number.doubleValue == number.doubleValue.rounded()
        default: return false
        }
    }

    /// The schema only compares strings, numbers and null.  (Linux has no `isEqual` on
    /// `AnyObject`.)
    private static func same(_ a: Any, _ b: Any) -> Bool {
        if a is NSNull || b is NSNull { return a is NSNull && b is NSNull }
        if let a = a as? String { return a == b as? String }
        if let a = a as? NSNumber, let b = b as? NSNumber { return a == b }
        return false
    }
}
