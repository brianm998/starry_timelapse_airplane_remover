import XCTest
import CryptoKit
@testable import horizon_test_bench

final class CorpusTests: XCTestCase {
    var tmp: String = ""

    override func setUpWithError() throws {
        tmp = NSTemporaryDirectory() + "htb-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: tmp) }

    // Tiny stand-in for a PNG: the loader never decodes.
    func write(_ rel: String, _ bytes: [UInt8]) throws -> String {
        let p = (tmp as NSString).appendingPathComponent(rel)
        try FileManager.default.createDirectory(
            atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(bytes).write(to: URL(fileURLWithPath: p))
        return SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    func sample(_ id: String, group: String, split: String, kind: String = "stationary",
                precision: String? = "exact", tags: [String] = [], frames: Int = 3) throws
        -> CorpusManifestSample
    {
        let dir = "corpus/\(kind)/\(id)"
        var fs: [CorpusManifestFrame] = []
        var reduced: [CorpusManifestFile] = []
        for i in 0..<frames {
            let sha = try write("\(dir)/frames/f\(i).png", [1, 2, UInt8(i), 9])
            fs.append(.init(file: "frames/f\(i).png", sha256: sha, index: i, role: "extra"))
            let rs = try write("\(dir)/frames-reduced/f\(i).png", [3, UInt8(i)])
            reduced.append(.init(file: "frames-reduced/f\(i).png", sha256: rs))
        }
        let m = try write("\(dir)/masks/mask.png", [255, 0])
        return CorpusManifestSample(
            id: id, kind: kind, path: dir, sceneGroup: group, split: split, precision: precision,
            tags: tags, format: "png", bitDepth: 8, frames: fs, reducedFrames: reduced,
            masks: [.init(file: "masks/mask.png", sha256: m, appliesTo: "all")])
    }

    func manifest(_ samples: [CorpusManifestSample]) throws -> String {
        let p = (tmp as NSString).appendingPathComponent("manifest.json")
        try JSONEncoder().encode(CorpusManifest(schema: 1, samples: samples))
            .write(to: URL(fileURLWithPath: p))
        return p
    }

    // A1
    func testEmptyManifestPrintsZeroCounts() throws {
        let m = try manifest([])
        let s = try CorpusLoader.load(root: tmp, manifestPath: m)
        XCTAssertTrue(s.isEmpty)
        XCTAssertTrue(CorpusLoader.summary(s).hasPrefix("Corpus: 0 samples, 0 scene groups, 0 frames"))
    }

    // `ingest accept` fills it, so it is checked for consistency, not for being empty.
    func testCommittedManifestIsConsistent() throws {
        let data = try XCTUnwrap(FileManager.default.contents(atPath: CorpusLoader.defaultManifestPath))
        let m = try JSONDecoder().decode(CorpusManifest.self, from: data)
        XCTAssertEqual(m.schema, 1)
        XCTAssertEqual(Set(m.samples.map(\.id)).count, m.samples.count, "duplicate id")
        for s in m.samples {
            XCTAssertTrue(CorpusLoader.splits.contains(s.split), s.id)
            XCTAssertTrue(CorpusLoader.kinds.contains(s.kind), s.id)
        }
        for (group, samples) in Dictionary(grouping: m.samples, by: \.sceneGroup) {
            XCTAssertEqual(Set(samples.map(\.split)).count, 1, "scene group \(group) is in two splits")
        }
    }

    func testCommittedManifestReencodesToTheSameBytes() throws {
        let original = try XCTUnwrap(
            FileManager.default.contents(atPath: CorpusLoader.defaultManifestPath))
        let copy = tmp + "/rewritten.json"
        try Ingest.writeManifest(
            try Ingest.loadManifest(CorpusLoader.defaultManifestPath), to: copy)
        let rewritten = try XCTUnwrap(FileManager.default.contents(atPath: copy))
        // One empty `tags` array in the committed file is indented by hand, so the blank space
        // inside empty arrays is not compared. Every other byte is.
        func collapsingEmptyArrays(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: #"\[\s*\]"#, with: "[]", options: .regularExpression)
        }
        XCTAssertEqual(collapsingEmptyArrays(rewritten), collapsingEmptyArrays(original))
    }

    func testFixtureCounts() throws {
        let m = try manifest([
            sample("a", group: "g1", split: "dev", tags: ["trees", "moon"]),
            sample("b", group: "g1", split: "dev", kind: "moving", precision: "approximate", tags: ["trees"]),
            sample("c", group: "g2", split: "holdout", precision: nil),
        ])
        let s = try CorpusLoader.load(root: tmp, manifestPath: m)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s[0].frames.count, 3)
        XCTAssertNotNil(s[0].frames[0].reducedPath)
        let text = CorpusLoader.summary(s)
        XCTAssertTrue(text.contains("Corpus: 3 samples, 2 scene groups, 9 frames"), text)
        XCTAssertTrue(text.contains("    stationary: 2"), text)
        XCTAssertTrue(text.contains("    moving: 1"), text)
        XCTAssertTrue(text.contains("    dev: 2"), text)
        XCTAssertTrue(text.contains("    holdout: 1"), text)
        XCTAssertTrue(text.contains("    approximate: 1"), text)
        XCTAssertTrue(text.contains("    unreviewed: 1"), text)
        XCTAssertTrue(text.contains("    trees: 2"), text)
        XCTAssertTrue(text.contains("    moon: 1"), text)
    }

    // A2
    func testMissingRootIsAnErrorNamingThePath() throws {
        let m = try manifest([])
        let root = tmp + "/nope"
        XCTAssertThrowsError(try CorpusLoader.load(root: root, manifestPath: m)) {
            XCTAssertTrue("\($0)".contains(root), "\($0)")
        }
    }

    func testMissingFileIsAnErrorNamingThePath() throws {
        let m = try manifest([try sample("a", group: "g", split: "dev")])
        try FileManager.default.removeItem(atPath: tmp + "/corpus/stationary/a/frames/f1.png")
        XCTAssertThrowsError(try CorpusLoader.load(root: tmp, manifestPath: m)) {
            XCTAssertTrue("\($0)".contains("corpus/stationary/a/frames/f1.png"), "\($0)")
        }
    }

    func testRootResolution() {
        XCTAssertEqual(CorpusLoader.resolveRoot(option: "/x", environment: ["STAR_HORIZON_CORPUS": "/y"]), "/x")
        XCTAssertEqual(CorpusLoader.resolveRoot(option: nil, environment: ["STAR_HORIZON_CORPUS": "/y"]), "/y")
        XCTAssertEqual(CorpusLoader.resolveRoot(option: nil, environment: [:]), CorpusLoader.defaultRoot)
    }

    // A3
    func testVerifyFailsOnShaMismatch() throws {
        let m = try manifest([try sample("a", group: "g", split: "dev")])
        XCTAssertNoThrow(try CorpusLoader.load(root: tmp, manifestPath: m, verify: true))
        try Data([0, 0, 0]).write(to: URL(fileURLWithPath: tmp + "/corpus/stationary/a/masks/mask.png"))
        XCTAssertNoThrow(try CorpusLoader.load(root: tmp, manifestPath: m, verify: false))
        XCTAssertThrowsError(try CorpusLoader.load(root: tmp, manifestPath: m, verify: true)) {
            XCTAssertTrue("\($0)".contains("sha256 mismatch"), "\($0)")
            XCTAssertTrue("\($0)".contains("masks/mask.png"), "\($0)")
        }
    }

    // A4 (corpus loader)
    func testSceneGroupInTwoSplitsIsRejected() throws {
        let m = try manifest([
            try sample("a", group: "g", split: "dev"),
            try sample("b", group: "g", split: "holdout"),
        ])
        XCTAssertThrowsError(try CorpusLoader.load(root: tmp, manifestPath: m)) {
            XCTAssertTrue("\($0)".contains("Scene group g is in both dev and holdout"), "\($0)")
        }
    }

    // A4 (old layout)
    func testOldLayoutSplitKeepsSequencesWhole() throws {
        for g in 0..<6 {
            _ = try write("stationary/seq\(g)/horizon.png", [255])
            for f in 0..<5 { _ = try write("stationary/seq\(g)/f\(f).png", [UInt8(g), UInt8(f)]) }
        }
        let split = try TestDataLoader.load(from: tmp)
        XCTAssertEqual(split.allSamples.count, 30)
        XCTAssertEqual(split.train.count + split.test.count + split.validation.count, 30)
        var home: [String: String] = [:]
        for (name, set) in [("train", split.train), ("test", split.test), ("validation", split.validation)] {
            for s in set {
                if let prior = home[s.sequenceName] { XCTAssertEqual(prior, name, s.sequenceName) }
                home[s.sequenceName] = name
            }
        }
        XCTAssertEqual(home.count, 6)
        XCTAssertFalse(split.train.isEmpty)
        XCTAssertFalse(split.test.isEmpty)
    }
}
