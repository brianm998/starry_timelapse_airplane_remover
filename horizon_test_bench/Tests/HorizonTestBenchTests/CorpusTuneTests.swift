import XCTest
import StarCore
import StarCppBridge
@testable import horizon_test_bench

final class CorpusTuneTests: XCTestCase {
    var tmp = ""

    override func setUpWithError() throws {
        tmp = NSTemporaryDirectory() + "htb-tune-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: tmp) }

    /// A bright noisy sky over a dark ground whose first row is `horizon`.
    private func writeImage(_ rel: String, width: Int, height: Int, horizon: Int, bits: Int,
                            channels: Int = 3, isMask: Bool = false) throws -> String {
        let path = (tmp as NSString).appendingPathComponent(rel)
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var rng = SplitMix64(seed: UInt64(truncatingIfNeeded: rel.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var values = [Int](repeating: 0, count: width * height * channels)
        for y in 0..<height {
            for x in 0..<width {
                let noise = isMask ? 0 : Int(rng.next() % 12)
                let v = isMask ? (y < horizon ? 255 : 0) : (y < horizon ? 150 : 20) + noise
                for c in 0..<channels { values[(y * width + x) * channels + c] = v }
            }
        }
        func save<T: FixedWidthInteger>(_ pixels: [T]) -> Bool {
            var pixels = pixels
            return pixels.withUnsafeMutableBytes { buffer -> Bool in
                let mat = MatWrapper(
                    width: width, height: height,
                    cvType: MatWrapper.cvType(forBitsPerComponent: Int32(bits),
                                              componentsPerPixel: Int32(channels)),
                    bytesPerRow: width * channels * bits / 8, data: buffer.baseAddress!,
                    takeOwnership: false)
                return mat.clone()!.write(to: path)
            }
        }
        let ok = bits == 8 ? save(values.map { UInt8($0) }) : save(values.map { UInt16($0 * 257) })
        XCTAssertTrue(ok, path)
        return try CorpusLoader.sha256Hex(path: path)
    }

    private func sample(_ id: String, split: String, kind: String = "moving", ext: String = "png",
                        bits: Int = 8, precision: String? = "exact", tags: [String] = [],
                        width: Int = 320, height: Int = 200, horizon: Int = 130,
                        frames: Int = 2) throws -> CorpusManifestSample {
        let dir = "corpus/\(kind)/\(id)"
        var fs: [CorpusManifestFrame] = []
        var masks: [CorpusManifestMask] = []
        for i in 0..<frames {
            let sha = try writeImage("\(dir)/frames/f\(i).\(ext)", width: width, height: height,
                                     horizon: horizon, bits: bits)
            fs.append(.init(file: "frames/f\(i).\(ext)", sha256: sha, index: i, role: "masked"))
            if kind == "moving" {
                let m = try writeImage("\(dir)/masks/f\(i).png", width: width, height: height,
                                       horizon: horizon, bits: 8, channels: 1, isMask: true)
                masks.append(.init(file: "masks/f\(i).png", sha256: m, appliesTo: "f\(i).\(ext)"))
            }
        }
        if kind == "stationary" {
            let sha = try writeImage("\(dir)/masks/horizon.png", width: width, height: height,
                                     horizon: horizon, bits: 8, channels: 1, isMask: true)
            masks = [.init(file: "masks/horizon.png", sha256: sha, appliesTo: "all")]
        }
        return CorpusManifestSample(
            id: id, kind: kind, path: dir, sceneGroup: "g-\(id)", split: split, precision: precision,
            tags: tags, format: ext, bitDepth: bits, frames: fs, reducedFrames: nil, masks: masks)
    }

    private func manifest(_ samples: [CorpusManifestSample]) throws -> String {
        let p = (tmp as NSString).appendingPathComponent("manifest.json")
        try JSONEncoder().encode(CorpusManifest(schema: 1, samples: samples))
            .write(to: URL(fileURLWithPath: p))
        return p
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    typealias Offset = @Sendable (Int, CombinedHorizonDetector.Params) -> Int

    /// The row where the fixture image's sky ends.
    private static func truth(_ image: PixelatedImage) -> Int {
        guard let p = image.mat.dataPtr else { return 0 }
        let bytes = p.assumingMemoryBound(to: UInt8.self)
        for y in 0..<image.height where bytes[y * image.bytesPerRow] < 85 { return y }
        return image.height
    }

    /// Detects `truth + offset(truth, params)` rows; no real detection runs.
    private func fake(_ counter: Counter = Counter(), _ offset: @escaping Offset)
        -> @Sendable (CombinedHorizonDetector.Params) -> HorizonDetectors {
        { params in
            HorizonDetectors(
                perFrame: { image in
                    counter.bump()
                    let t = CorpusTuneTests.truth(image)
                    let row = t + offset(t, params)
                    let mat = PixelatedImageBridge.binaryHorizonMask(
                        width: Int32(image.width), height: Int32(image.height),
                        horizonY: Array(repeating: row, count: image.width))
                    return try XCTUnwrap(PixelatedImage(mat: mat))
                },
                temporal: { _, _, _ in throw CorpusError("temporal path run") },
                bandGuided: { _, _, _ in throw CorpusError("band path run") })
        }
    }

    private func corpus(horizons: [Int], holdout: Bool = false) throws -> String {
        var samples = try horizons.enumerated().map { i, h in
            try sample("dev\(i)", split: "dev", horizon: h)
        }
        if holdout {
            let s = try sample("secret", split: "holdout", horizon: 90)
            for f in s.frames { // unreadable: any read of a holdout frame fails
                try Data("not an image".utf8).write(
                    to: URL(fileURLWithPath: tmp + "/corpus/moving/secret/" + f.file))
            }
            samples.append(s)
        }
        return try manifest(samples)
    }

    private func tuner(_ make: @escaping @Sendable (CombinedHorizonDetector.Params) -> HorizonDetectors)
        -> CorpusTuner {
        var t = CorpusTuner()
        t.detectors = make
        t.jobs = 2
        return t
    }

    // A2
    func testHoldoutIsNeverReadAndTheSplitOptionRefusesIt() async throws {
        let m = try corpus(horizons: [100, 110, 120], holdout: true)
        let report = try await tuner(fake { _, _ in 0 }).run(
            root: tmp, manifestPath: m, specs: ["rwBeta=50"], outDir: tmp + "/out", starSHA: "x")
        XCTAssertEqual(report.folds.count, 3)
        XCTAssertFalse(report.folds.contains { $0.heldOut.contains("secret") })
        for bad in ["holdout", "all"] {
            XCTAssertThrowsError(try CorpusTune.parse(["--split", bad]))
        }
        XCTAssertNoThrow(try CorpusTune.parse(["--split", "dev"]))
    }

    // A3: the value that wins on group g-dev2 alone is not chosen by that group's own fold.
    func testHeldOutGroupDoesNotInfluenceItsOwnFold() async throws {
        let m = try corpus(horizons: [100, 110, 120])
        let report = try await tuner(fake { truth, p in
            if p.rwBeta == 50 { return truth == 120 ? 0 : 20 }
            return truth == 120 ? 40 : 0
        }).run(root: tmp, manifestPath: m, specs: ["rwBeta=50"], outDir: tmp + "/out", starSHA: "x")
        let byGroup = Dictionary(uniqueKeysWithValues: report.folds.map { ($0.heldOut, $0) })
        XCTAssertEqual(byGroup["g-dev2"]?.chosen["rwBeta"], "90.0")
        XCTAssertEqual(byGroup["g-dev0"]?.chosen["rwBeta"], "50.0")
        XCTAssertEqual(byGroup["g-dev1"]?.chosen["rwBeta"], "50.0")
        XCTAssertEqual(report.overall.foldsWorse, 2)
        XCTAssertEqual(report.overall.foldsWorseOver10Pct, 2)
    }

    // A4
    func testUnknownNameOrBadValueFailsBeforeAnyEvaluation() async throws {
        let m = try corpus(horizons: [100, 110])
        let bad: [[String]] = [["bogus=1"], ["rwBeta=abc"], ["brushRadii=40;x"], ["outlierThreshold=1.5"],
                               ["rwBeta"], ["rwBeta=1", "rwBeta=2"], ["chainStairSteps=maybe"]]
        for specs in bad {
            let counter = Counter()
            do {
                _ = try await tuner(fake(counter) { _, _ in 0 }).run(
                    root: tmp, manifestPath: m, specs: specs, outDir: tmp + "/out", starSHA: "x")
                XCTFail("accepted \(specs)")
            } catch {}
            XCTAssertEqual(counter.count, 0, "\(specs)")
        }
        XCTAssertEqual(try TuneSpace.parse(["brushRadii=40;80,80;160"]).first?.values,
                       ["40;80;160", "40;80", "80;160"])
    }

    // A5
    func testReportsHavePerFoldRowsAndTheOverallComparison() async throws {
        let m = try corpus(horizons: [100, 110, 120])
        let out = tmp + "/out"
        let report = try await tuner(fake { _, p in p.rwBeta == 50 ? 0 : 10 }).run(
            root: tmp, manifestPath: m, specs: ["rwBeta=50"], outDir: out, starSHA: "abc")
        XCTAssertEqual(report.overall.foldsWorse, 0)
        XCTAssertGreaterThan(report.overall.meanImprovement, 0)

        let data = try XCTUnwrap(FileManager.default.contents(atPath: out + "/tune.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let folds = try XCTUnwrap(json["folds"] as? [[String: Any]])
        XCTAssertEqual(folds.count, 3)
        for f in folds {
            XCTAssertNotNil(f["default_cost"])
            XCTAssertNotNil(f["tuned_cost"])
            XCTAssertNotNil(f["chosen"])
        }
        let overall = try XCTUnwrap(json["overall"] as? [String: Any])
        XCTAssertNotNil(overall["mean_improvement"])
        XCTAssertNotNil(overall["folds_worse"])
        let md = try String(contentsOfFile: out + "/tune.md", encoding: .utf8)
        for g in ["g-dev0", "g-dev1", "g-dev2"] { XCTAssertTrue(md.contains(g)) }
        XCTAssertTrue(md.contains("## Overall"))
        XCTAssertTrue(md.contains("mean held-out improvement"))
    }
}
