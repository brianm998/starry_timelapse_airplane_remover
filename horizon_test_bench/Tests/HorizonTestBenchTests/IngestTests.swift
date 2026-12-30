import XCTest
import StarCore
import StarCppBridge
@testable import horizon_test_bench

final class IngestTests: XCTestCase {
    var root = ""
    var manifestPath = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "htb-ingest-\(UUID().uuidString)"
        try FileManager.default.createDirectory(
            atPath: root + "/incoming", withIntermediateDirectories: true)
        manifestPath = root + "/manifest.json"
        try Ingest.writeManifest(CorpusManifest(schema: 1, samples: []), to: manifestPath)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    // MARK: - Fixtures

    /// Writes a gray image whose values (0-255, scaled for 16 bit) come from `value`.
    func writeImage(
        _ path: String, width: Int, height: Int, bits: Int = 8, value: (Int, Int) -> Int
    ) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        func wrap(_ data: UnsafeMutableRawPointer) -> MatWrapper {
            MatWrapper(
                width: width, height: height,
                cvType: MatWrapper.cvType(forBitsPerComponent: Int32(bits), componentsPerPixel: 1),
                bytesPerRow: width * bits / 8, data: data, takeOwnership: true)
        }
        let mat: MatWrapper
        if bits == 8 {
            var pixels = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height { for x in 0..<width { pixels[y * width + x] = UInt8(value(x, y)) } }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        } else {
            var pixels = [UInt16](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width { pixels[y * width + x] = UInt16(value(x, y) * 257) }
            }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        }
        XCTAssertTrue(mat.write(to: path), path)
    }

    /// A submission with a flat horizon at 60% of the height.
    @discardableResult
    func submission(
        _ id: String, group: String = "g", kind: String = "stationary", width: Int = 200,
        height: Int = 100, ext: String = "png", bits: Int = 8, frames: Int = 2,
        precision: String? = nil, tags: [String] = [], notes: String = "",
        maskSize: (Int, Int)? = nil, maskValue: ((Int, Int) -> Int)? = nil,
        stem: String = "f", source: String = "maintainer",
        sky: ((Int, Int) -> Int)? = nil
    ) throws -> String {
        let dir = "\(root)/incoming/\(id)"
        let horizon = height * 6 / 10
        var frameList: [[String: Any]] = []
        var maskList: [[String: Any]] = []
        let (mw, mh) = maskSize ?? (width, height)
        for i in 0..<frames {
            let name = "\(stem)\(i).\(ext)"
            try writeImage("\(dir)/frames/\(name)", width: width, height: height, bits: bits) { x, y in
                y < horizon ? (sky?(x, width) ?? 100 + (x * 7 / max(1, width / 20) + i) % 40) : 10
            }
            frameList.append([
                "name": name, "index": i * 10, "role": "extra", "file": "frames/\(name)",
                "sha256": try CorpusLoader.sha256Hex(path: "\(dir)/frames/\(name)"),
            ])
            if kind == "moving" || i == 0 {
                let mask = kind == "moving" ? "masks/\(stem)\(i).png" : "masks/horizon.png"
                try writeImage("\(dir)/\(mask)", width: mw, height: mh) { x, y in
                    maskValue?(x, y) ?? (y < mh * 6 / 10 ? 255 : 0)
                }
                maskList.append([
                    "file": mask, "applies_to": kind == "moving" ? name : "all",
                    "sha256": try CorpusLoader.sha256Hex(path: "\(dir)/\(mask)"),
                ])
            }
        }
        var json: [String: Any] = [
            "schema": 1, "id": id, "source": source, "scene_group": group,
            "sequence": ["name": id, "kind": kind, "frame_count": 500, "format": ext, "bit_depth": bits],
            "frames": frameList, "masks": maskList, "tags": tags, "notes": notes,
            "licence": "kept as is",
        ]
        json["precision"] = precision ?? NSNull()
        try writeJSON(json, "\(dir)/submission.json")
        return dir
    }

    func readJSON(_ path: String) throws -> [String: Any] {
        let data = try XCTUnwrap(FileManager.default.contents(atPath: path))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func writeJSON(_ json: [String: Any], _ path: String) throws {
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: path))
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Skies that differ clearly in which neighbouring cells are brighter: 0 brightens to the
    /// right, 1 darkens to the right, 2 brightens then darkens.
    func sky(_ kind: Int) -> (Int, Int) -> Int {
        switch kind {
        case 0: return { x, width in 40 + 160 * x / width }
        case 1: return { x, width in 200 - 160 * x / width }
        default: return { x, width in 40 + 160 * min(x, width - 1 - x) / width * 2 }
        }
    }

    /// A gray image from raw sample values (0...65535 for 16 bit, 0...255 for 8 bit).
    func writeRaw(
        _ path: String, width: Int, height: Int, bits: Int, value: (Int, Int) -> Int
    ) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        func wrap(_ data: UnsafeMutableRawPointer) -> MatWrapper {
            MatWrapper(
                width: width, height: height,
                cvType: MatWrapper.cvType(forBitsPerComponent: Int32(bits), componentsPerPixel: 1),
                bytesPerRow: width * bits / 8, data: data, takeOwnership: true)
        }
        let mat: MatWrapper
        if bits == 8 {
            var pixels = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height { for x in 0..<width { pixels[y * width + x] = UInt8(value(x, y)) } }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        } else {
            var pixels = [UInt16](repeating: 0, count: width * height)
            for y in 0..<height { for x in 0..<width { pixels[y * width + x] = UInt16(value(x, y)) } }
            mat = pixels.withUnsafeMutableBytes { wrap($0.baseAddress!) }
        }
        XCTAssertTrue(mat.write(to: path), path)
    }

    @discardableResult
    func accept(
        _ id: String, precision: String? = "exact", tags: [String] = [], force: Bool = false,
        separateGroup: Bool = false
    ) throws -> CorpusManifestSample {
        try Ingest.accept(
            id: id, root: root, manifestPath: manifestPath, precision: precision, tags: tags,
            force: force, separateGroup: separateGroup, log: { _ in })
    }

    func codes(_ id: String, precision: String? = "exact") throws -> [CheckCode] {
        let s = try Submission.load(directory: "\(root)/incoming/\(id)", id: id)
        return try IngestChecks.run(
            s, precision: precision, requirePrecision: true, corpusHashes: [:]
        ).findings.map(\.code)
    }

    // MARK: - A1 review

    func testReviewWritesOverlaysAndAnEscapedSheet() throws {
        try submission("good", width: 2000, height: 1000, frames: 5, notes: "<script>x&y</script>")
        try submission("move", group: "h", kind: "moving", ext: "tiff", bits: 16, frames: 3)
        let broken = try submission("broken", group: "i")
        try Data("not json".utf8).write(to: URL(fileURLWithPath: broken + "/submission.json"))
        try FileManager.default.createDirectory(
            atPath: root + "/incoming/._good", withIntermediateDirectories: true)
        try Data([0]).write(to: URL(fileURLWithPath: root + "/incoming/rejected.log"))

        let rows = try IngestReview.run(root: root, log: { _ in })

        XCTAssertEqual(rows.map(\.id), ["broken", "good", "move"])
        let good = rows[1]
        XCTAssertEqual(good.findings, [])
        XCTAssertEqual(good.format, "png 8-bit")
        // stationary: first, middle, last; moving: one per mask
        XCTAssertEqual(good.images, ["f0", "f2", "f4"].map { "good/review/\($0).png" })
        XCTAssertEqual(rows[2].images.count, 3)
        XCTAssertEqual(rows[2].format, "tiff 16-bit")
        XCTAssertTrue(rows[0].findings.first?.contains("ERROR") == true)
        for image in rows.flatMap(\.images) {
            XCTAssertTrue(exists("\(root)/incoming/\(image)"), image)
        }
        let overlay = try XCTUnwrap(PixelatedImage(filename: root + "/incoming/good/review/f0.png"))
        XCTAssertEqual(overlay.width, 1600)
        XCTAssertEqual(overlay.height, 800)
        XCTAssertEqual(overlay.componentsPerPixel, 3)

        let sheet = try String(contentsOfFile: root + "/incoming/review.html", encoding: .utf8)
        for text in ["good", "move", "broken", "stationary", "moving", "5 of 500", "png 8-bit",
                     "tiff 16-bit", "&lt;script&gt;x&amp;y&lt;/script&gt;", "good/review/f0.png"] {
            XCTAssertTrue(sheet.contains(text), text)
        }
        XCTAssertFalse(sheet.contains("<script>"))
    }

    func testReviewElsewhereLeavesTheCorpusRootAlone() throws {
        let dir = try submission("a")
        let out = root + "/out"
        try IngestReview.run(root: root, out: out, log: { _ in })
        XCTAssertTrue(exists(out + "/review.html"))
        XCTAssertTrue(exists(out + "/a/review/f0.png"))
        XCTAssertFalse(exists(dir + "/review"))
        XCTAssertFalse(exists(root + "/incoming/review.html"))
    }

    func testReviewOnlyReviewsOneSubmissionAndLeavesTheSheet() throws {
        let one = try submission("one")
        let other = try submission("two", group: "h")
        let sheet = root + "/incoming/review.html"
        try Data("old sheet".utf8).write(to: URL(fileURLWithPath: sheet))
        var logged: [String] = []

        let rows = try IngestReview.run(root: root, only: "one", log: { logged.append($0) })

        XCTAssertEqual(rows.map(\.id), ["one"])
        XCTAssertTrue(exists(one + "/review/f0.png"))
        XCTAssertFalse(exists(other + "/review"))
        XCTAssertEqual(try String(contentsOfFile: sheet, encoding: .utf8), "old sheet")
        XCTAssertEqual(logged.first, "one: ok")
        XCTAssertEqual(logged.dropFirst().map { $0 }, ["f0", "f1"].map {
            "overlay: \(root)/incoming/one/review/\($0).png"
        })
        for id in ["nope", "../one", ".hidden", ""] {
            XCTAssertThrowsError(try IngestReview.run(root: root, only: id, log: { _ in }), id)
        }
    }

    func readFirstFit(_ id: String) throws -> [[String: Any]] {
        let json = try readJSON("\(root)/incoming/\(id)/review/findings.json")
        return try XCTUnwrap(json["first_fit"] as? [[String: Any]])
    }

    func testReviewFirstFitIsZeroForAMatchAndTheOffsetOtherwise() throws {
        // painted horizon is at row 60 of 100
        try interactionSubmission("a", firstOfF0: { _, y in y < 60 ? 255 : 0 })
        try IngestReview.run(root: root, only: "a", log: { _ in })
        let fit = try readFirstFit("a")
        XCTAssertEqual(fit.map { $0["frame"] as? String }, ["f0.png", "f1.png"])
        XCTAssertEqual(fit[0]["star_version"] as? String, "0.12.7")
        XCTAssertEqual(fit[0]["method"] as? String, "combined-band")
        XCTAssertEqual(fit[0]["mean_error_pct"] as? Double, 0)
        XCTAssertEqual(fit[0]["p95_error_pct"] as? Double, 0)
        XCTAssertEqual(fit[0]["columns_off_pct"] as? Double, 0)
        // all sky: horizon at 100, 40 rows below the painted one
        XCTAssertEqual(try XCTUnwrap(fit[1]["mean_error_pct"] as? Double), 40, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fit[1]["p95_error_pct"] as? Double), 40, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fit[1]["columns_off_pct"] as? Double), 100, accuracy: 1e-9)
    }

    func testReviewFirstFitUsesTheApproximateMetricsAndResizes() throws {
        let dir = try interactionSubmission("b", maskSize: (100, 50))
        var json = try readJSON(dir + "/submission.json")
        json["precision"] = "approximate"
        try writeJSON(json, dir + "/submission.json")
        try IngestReview.run(root: root, only: "b", log: { _ in })
        let fit = try readFirstFit("b")
        // all ground against painted sky: every sky pixel missed
        XCTAssertEqual(try XCTUnwrap(fit[0]["sky_miss_pct"] as? Double), 100, accuracy: 1e-9)
        XCTAssertNotNil(fit[0]["ground_leak_pct"])
        XCTAssertNil(fit[0]["mean_error_pct"])
    }

    func testReviewFirstFitIsEmptyWithoutRecords() throws {
        try submission("plain")
        try IngestReview.run(root: root, only: "plain", log: { _ in })
        XCTAssertEqual(try readFirstFit("plain").count, 0)
    }

    func testReviewNeedsTheRoot() {
        XCTAssertThrowsError(try IngestReview.run(root: root + "/nope", log: { _ in }))
    }

    // MARK: - A2 hard checks

    /// Accept refuses, leaving folder and manifest untouched, and --force overrides.
    func assertHard(
        _ code: CheckCode, id: String, precision: String? = "exact", file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(try codes(id, precision: precision).filter(\.isHard), [code],
                       file: file, line: line)
        let dir = "\(root)/incoming/\(id)"
        let json = FileManager.default.contents(atPath: dir + "/submission.json")
        let manifest = FileManager.default.contents(atPath: manifestPath)
        XCTAssertThrowsError(try accept(id, precision: precision), file: file, line: line)
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/submission.json"), json,
                       file: file, line: line)
        XCTAssertEqual(FileManager.default.contents(atPath: manifestPath), manifest,
                       file: file, line: line)
        XCTAssertFalse(exists("\(root)/corpus/stationary/\(id)"), file: file, line: line)
        try accept(id, precision: precision, force: true)
        XCTAssertTrue(exists("\(root)/corpus/stationary/\(id)"), file: file, line: line)
        XCTAssertNoThrow(try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true),
                         file: file, line: line)
    }

    func testMaskSizeIsHard() throws {
        try submission("a", frames: 1, maskSize: (100, 50))
        try assertHard(.maskSize, id: "a")
    }

    func testAllSky16BitMaskIsHard() throws {
        let dir = try submission("a", frames: 1)
        // the LRT_00790 trap: a uniform 16-bit mask must read as all sky, not be stretched away
        try writeImage(dir + "/masks/horizon.png", width: 200, height: 100, bits: 16) { _, _ in 255 }
        var json = try readJSON(dir + "/submission.json")
        json["masks"] = [["file": "masks/horizon.png", "applies_to": "all",
                          "sha256": try CorpusLoader.sha256Hex(path: dir + "/masks/horizon.png")]]
        try writeJSON(json, dir + "/submission.json")
        let s = try Submission.load(directory: dir, id: "a")
        let report = try IngestChecks.run(
            s, precision: "exact", requirePrecision: true, corpusHashes: [:])
        XCTAssertTrue(report.findings.contains { $0.message.contains("all sky") })
        try assertHard(.uniformMask, id: "a")
    }

    func testAllGroundMaskIsHard() throws {
        try submission("a", frames: 1, maskValue: { _, _ in 0 })
        try assertHard(.uniformMask, id: "a")
    }

    func testUndecodableFileIsHard() throws {
        let dir = try submission("a")
        try Data("not an image".utf8).write(to: URL(fileURLWithPath: dir + "/frames/f1.png"))
        var json = try readJSON(dir + "/submission.json")
        var frames = try XCTUnwrap(json["frames"] as? [[String: Any]])
        frames[1]["sha256"] = try CorpusLoader.sha256Hex(path: dir + "/frames/f1.png")
        json["frames"] = frames
        try writeJSON(json, dir + "/submission.json")
        try assertHard(.unreadable, id: "a")
    }

    func testMissingFileIsHardAndLeftOutWhenForced() throws {
        let dir = try submission("a")
        try FileManager.default.removeItem(atPath: dir + "/frames/f1.png")
        try assertHard(.unreadable, id: "a")
        let manifest = try Ingest.loadManifest(manifestPath)
        XCTAssertEqual(manifest.samples[0].frames.map(\.file), ["frames/f0.png"])
    }

    func testShaMismatchIsHard() throws {
        let dir = try submission("a")
        try writeImage(dir + "/frames/f1.png", width: 200, height: 100) { x, _ in x % 200 }
        try assertHard(.sha256, id: "a")
    }

    func testMissingPrecisionIsHard() throws {
        try submission("a")
        try assertHard(.precisionMissing, id: "a", precision: nil)
        XCTAssertNil(try Ingest.loadManifest(manifestPath).samples[0].precision)
    }

    func testPrecisionFromTheSubmissionCounts() throws {
        try submission("a", precision: "approximate")
        XCTAssertEqual(try accept("a", precision: nil).precision, "approximate")
    }

    func testUnsafeAndInconsistentSubmissionsCannotBeForced() throws {
        let cases: [(String, (inout [String: Any]) -> Void)] = [
            ("escape", { $0["frames"] = [["file": "../escape/frames/f0.png"]] }),
            ("absolute", { $0["frames"] = [["file": "/etc/hosts"]] }),
            ("reducedmasked", {
                $0["frames"] = [["file": "frames-reduced/f0.png", "role": "masked"]]
            }),
            ("reducedmask", {
                $0["masks"] = [["file": "frames-reduced/horizon.png", "applies_to": "all"]]
            }),
            ("reviewextra", { $0["frames"] = [["file": "review/f0.png", "role": "extra"]] }),
            ("reducedescape", {
                $0["frames"] = [["file": "frames-reduced/../../f0.png", "role": "extra"]]
            }),
            ("reducedfolder", { $0["frames"] = [["file": "frames-reduced", "role": "extra"]] }),
            ("kind", { $0["sequence"] = ["kind": "../moving"] }),
            ("group", { $0["scene_group"] = "" }),
            ("noframes", { $0["frames"] = [Any]() }),
            ("nomasks", { $0["masks"] = [Any]() }),
            ("applies", { $0["masks"] = [["file": "masks/horizon.png", "applies_to": "zz.png"]] }),
            ("stems", { $0["frames"] = [["file": "frames/f0.png"], ["file": "frames/f0.jpg"]] }),
        ]
        for (id, change) in cases {
            let dir = try submission(id)
            var json = try readJSON(dir + "/submission.json")
            change(&json)
            try writeJSON(json, dir + "/submission.json")
            XCTAssertThrowsError(try accept(id, force: true), id)
            XCTAssertTrue(exists(dir), id)
        }
        let dir = try submission("link")
        try FileManager.default.removeItem(atPath: dir + "/frames/f0.png")
        try FileManager.default.createSymbolicLink(
            atPath: dir + "/frames/f0.png", withDestinationPath: manifestPath)
        XCTAssertThrowsError(try accept("link", force: true))
        XCTAssertTrue(try Ingest.loadManifest(manifestPath).samples.isEmpty)
    }

    // MARK: - Interaction records (schema 2)

    /// `submission` rewritten as schema 2 with a banded record of `f0` and a seeded one of `f1`, which
    /// are both masked frames of a moving sequence.
    @discardableResult
    func interactionSubmission(
        _ id: String, maskSize: (Int, Int) = (200, 100), source: String = "maintainer",
        firstOfF0: ((Int, Int) -> Int)? = nil
    ) throws -> String {
        let dir = try submission(id, group: id, kind: "moving", source: source)
        func entry(_ name: String, _ value: Int) throws -> [String: Any] {
            let rel = "interaction/\(name).png"
            // all one value is allowed: it is what happened, not truth
            try writeImage("\(dir)/\(rel)", width: maskSize.0, height: maskSize.1) { x, y in
                name == "f0-first" ? (firstOfF0?(x, y) ?? value) : value
            }
            return ["file": rel, "sha256": try CorpusLoader.sha256Hex(path: "\(dir)/\(rel)")]
        }
        var json = try readJSON(dir + "/submission.json")
        var frames = try XCTUnwrap(json["frames"] as? [[String: Any]])
        for i in frames.indices { frames[i]["role"] = "masked" }
        json["frames"] = frames
        json["schema"] = 2
        json["interaction"] = [
            ["frame": "f0.png", "method": "combined-band", "star_version": "0.12.7",
             "band": try entry("f0-band", 255), "first_mask": try entry("f0-first", 0)],
            ["frame": "f1.png", "method": "automatic", "star_version": "0.12.6",
             "band": NSNull(), "first_mask": try entry("f1-first", 255)],
        ]
        try writeJSON(json, dir + "/submission.json")
        return dir
    }

    func testAcceptRecordsTheInteractionAndTheLoaderReadsIt() throws {
        try interactionSubmission("a")
        XCTAssertEqual(try codes("a").filter(\.isHard), [])
        let sample = try accept("a")
        XCTAssertEqual(sample.interaction?.map(\.frame), ["f0.png", "f1.png"])
        XCTAssertEqual(sample.interaction?.map { $0.band?.file }, ["interaction/f0-band.png", nil])

        let loaded = try XCTUnwrap(
            CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true).first)
        XCTAssertEqual(loaded.interaction.map(\.method), ["combined-band", "automatic"])
        XCTAssertEqual(loaded.interaction.map(\.starVersion), ["0.12.7", "0.12.6"])
        let moved = root + "/corpus/moving/a/interaction/"
        XCTAssertEqual(loaded.interaction[0].bandPath, moved + "f0-band.png")
        XCTAssertNil(loaded.interaction[1].bandPath)
        XCTAssertEqual(loaded.interaction[1].firstMaskPath, moved + "f1-first.png")

        try writeImage(moved + "f1-first.png", width: 200, height: 100) { x, _ in x % 200 }
        XCTAssertThrowsError(
            try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true))
    }

    // MARK: - Precision and tags per mask

    /// A moving submission of two frames whose mask entries take `entries`' keys.
    @discardableResult
    func maskSubmission(
        _ id: String, _ entries: [[String: Any]], precision: String? = "approximate",
        source: String = "maintainer"
    ) throws -> String {
        let dir = try submission(id, group: id, kind: "moving", precision: precision,
                                 tags: ["trees"], source: source)
        var json = try readJSON(dir + "/submission.json")
        var masks = try XCTUnwrap(json["masks"] as? [[String: Any]])
        for (i, entry) in entries.enumerated() { masks[i].merge(entry) { _, new in new } }
        json["masks"] = masks
        try writeJSON(json, dir + "/submission.json")
        return dir
    }

    func testAMixedSubmissionKeepsEachMasksPrecisionAndTags() throws {
        try maskSubmission("a", [["precision": "exact", "tags": ["snow"]],
                                 ["precision": "approximate", "tags": ["moon", "trees"]]],
                           source: "user-upload")
        var lines: [String] = []
        let sample = try Ingest.accept(id: "a", root: root, manifestPath: manifestPath,
                                       precision: "exact", tags: ["extra"], log: { lines.append($0) })
        XCTAssertEqual(sample.precision, "approximate")
        XCTAssertTrue(lines.contains { $0.contains("some masks are approximate") }, "\(lines)")
        XCTAssertEqual(sample.masks.map(\.precision), ["exact", "approximate"])
        XCTAssertEqual(sample.masks.map(\.tags), [["snow"], ["moon", "trees"]])
        XCTAssertEqual(sample.tags, ["trees", "snow", "moon", "extra"])

        let loaded = try XCTUnwrap(
            CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true).first)
        XCTAssertEqual(loaded.precision, "approximate")
        XCTAssertEqual(loaded.masks.map(\.precision), ["exact", "approximate"])
        XCTAssertEqual(loaded.masks.map(\.tags), [["snow"], ["moon", "trees"]])
    }

    func testAMaskWithoutItsOwnPrecisionKeepsTheRequestedOne() throws {
        try maskSubmission("a", [["precision": "approximate"]], precision: nil)
        let sample = try accept("a", precision: "exact")
        XCTAssertEqual(sample.precision, "approximate")
        XCTAssertEqual(sample.masks.map(\.precision), ["approximate", "exact"])
        let stored = try readJSON(root + "/corpus/moving/a/submission.json")
        let masks = try XCTUnwrap(stored["masks"] as? [[String: Any]])
        XCTAssertEqual(masks.map { $0["precision"] as? String }, ["approximate", "exact"])
    }

    func testMasksThatAllCarryAPrecisionNeedNoOtherOne() throws {
        try maskSubmission("a", [["precision": "exact"], ["precision": "exact"]], precision: nil)
        XCTAssertEqual(try codes("a", precision: nil).filter(\.isHard), [])
        XCTAssertEqual(try accept("a", precision: nil).precision, "exact")
        try maskSubmission("b", [["precision": "exact"]], precision: nil)
        XCTAssertTrue(try codes("b", precision: nil).contains(.precisionMissing))
    }

    func testAUniformSubmissionWritesNoPerMaskKeys() throws {
        try maskSubmission("a", [])
        XCTAssertEqual(try accept("a", precision: "exact").masks.map(\.precision), [nil, nil])
        let text = try String(contentsOfFile: manifestPath, encoding: .utf8)
        let manifest = try readJSON(manifestPath)
        let samples = try XCTUnwrap(manifest["samples"] as? [[String: Any]])
        for mask in try XCTUnwrap(samples[0]["masks"] as? [[String: Any]]) {
            XCTAssertEqual(Set(mask.keys), ["file", "sha256", "applies_to"], text)
        }
    }

    func testDarkSkyUsesTheMasksOwnPrecision() throws {
        func dark(_ own: String, sample: String) throws -> Bool {
            let id = "\(own)-\(sample)"
            let dir = try maskSubmission(id, [["precision": own], ["precision": own]])
            for i in 0..<2 {
                try writeImage(dir + "/frames/f\(i).png", width: 200, height: 100) { _, y in
                    y < 57 ? 100 : 10
                }
            }
            return try codes(id, precision: sample).contains(.darkSky)
        }
        XCTAssertFalse(try dark("exact", sample: "approximate"))
        XCTAssertTrue(try dark("approximate", sample: "exact"))
    }

    func testBadPerMaskValuesCannotBeForced() throws {
        let cases: [(String, [String: Any])] = [
            ("unknown", ["precision": "roughly"]),
            ("number", ["precision": 1]),
            ("many", ["tags": (0..<31).map { "t\($0)" }]),
            ("empty", ["tags": [""]]),
            ("long", ["tags": [String(repeating: "a", count: 65)]]),
            ("nonstring", ["tags": [3]]),
            ("notalist", ["tags": "trees"]),
        ]
        for (id, entry) in cases {
            let dir = try maskSubmission(id, [entry])
            XCTAssertThrowsError(try accept(id, force: true), id) {
                XCTAssertTrue($0 is CorpusError, "\(id): \($0)")
            }
            XCTAssertTrue(exists(dir), id)
        }
        XCTAssertTrue(try Ingest.loadManifest(manifestPath).samples.isEmpty)
        try maskSubmission("edge", [["tags": (0..<30).map { _ in String(repeating: "a", count: 64) }]])
        XCTAssertNoThrow(try accept("edge"))
    }

    // MARK: - Per-frame decisions

    /// Writes a `--mask-details` file and returns its path.
    func details(_ frames: [[String: Any]]) throws -> String {
        let path = root + "/details-\(UUID().uuidString).json"
        try writeJSON(["frames": frames], path)
        return path
    }

    func detail(_ frame: String, _ precision: String, _ tags: [String]) -> [String: Any] {
        ["applies_to": frame, "precision": precision, "tags": tags]
    }

    func testMaskDetailsReplaceTheSubmittedValuesThroughTheRenaming() throws {
        try maskSubmission("a", [["precision": "approximate", "tags": ["snow"]],
                                 ["precision": "exact", "tags": ["moon"]]],
                           source: "user-upload")
        // out of order, and the labels' precision and tags give way to the file
        let file = try details([detail("f1.png", "exact", ["moon"]),
                                detail("f0.png", "exact", ["water"])])
        let sample = try Ingest.accept(id: "a", root: root, manifestPath: manifestPath,
                                       precision: "approximate", tags: ["extra"],
                                       maskDetails: file, log: { _ in })
        XCTAssertEqual(sample.masks.map(\.appliesTo), ["frame-0001.png", "frame-0002.png"])
        XCTAssertEqual(sample.precision, "exact")
        XCTAssertEqual(sample.masks.map(\.precision), ["exact", "exact"])
        XCTAssertEqual(sample.masks.map(\.tags), [["water"], ["moon"]])
        XCTAssertEqual(sample.tags, ["water", "moon"])

        let stored = try readJSON(root + "/corpus/moving/a/submission.json")
        XCTAssertEqual(stored["precision"] as? String, "exact")
        XCTAssertEqual(stored["tags"] as? [String], ["water", "moon"])
        let masks = try XCTUnwrap(stored["masks"] as? [[String: Any]])
        XCTAssertEqual(masks.map { $0["precision"] as? String }, ["exact", "exact"])
        XCTAssertEqual(masks.map { $0["tags"] as? [String] }, [["water"], ["moon"]])
        _ = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
    }

    func testOneApproximateFrameInTheMaskDetailsMakesTheSampleApproximate() throws {
        try maskSubmission("a", [], precision: "exact")
        let file = try details([detail("f0.png", "exact", []), detail("f1.png", "approximate", [])])
        let sample = try Ingest.accept(id: "a", root: root, manifestPath: manifestPath,
                                       maskDetails: file, log: { _ in })
        XCTAssertEqual(sample.precision, "approximate")
        XCTAssertEqual(sample.masks.map(\.precision), ["exact", "approximate"])
        XCTAssertEqual(sample.tags, [])
    }

    func testBadMaskDetailsAreRefusedAndNothingIsMoved() throws {
        let dir = try maskSubmission("a", [], source: "user-upload")
        let json = FileManager.default.contents(atPath: dir + "/submission.json")
        let f0 = detail("f0.png", "exact", []), f1 = detail("f1.png", "exact", [])
        let cases: [(String, [[String: Any]])] = [
            ("unknown", [f0, f1, detail("f9.png", "exact", [])]),
            ("missing", [f0]),
            ("twice", [f0, f1, f0]),
            ("precision", [f0, detail("f1.png", "roughly", [])]),
            ("tags", [f0, detail("f1.png", "exact", [""])]),
        ]
        for (name, frames) in cases {
            let file = try details(frames)
            XCTAssertThrowsError(try Ingest.accept(
                id: "a", root: root, manifestPath: manifestPath,
                maskDetails: file, force: true, log: { _ in }), name)
            XCTAssertTrue(exists(dir + "/frames/f0.png"), name)
            XCTAssertFalse(exists(dir + "/frames/frame-0001.png"), name)
            XCTAssertEqual(FileManager.default.contents(atPath: dir + "/submission.json"), json, name)
        }
        XCTAssertTrue(try Ingest.loadManifest(manifestPath).samples.isEmpty)
    }

    // MARK: - Neutral names for user uploads

    func testUserUploadNamesNeverReachTheManifest() throws {
        let group = "Smith-Backyard-Oslo"
        let dir = try submission("u1", group: group, kind: "moving", stem: "IMG_Smith",
                                 source: "user-upload")
        let sample = try accept("u1")
        XCTAssertEqual(sample.sceneGroup, Ingest.neutralGroup(group))
        XCTAssertTrue(sample.sceneGroup.hasPrefix("upload-"))

        let text = try XCTUnwrap(String(data: try XCTUnwrap(
            FileManager.default.contents(atPath: manifestPath)), encoding: .utf8))
        for word in ["Smith", "Backyard", "Oslo", "IMG_", "u1/frames/IMG"] {
            XCTAssertFalse(text.contains(word), word)
        }
        XCTAssertEqual(sample.frames.map(\.file), ["frames/frame-0001.png", "frames/frame-0002.png"])
        XCTAssertEqual(sample.masks.map(\.file), ["masks/frame-0001.png", "masks/frame-0002.png"])
        XCTAssertEqual(sample.masks.map(\.appliesTo), ["frame-0001.png", "frame-0002.png"])

        let moved = root + "/corpus/moving/u1/"
        for rel in sample.frames.map(\.file) + sample.masks.map(\.file) {
            XCTAssertTrue(exists(moved + rel), rel)
        }
        XCTAssertFalse(exists(moved + "frames/IMG_Smith0.png"))
        XCTAssertFalse(exists(dir))
        // the stored submission.json carries no user name either
        let stored = try XCTUnwrap(String(data: try XCTUnwrap(
            FileManager.default.contents(atPath: moved + "submission.json")), encoding: .utf8))
        XCTAssertFalse(stored.contains("Smith"))
        let loaded = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
        XCTAssertEqual(loaded.count, 1)
    }

    func testUserUploadInteractionRecordsAreRenamedAndResolve() throws {
        try interactionSubmission("a", source: "user-upload")
        let sample = try accept("a")
        XCTAssertEqual(sample.interaction?.map(\.frame), ["frame-0001.png", "frame-0002.png"])
        XCTAssertEqual(sample.interaction?.map { $0.band?.file },
                       ["interaction/frame-0001-band.png", nil])
        XCTAssertEqual(sample.interaction?.map(\.firstMask.file),
                       ["interaction/frame-0001-first.png", "interaction/frame-0002-first.png"])
        let loaded = try XCTUnwrap(
            CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true).first)
        XCTAssertEqual(loaded.interaction.map(\.method), ["combined-band", "automatic"])
    }

    func testOneSequenceKeepsOneNeutralGroupAndSplit() throws {
        try submission("a", group: "Smith-Backyard-Oslo", source: "user-upload")
        try submission("b", group: "Smith-Backyard-Oslo", stem: "other", source: "user-upload")
        try submission("c", group: "Jones-Garden", stem: "pic", source: "user-upload", sky: sky(1))
        let a = try accept("a"), b = try accept("b"), c = try accept("c")
        XCTAssertEqual(a.sceneGroup, b.sceneGroup)
        XCTAssertEqual(a.split, b.split)
        XCTAssertNotEqual(a.sceneGroup, c.sceneGroup)
        _ = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
    }

    func testARefusedUserUploadKeepsItsNamesInIncoming() throws {
        let dir = try submission("u", group: "Smith", stem: "IMG_Smith", source: "user-upload")
        let json = FileManager.default.contents(atPath: dir + "/submission.json")
        XCTAssertThrowsError(try accept("u", precision: nil))
        XCTAssertTrue(exists(dir + "/frames/IMG_Smith0.png"))
        XCTAssertTrue(exists(dir + "/masks/horizon.png"))
        XCTAssertFalse(exists(dir + "/frames/frame-0001.png"))
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/submission.json"), json)
    }

    func testOtherSourcesKeepTheirNames() throws {
        try submission("m", group: "Maintainer-Scene", stem: "IMG_", source: "maintainer")
        let sample = try accept("m")
        XCTAssertEqual(sample.sceneGroup, "Maintainer-Scene")
        XCTAssertEqual(sample.frames.map(\.file), ["frames/IMG_0.png", "frames/IMG_1.png"])
    }

    func testSubmissionsWithoutInteractionAreAccepted() throws {
        // schema 1 has none, whatever else it holds; schema 2 may say null
        try submission("one")
        let two = try submission("two", group: "h")
        var json = try readJSON(two + "/submission.json")
        json["schema"] = 2
        json["interaction"] = NSNull()
        try writeJSON(json, two + "/submission.json")
        for id in ["one", "two"] {
            XCTAssertNil(try accept(id).interaction, id)
        }
        let loaded = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
        XCTAssertEqual(loaded.map(\.interaction), [[], []])
    }

    func testMalformedInteractionCannotBeForced() throws {
        func first(_ json: inout [String: Any], _ change: (inout [String: Any]) -> Void) {
            var list = json["interaction"] as! [[String: Any]]
            change(&list[0])
            json["interaction"] = list
        }
        let cases: [(String, (inout [String: Any]) -> Void)] = [
            ("schema3", { $0["schema"] = 3 }),
            ("absent", { $0["interaction"] = nil }),
            ("object", { $0["interaction"] = ["frame": "f0.png"] }),
            ("empty", { $0["interaction"] = [Any]() }),
            ("noframe", { j in first(&j) { $0["frame"] = nil } }),
            ("unknownframe", { j in first(&j) { $0["frame"] = "zz.png" } }),
            ("twice", { j in first(&j) { $0["frame"] = "f1.png" } }),
            ("notmasked", {
                var frames = $0["frames"] as! [[String: Any]]
                frames[0]["role"] = "extra"
                $0["frames"] = frames
            }),
            ("method", { j in first(&j) { $0["method"] = "guess" } }),
            ("noversion", { j in first(&j) { $0["star_version"] = nil } }),
            ("noband", { j in first(&j) { $0["band"] = nil } }),
            ("nullband", { j in first(&j) { $0["band"] = NSNull() } }),
            ("strayband", { j in first(&j) { $0["method"] = "automatic" } }),
            ("nofirst", { j in first(&j) { $0["first_mask"] = nil } }),
            ("nosha", { j in first(&j) { $0["first_mask"] = ["file": "interaction/f0-first.png"] } }),
            ("escape", { j in
                first(&j) { $0["first_mask"] = ["file": "interaction/../../x", "sha256": "0"] }
            }),
            ("folder", { j in
                first(&j) { $0["first_mask"] = ["file": "masks/f0.png", "sha256": "0"] }
            }),
        ]
        for (id, change) in cases {
            let dir = try interactionSubmission(id)
            var json = try readJSON(dir + "/submission.json")
            change(&json)
            try writeJSON(json, dir + "/submission.json")
            XCTAssertThrowsError(try accept(id, force: true), id)
            XCTAssertTrue(exists(dir), id)
        }
        XCTAssertTrue(try Ingest.loadManifest(manifestPath).samples.isEmpty)
    }

    func testAWrongSizedInteractionMaskIsHard() throws {
        try interactionSubmission("a", maskSize: (100, 50))
        XCTAssertEqual(Set(try codes("a").filter(\.isHard)), [.maskSize])
        XCTAssertThrowsError(try accept("a"))
    }

    func testAMissingOrChangedInteractionFileIsHardAndTheRecordLeftOutWhenForced() throws {
        let dir = try interactionSubmission("a")
        try FileManager.default.removeItem(atPath: dir + "/interaction/f0-band.png")
        try writeImage(dir + "/interaction/f1-first.png", width: 200, height: 100) { x, _ in x % 200 }
        XCTAssertEqual(try codes("a").filter(\.isHard), [.unreadable, .sha256])
        XCTAssertThrowsError(try accept("a"))
        XCTAssertEqual(try accept("a", force: true).interaction?.map(\.frame), ["f1.png"])
    }

    // MARK: - A3 notches, and the other soft checks

    func testNotchDetectorFlagsRectangularNotches() {
        var line = [Int](repeating: 600, count: 2000)
        for x in 500..<540 { line[x] = 660 }  // into the ground
        for x in 1200..<1260 { line[x] = 500 }  // into the sky
        XCTAssertEqual(IngestImage.notches(line: line, height: 1000), [500..<540, 1200..<1260])
    }

    func testNotchInAMaskFileIsSoft() throws {
        try submission("a", width: 1000, height: 500, frames: 1) { x, y in
            y < ((300..<320).contains(x) ? 360 : 300) ? 255 : 0
        }
        let found = try codes("a")
        XCTAssertTrue(found.contains(.notch), "\(found)")
        XCTAssertNoThrow(try accept("a"))
    }

    func testNotchDetectorIgnoresSmoothAndJaggedHorizons() {
        let smooth = (0..<2000).map { 600 + Int(80 * sin(Double($0) / 150)) }
        XCTAssertEqual(IngestImage.notches(line: smooth, height: 1000), [])
        // trees: tall pointed crowns with steep but sloping sides, plus pixel noise
        let treeline = (0..<2000).map { x -> Int in
            let phase = x % 40
            return 600 - 12 * (phase < 20 ? phase : 40 - phase) + (x * 13) % 9
        }
        XCTAssertEqual(IngestImage.notches(line: treeline, height: 1000), [])
        // one cliff is a step, not a notch; a wide block is a building
        let step = (0..<2000).map { $0 < 900 ? 600 : 500 }
        XCTAssertEqual(IngestImage.notches(line: step, height: 1000), [])
        let block = (0..<2000).map { (600..<1000).contains($0) ? 400 : 600 }
        XCTAssertEqual(IngestImage.notches(line: block, height: 1000), [])
    }

    func testDarkGroundMarkedAsSkyIsFlaggedOnlyWhenNotExact() throws {
        // the mask edge sits at row 60; make the frame's ground start at row 57
        let dir = try submission("a", frames: 1)
        try writeImage(dir + "/frames/f0.png", width: 200, height: 100) { _, y in y < 57 ? 100 : 10 }
        XCTAssertTrue(try codes("a", precision: "approximate").contains(.darkSky))
        XCTAssertFalse(try codes("a", precision: "exact").contains(.darkSky))
        try submission("clean", frames: 1)
        XCTAssertFalse(try codes("clean", precision: "approximate").contains(.darkSky))
    }

    func testNearDuplicateOfACorpusSampleIsShown() throws {
        try submission("a")
        try submission("b", group: "h")
        try accept("a")
        XCTAssertTrue(exists(root + "/corpus/stationary/a/hashes.json"))
        func duplicates() throws -> [String] {
            try IngestReview.run(root: root, log: { _ in })[0].findings
                .filter { $0.contains("nearDuplicate") && $0.contains("corpus sample a") }
        }
        XCTAssertEqual(try duplicates().count, 1)
        // computed from the frames when absent, and not written into corpus/
        try FileManager.default.removeItem(atPath: root + "/corpus/stationary/a/hashes.json")
        XCTAssertEqual(try duplicates().count, 1)
        XCTAssertFalse(exists(root + "/corpus/stationary/a/hashes.json"))
    }


    // MARK: - Same footage again

    /// A night sky: smooth structure at a low level, plus a little deterministic noise.
    func nightSky(_ x: Int, _ y: Int, mirrored: Bool = false) -> Double {
        let u = Double(mirrored ? 799 - x : x), v = Double(y)
        let noise = Double((x * 31 + y * 17) % 23) - 11
        return 2000 + 700 * sin(u / 60 + v / 90) + 400 * sin(u / 23) * cos(v / 41) + 3 * noise
    }

    /// The 8-bit export of `nightSky`: another range and a tone curve.
    func eightBitExport(_ x: Int, _ y: Int, mirrored: Bool = false) -> Int {
        let t = max(0, min(1, (nightSky(x, y, mirrored: mirrored) - 700) / 3400))
        return Int((255 * pow(t, 0.55)).rounded())
    }

    func hash(_ path: String) throws -> PerceptualHash {
        let image = try XCTUnwrap(IngestImage.load(path))
        return try XCTUnwrap(IngestImage.perceptualHash(image))
    }

    func testASixteenBitFrameAndAnEightBitCopyWithAnotherToneCurveMatch() throws {
        let dir = root + "/hash"
        try writeRaw(dir + "/a16.tiff", width: 800, height: 400, bits: 16) { x, y in
            Int(self.nightSky(x, y))
        }
        try writeRaw(dir + "/a8.png", width: 800, height: 400, bits: 8) { x, y in
            self.eightBitExport(x, y)
        }
        let sixteen = try hash(dir + "/a16.tiff"), eight = try hash(dir + "/a8.png")
        XCTAssertTrue(sixteen.matches(eight), "distance \(sixteen.distance(to: eight))")
        XCTAssertEqual(PerceptualHash(hex: sixteen.hex), sixteen)
    }

    func testDifferentNightFramesDoNotMatch() throws {
        let dir = root + "/hash"
        try writeRaw(dir + "/a16.tiff", width: 800, height: 400, bits: 16) { x, y in
            Int(self.nightSky(x, y))
        }
        try writeRaw(dir + "/other8.png", width: 800, height: 400, bits: 8) { x, y in
            self.eightBitExport(x, y, mirrored: true)
        }
        let a = try hash(dir + "/a16.tiff"), other = try hash(dir + "/other8.png")
        XCTAssertFalse(a.matches(other), "distance \(a.distance(to: other))")
    }

    func testAcceptingTheSameFootageAgainTakesTheCorpusSamplesGroupAndSplit() throws {
        try submission("x", group: "first", sky: sky(0))
        try submission("y", group: "second", sky: sky(1))
        try submission("again", group: "elsewhere", sky: sky(1))
        XCTAssertEqual(try accept("x").split, "dev")
        let y = try accept("y")
        XCTAssertEqual(y.split, "holdout")

        let again = try accept("again")
        XCTAssertEqual(again.sceneGroup, "second")
        XCTAssertEqual(again.split, "holdout")
        let entry = try XCTUnwrap(Ingest.loadManifest(manifestPath).samples.first { $0.id == "again" })
        XCTAssertEqual(entry.sceneGroup, "second")
        let json = try readJSON(root + "/corpus/stationary/again/submission.json")
        XCTAssertEqual(json["scene_group"] as? String, "second")
        _ = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
    }

    func testSeparateGroupKeepsTheSubmissionsOwnGroup() throws {
        try submission("y", group: "second", sky: sky(1))
        try submission("again", group: "elsewhere", sky: sky(1))
        try accept("y")
        let again = try accept("again", separateGroup: true)
        XCTAssertEqual(again.sceneGroup, "elsewhere")
        let json = try readJSON(root + "/corpus/stationary/again/submission.json")
        XCTAssertEqual(json["scene_group"] as? String, "elsewhere")
    }

    func testAUserUploadOfTheSameFootageLeavesItsNeutralGroupForTheSamplesOne() throws {
        try submission("y", group: "second", sky: sky(2))
        try submission("up", group: "Smith-Backyard", source: "user-upload", sky: sky(2))
        try accept("y")
        XCTAssertEqual(try accept("up").sceneGroup, "second")
    }

    func testReviewRecordsWhichSampleAFrameDuplicates() throws {
        try submission("y", group: "second", sky: sky(1))
        try submission("again", group: "elsewhere", sky: sky(1))
        try accept("y")
        _ = try IngestReview.run(root: root, log: { _ in })
        let found = try readJSON(root + "/incoming/again/review/findings.json")
        XCTAssertEqual(found["duplicate_of"] as? [String: Int], ["y": 2])
        XCTAssertTrue((found["findings"] as? [String])?.contains {
            $0.contains("nearDuplicate") && $0.contains("corpus sample y")
        } == true)
    }

    func testStoredHashesOfAnotherFormatAreIgnoredAndTheFramesDecoded() throws {
        try submission("y", group: "second", sky: sky(1))
        try accept("y")
        let stored = root + "/corpus/stationary/y/hashes.json"
        let current = try readJSON(stored)
        XCTAssertEqual(current["version"] as? Int, CorpusHashes.version)
        XCTAssertEqual(CorpusHashes.load(root: root)["y"]?.count, 2)

        // the old flat format, made to look like no frame at all
        let flat = (current["hashes"] as! [String: String]).mapValues { _ in "0000000000000000" }
        try writeJSON(flat, stored)
        XCTAssertNil(CorpusHashes.stored(at: stored))
        let reloaded = CorpusHashes.load(root: root)["y"] ?? []
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertTrue(reloaded.allSatisfy { $0.words.contains { $0 != 0 } })

        // another version
        try writeJSON(["version": CorpusHashes.version + 1, "hashes": current["hashes"]!], stored)
        XCTAssertNil(CorpusHashes.stored(at: stored))
        XCTAssertEqual(CorpusHashes.load(root: root)["y"]?.count, 2)
    }

    // MARK: - A4 reduced copies

    func testReducedCopiesKeepTheBitDepth() throws {
        try submission("j", ext: "jpg", bits: 8, frames: 1)
        try submission("jpeg8", group: "a", width: 4000, height: 120, ext: "jpg", bits: 8)
        try submission("tiff16", group: "b", width: 120, height: 4000, ext: "tiff", bits: 16)
        for (id, ext, bits, width, height) in [
            ("jpeg8", "png", 8, 3200, 96), ("tiff16", "tiff", 16, 96, 3200),
        ] {
            // clients send no copies of the frames in frames/: accepting makes them
            XCTAssertFalse(exists("\(root)/incoming/\(id)/frames-reduced"), id)
            let sample = try accept(id)
            XCTAssertEqual(sample.bitDepth, bits)
            XCTAssertEqual(sample.reducedFrames?.map(\.file),
                           ["frames-reduced/f0.\(ext)", "frames-reduced/f1.\(ext)"])
            let copy = try XCTUnwrap(PixelatedImage(
                filename: "\(root)/corpus/stationary/\(id)/frames-reduced/f0.\(ext)"))
            XCTAssertEqual(copy.bitsPerComponent, bits, id)
            XCTAssertEqual(copy.width, width, id)
            XCTAssertEqual(copy.height, height, id)
        }
        XCTAssertNil(try accept("j").reducedFrames)
        XCTAssertFalse(exists(root + "/corpus/stationary/j/frames-reduced"))

        let loaded = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
        let jpeg = try XCTUnwrap(loaded.first { $0.id == "jpeg8" })
        XCTAssertEqual(jpeg.frames.map { ($0.reducedPath! as NSString).lastPathComponent },
                       ["f0.png", "f1.png"])
        XCTAssertNil(loaded.first { $0.id == "j" }?.frames[0].reducedPath)
    }

    /// A submission whose second frame, an extra, was sent only reduced.
    func reducedOnlySubmission(_ id: String, extraSize: (Int, Int)) throws -> String {
        let dir = try submission(id, width: 4000, height: 120)
        try FileManager.default.removeItem(atPath: dir + "/frames/f1.png")
        let file = "frames-reduced/f1.png"
        try writeImage("\(dir)/\(file)", width: extraSize.0, height: extraSize.1) { x, y in
            y < extraSize.1 * 6 / 10 ? 100 + x % 40 : 10
        }
        var json = try readJSON(dir + "/submission.json")
        var frames = try XCTUnwrap(json["frames"] as? [[String: Any]])
        frames[0]["role"] = "masked"
        frames[1]["file"] = file
        frames[1]["sha256"] = try CorpusLoader.sha256Hex(path: "\(dir)/\(file)")
        json["frames"] = frames
        try writeJSON(json, dir + "/submission.json")
        return dir
    }

    func testAReducedOnlyExtraIsKeptAndListed() throws {
        let dir = try reducedOnlySubmission("r", extraSize: (3200, 96))
        // anything unlisted there is replaced
        try writeImage(dir + "/frames-reduced/stray.png", width: 8, height: 8) { _, _ in 0 }
        try writeImage(dir + "/frames-reduced/old/f0.png", width: 8, height: 8) { _, _ in 0 }
        let extra = FileManager.default.contents(atPath: dir + "/frames-reduced/f1.png")
        XCTAssertEqual(try codes("r").filter(\.isHard), [])

        let sample = try accept("r")

        let accepted = root + "/corpus/stationary/r/frames-reduced"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: accepted).sorted(),
                       ["f0.png", "f1.png"])
        XCTAssertEqual(FileManager.default.contents(atPath: accepted + "/f1.png"), extra)
        XCTAssertEqual(sample.frames.map(\.file), ["frames/f0.png", "frames-reduced/f1.png"])
        XCTAssertEqual(sample.reducedFrames?.map(\.file),
                       ["frames-reduced/f0.png", "frames-reduced/f1.png"])
        let loaded = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
        XCTAssertEqual(loaded[0].frames[1].reducedPath, loaded[0].frames[1].path)
    }

    func testAWrongSizedReducedExtraIsHard() throws {
        _ = try reducedOnlySubmission("r", extraSize: (3000, 90))
        try assertHard(.maskSize, id: "r")
    }

    func testALinkedReducedFolderCannotBeForced() throws {
        let dir = try reducedOnlySubmission("r", extraSize: (3200, 96))
        try FileManager.default.moveItem(atPath: dir + "/frames-reduced", toPath: dir + "/other")
        try FileManager.default.createSymbolicLink(
            atPath: dir + "/frames-reduced", withDestinationPath: dir + "/other")
        XCTAssertThrowsError(try accept("r", force: true))
        XCTAssertTrue(exists(dir + "/other/f1.png"))
    }

    // MARK: - A5 accept

    func testAcceptMovesUpdatesAndRecords() throws {
        let dir = try submission("a", group: "shoot1", kind: "moving", tags: ["trees"])
        try IngestReview.run(root: root, log: { _ in })
        try accept("a", precision: "approximate", tags: ["moon", "trees"])

        let moved = root + "/corpus/moving/a"
        XCTAssertFalse(exists(dir))
        XCTAssertFalse(exists(moved + "/review"))
        let json = try readJSON(moved + "/submission.json")
        XCTAssertEqual(json["precision"] as? String, "approximate")
        XCTAssertEqual(json["tags"] as? [String], ["trees", "moon"])
        XCTAssertEqual(json["licence"] as? String, "kept as is")

        let sample = try XCTUnwrap(Ingest.loadManifest(manifestPath).samples.first)
        XCTAssertEqual(sample.id, "a")
        XCTAssertEqual(sample.path, "corpus/moving/a")
        XCTAssertEqual(sample.split, "dev")
        XCTAssertEqual(sample.sceneGroup, "shoot1")
        XCTAssertEqual(sample.tags, ["trees", "moon"])
        XCTAssertEqual(sample.frames.map(\.index), [0, 10])
        XCTAssertEqual(sample.masks.map(\.appliesTo), ["f0.png", "f1.png"])

        try submission("b", group: "shoot2", sky: sky(1))
        try submission("c", group: "shoot1", sky: sky(2))
        XCTAssertEqual(try accept("b").split, "holdout")
        XCTAssertEqual(try accept("c").split, "dev")
        let loaded = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
        XCTAssertEqual(loaded.map(\.id), ["a", "b", "c"])
    }

    func testAcceptRefusesAnExistingIdAndDestination() throws {
        try submission("a")
        try accept("a")
        try submission("a")
        XCTAssertThrowsError(try accept("a", force: true))
        try submission("b")
        try FileManager.default.createDirectory(
            atPath: root + "/corpus/stationary/b", withIntermediateDirectories: true)
        XCTAssertThrowsError(try accept("b", force: true))
        XCTAssertTrue(exists(root + "/incoming/b"))
    }

    func testFailedManifestWriteMovesTheSubmissionBack() throws {
        let dir = try submission("a")
        let locked = root + "/locked"
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: true)
        let manifest = locked + "/manifest.json"
        try Ingest.writeManifest(CorpusManifest(schema: 1, samples: []), to: manifest)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked)
        }
        let json = FileManager.default.contents(atPath: dir + "/submission.json")
        XCTAssertThrowsError(try Ingest.accept(
            id: "a", root: root, manifestPath: manifest, precision: "exact", log: { _ in }))
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/submission.json"), json)
        XCTAssertFalse(exists(root + "/corpus/stationary/a"))
    }

    func testSplitRule() {
        var existing: [String: String] = [:]
        var order: [String] = []
        for i in 0..<20 {
            let split = SplitAssignment.assign(newGroups: ["g\(i)"], existing: existing)["g\(i)"]!
            existing["g\(i)"] = split
            order.append(split)
            let holdout = existing.values.filter { $0 == "holdout" }.count
            if i >= 4 { XCTAssertLessThanOrEqual(holdout * 5, existing.count, "after \(i + 1)") }
        }
        XCTAssertEqual(Array(order.prefix(2)), ["dev", "holdout"])
        // holdout resumes at the tenth group, the first that keeps it at 20%
        XCTAssertEqual(order.enumerated().filter { $0.element == "holdout" }.map(\.offset), [1, 9, 14, 19])
        XCTAssertEqual(SplitAssignment.assign(newGroups: ["g1"], existing: existing), ["g1": "holdout"])
        let batch = ["x", "y", "z"]
        XCTAssertEqual(SplitAssignment.assign(newGroups: batch, existing: [:]),
                       SplitAssignment.assign(newGroups: batch.reversed(), existing: [:]))
    }

    // MARK: - A6 reject

    func testRejectDeletesAndLogs() throws {
        let a = try submission("a")
        let b = try submission("b")
        try Ingest.reject(id: "a", root: root, reason: "notched\nmask")
        try Ingest.reject(id: "b", root: root)
        XCTAssertFalse(exists(a))
        XCTAssertFalse(exists(b))
        let lines = try String(contentsOfFile: root + "/incoming/rejected.log", encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].dropFirst(), ["a", "notched mask"])
        XCTAssertEqual(lines[1].dropFirst(), ["b", ""])
    }

    func testRejectRefusesAnIdOutsideIncoming() throws {
        try submission("a")
        try FileManager.default.createDirectory(
            atPath: root + "/corpus", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: root + "/incoming/link", withDestinationPath: root + "/corpus")
        for id in ["..", ".", "", "../corpus", "a/frames", ".hidden", "link", "missing"] {
            XCTAssertThrowsError(try Ingest.reject(id: id, root: root), id)
        }
        XCTAssertTrue(exists(root + "/corpus"))
        XCTAssertTrue(exists(root + "/incoming/a/frames"))
        XCTAssertFalse(exists(root + "/incoming/rejected.log"))
    }

    func testRejectKeepsTheFolderWhenTheLogCannotBeWritten() throws {
        let dir = try submission("a")
        try FileManager.default.createDirectory(
            atPath: root + "/incoming/rejected.log", withIntermediateDirectories: true)
        XCTAssertThrowsError(try Ingest.reject(id: "a", root: root))
        XCTAssertTrue(exists(dir + "/submission.json"))
    }

    // MARK: - revise-mask

    /// A reviewed submission, and an image with the horizon at row 40 instead of 60.
    func reviewed(
        _ id: String, source: String = "maintainer", stem: String = "f"
    ) throws -> (dir: String, image: String) {
        let dir = try submission(id, stem: stem, source: source)
        var json = try readJSON(dir + "/submission.json")
        var masks = try XCTUnwrap(json["masks"] as? [[String: Any]])
        masks[0]["painted_by"] = "kept"
        json["masks"] = masks
        try writeJSON(json, dir + "/submission.json")
        try IngestReview.run(root: root, only: id, log: { _ in })
        let image = root + "/new-\(id).png"
        // values either side of half range, which a revision turns into 0 and 255
        try writeImage(image, width: 200, height: 100) { _, y in y < 40 ? 128 : 127 }
        return (dir, image)
    }

    func revise(
        _ id: String, from image: String? = nil, mask: String = "masks/horizon.png",
        replace: ((String, String) throws -> Void)? = nil
    ) throws {
        try IngestRevise.run(
            id: id, root: root, mask: mask, source: image.map { .image($0) } ?? .submitted,
            replace: replace ?? { try IngestRevise.rename($0, over: $1) }, log: { _ in })
    }

    /// Every file under `directory` with its bytes.
    func snapshot(_ directory: String) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for rel in try FileManager.default.subpathsOfDirectory(atPath: directory) {
            out[rel] = FileManager.default.contents(atPath: directory + "/" + rel) ?? Data()
        }
        return out
    }

    func maskEntry(_ dir: String) throws -> [String: Any] {
        let json = try readJSON(dir + "/submission.json")
        return try XCTUnwrap((json["masks"] as? [[String: Any]])?.first)
    }

    // A1
    func testRevisingAMaskPassesTheChecksAndKeepsTheSubmittedOne() throws {
        let (dir, image) = try reviewed("a")
        let submitted = FileManager.default.contents(atPath: dir + "/masks/horizon.png")
        var expected = try readJSON(dir + "/submission.json")

        try revise("a", from: image)

        XCTAssertEqual(try codes("a").filter(\.isHard), [])
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/masks-submitted/horizon.png"),
                       submitted)
        let mask = try XCTUnwrap(IngestImage.load(dir + "/masks/horizon.png"))
        XCTAssertEqual(mask.componentsPerPixel, 1)
        XCTAssertEqual(mask.bitsPerComponent, 8)
        XCTAssertEqual(IngestImage.level(mask, x: 5, y: 39), 255)
        XCTAssertEqual(IngestImage.level(mask, x: 5, y: 40), 0)
        // only the sha changed
        var masks = try XCTUnwrap(expected["masks"] as? [[String: Any]])
        masks[0]["sha256"] = try CorpusLoader.sha256Hex(path: dir + "/masks/horizon.png")
        expected["masks"] = masks
        XCTAssertEqual(try readJSON(dir + "/submission.json") as NSDictionary, expected as NSDictionary)
        XCTAssertTrue(exists(dir + "/review/findings.json"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir + "/masks"), ["horizon.png"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir)
            .contains { $0.hasPrefix(".revise") })
        try accept("a")
        _ = try CorpusLoader.load(root: root, manifestPath: manifestPath, verify: true)
    }

    // A2
    func testASecondRevisionKeepsTheFirstCopyAndRevertRestoresIt() throws {
        let (dir, image) = try reviewed("a")
        let submitted = FileManager.default.contents(atPath: dir + "/masks/horizon.png")
        let sha = try XCTUnwrap(maskEntry(dir)["sha256"] as? String)
        try revise("a", from: image)
        let second = root + "/second.png"
        try writeImage(second, width: 200, height: 100) { _, y in y < 50 ? 255 : 0 }
        try revise("a", from: second)
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/masks-submitted/horizon.png"),
                       submitted)
        XCTAssertNotEqual(try maskEntry(dir)["sha256"] as? String, sha)

        try revise("a")

        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/masks/horizon.png"), submitted)
        XCTAssertEqual(try maskEntry(dir)["sha256"] as? String, sha)
        XCTAssertEqual(try codes("a").filter(\.isHard), [])
    }

    // A3
    func testRefusedRevisionsChangeNothing() throws {
        let (dir, image) = try reviewed("a")
        let small = root + "/small.png", sky = root + "/sky.png", ground = root + "/ground.png"
        try writeImage(small, width: 100, height: 50) { _, y in y < 20 ? 255 : 0 }
        try writeImage(sky, width: 200, height: 100) { _, _ in 200 }
        try writeImage(ground, width: 200, height: 100) { _, _ in 20 }
        let text = root + "/text.png"
        try Data("not an image".utf8).write(to: URL(fileURLWithPath: text))
        let before = try snapshot(root)

        for bad in [small, sky, ground, text, root + "/absent.png"] {
            XCTAssertThrowsError(try revise("a", from: bad), bad)
        }
        for mask in ["masks/other.png", "frames/f0.png", "horizon.png", "masks/../masks/horizon.png"] {
            XCTAssertThrowsError(try revise("a", from: image, mask: mask), mask)
        }
        for id in ["..", "", ".hidden", "../a", "missing"] {
            XCTAssertThrowsError(try revise(id, from: image), id)
        }
        XCTAssertThrowsError(try revise("a"), "nothing to revert")
        XCTAssertEqual(try snapshot(root), before)

        try FileManager.default.removeItem(atPath: dir + "/review/findings.json")
        let unreviewed = try snapshot(root)
        XCTAssertThrowsError(try revise("a", from: image))
        XCTAssertEqual(try snapshot(root), unreviewed)
    }

    // A4
    func testAFailedJSONWriteLeavesTheOldMaskAndJSON() throws {
        let (_, image) = try reviewed("a")
        func failing(_ from: String, _ to: String) throws {
            if to.hasSuffix("submission.json") { throw CorpusError("disk full") }
            try IngestRevise.rename(from, over: to)
        }
        let before = try snapshot(root)
        XCTAssertThrowsError(try revise("a", from: image, replace: failing))
        XCTAssertEqual(try snapshot(root), before)

        // with a submitted copy already there, that copy stays
        try revise("a", from: image)
        let revised = try snapshot(root)
        XCTAssertThrowsError(try revise("a", replace: failing))
        XCTAssertEqual(try snapshot(root), revised)
    }

    // A5
    func testAcceptingARevisedUserUploadRenamesTheSubmittedCopy() throws {
        let (dir, image) = try reviewed("u", source: "user-upload", stem: "IMG_Smith")
        // the user's own mask name
        try FileManager.default.moveItem(
            atPath: dir + "/masks/horizon.png", toPath: dir + "/masks/Smith.png")
        var json = try readJSON(dir + "/submission.json")
        var masks = try XCTUnwrap(json["masks"] as? [[String: Any]])
        masks[0]["file"] = "masks/Smith.png"
        json["masks"] = masks
        try writeJSON(json, dir + "/submission.json")
        let submitted = FileManager.default.contents(atPath: dir + "/masks/Smith.png")
        try revise("u", from: image, mask: "masks/Smith.png")

        XCTAssertThrowsError(try accept("u", precision: nil))
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/masks-submitted/Smith.png"),
                       submitted)
        XCTAssertFalse(exists(dir + "/masks-submitted/mask-0001.png"))

        let sample = try accept("u")
        XCTAssertEqual(sample.masks.map(\.file), ["masks/mask-0001.png"])
        let moved = root + "/corpus/stationary/u/masks-submitted"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved), ["mask-0001.png"])
        XCTAssertEqual(FileManager.default.contents(atPath: moved + "/mask-0001.png"), submitted)
    }
}
