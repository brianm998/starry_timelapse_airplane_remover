import XCTest
import CryptoKit
import StarCore
import StarCppBridge
@testable import horizon_test_bench

final class CorpusScoringTests: XCTestCase {

    // A2: a line 10 rows low on a 200 row frame is 5% of the height.
    func testExactMetricsOfAKnownOffset() {
        let painted = SkyMask(rows: Array(repeating: 100, count: 50), height: 200)
        let low = SkyMask(rows: Array(repeating: 110, count: 50), height: 200)
        let m = CorpusScoring.score(detected: low, painted: painted, precision: .exact)
        XCTAssertEqual(m["mean_error_pct"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(m["p95_error_pct"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(m["columns_off_pct"]!, 100, accuracy: 1e-9)
        XCTAssertEqual(m["signed_mean_pct"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(m["sky_iou"]!, 100.0 / 110.0, accuracy: 1e-9)

        let high = SkyMask(rows: Array(repeating: 90, count: 50), height: 200)
        let n = CorpusScoring.score(detected: high, painted: painted, precision: .exact)
        XCTAssertEqual(n["signed_mean_pct"]!, -5, accuracy: 1e-9)
        XCTAssertEqual(n["mean_error_pct"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(n["sky_iou"]!, 0.9, accuracy: 1e-9)
    }

    func testExactPercentileAndColumnsOff() {
        // 100 columns of a 200 row frame: 90 exact, 4 off by 2 rows (1%, not "more than"),
        // 6 off by 20 rows.
        var rows = Array(repeating: 100, count: 100)
        for x in 90..<94 { rows[x] = 102 }
        for x in 94..<100 { rows[x] = 120 }
        let painted = SkyMask(rows: Array(repeating: 100, count: 100), height: 200)
        let m = CorpusScoring.exact(detected: SkyMask(rows: rows, height: 200), painted: painted)
        XCTAssertEqual(m["columns_off_pct"]!, 6, accuracy: 1e-9)
        XCTAssertEqual(m["p95_error_pct"]!, 10, accuracy: 1e-9)
        XCTAssertEqual(m["mean_error_pct"]!, Double(4 * 2 + 6 * 20) / 100 / 200 * 100, accuracy: 1e-9)
    }

    func testAllSkyColumnsAgree() {
        let sky = SkyMask(rows: [200, 200], height: 200)
        let m = CorpusScoring.exact(detected: sky, painted: sky)
        XCTAssertEqual(m["mean_error_pct"], 0)
        XCTAssertEqual(m["sky_iou"], 1)
    }

    // A3: 200 rows, so the 2% band is 4 rows: rows 100...103 are free, row 104 down is not.
    private func approximate(detectedRow: Int) -> Metrics {
        CorpusScoring.score(
            detected: SkyMask(rows: Array(repeating: detectedRow, count: 10), height: 200),
            painted: SkyMask(rows: Array(repeating: 100, count: 10), height: 200),
            precision: .approximate)
    }

    func testExtraSkyInsideTheBandCostsNothing() {
        for row in [100, 102, 104] {
            let m = approximate(detectedRow: row)
            XCTAssertEqual(m["ground_leak_pct"], 0, "row \(row)")
            XCTAssertEqual(m["sky_miss_pct"], 0, "row \(row)")
        }
        XCTAssertNil(approximate(detectedRow: 102)["mean_error_pct"])
    }

    func testDeeperSkyOnGroundCostsGroundLeak() {
        // Rows 104..<124 are beyond the band: 20 of the 100 painted ground rows.
        let m = approximate(detectedRow: 124)
        XCTAssertEqual(m["ground_leak_pct"]!, 20, accuracy: 1e-9)
        XCTAssertEqual(m["sky_miss_pct"], 0)
    }

    func testPaintedSkyCalledGroundCostsSkyMiss() {
        let m = approximate(detectedRow: 75)
        XCTAssertEqual(m["sky_miss_pct"]!, 25, accuracy: 1e-9)
        XCTAssertEqual(m["ground_leak_pct"], 0)
    }

    func testNearestResizeKeepsAStep() {
        let big = SkyMask(rows: [40, 40, 60, 60], height: 100)
        XCTAssertEqual(big.resized(width: 2, height: 50).horizonRows(), [20, 30])
    }

    func testPrecisionValues() throws {
        XCTAssertEqual(try Precision(manifestValue: nil, sample: "a"), .unreviewed)
        XCTAssertEqual(try Precision(manifestValue: "exact", sample: "a"), .exact)
        XCTAssertEqual(try Precision(manifestValue: "approximate", sample: "a"), .approximate)
        XCTAssertThrowsError(try Precision(manifestValue: "rough", sample: "a"))
    }
}

final class CorpusEvalTests: XCTestCase {
    var tmp = ""

    override func setUpWithError() throws {
        tmp = NSTemporaryDirectory() + "htb-eval-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: tmp) }

    /// A bright noisy sky over a dark ground whose first row is `horizon`.
    private func writeImage(_ rel: String, width: Int, height: Int, horizon: Int, bits: Int,
                            channels: Int = 3, isMask: Bool = false,
                            groundColumns: Range<Int>? = nil) throws -> String {
        let path = (tmp as NSString).appendingPathComponent(rel)
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var rng = SplitMix64(seed: UInt64(truncatingIfNeeded: rel.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var values = [Int](repeating: 0, count: width * height * channels)
        for y in 0..<height {
            for x in 0..<width {
                let noise = isMask ? 0 : Int(rng.next() % 12)
                let sky = y < horizon || !(groundColumns?.contains(x) ?? true)
                let v = isMask ? (sky ? 255 : 0) : (y < horizon ? 150 : 20) + noise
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

    /// Detects row 140 of every frame, so no real detector runs.
    private var fake: HorizonDetectors {
        HorizonDetectors(
            perFrame: { image in
                let mat = PixelatedImageBridge.binaryHorizonMask(
                    width: Int32(image.width), height: Int32(image.height),
                    horizonY: Array(repeating: 140, count: image.width))
                return try XCTUnwrap(PixelatedImage(mat: mat))
            },
            temporal: { working, width, _ in (Array(repeating: 140, count: width), working[0]) },
            bandGuided: { image, _, _ in Array(repeating: 140, count: image.width) })
    }

    /// Records what the band-guided detector was handed.
    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var bands: [(top: [Int32], bottom: [Int32])] = []
        func add(_ top: [Int32], _ bottom: [Int32]) { lock.lock(); bands.append((top, bottom)); lock.unlock() }
        var all: [(top: [Int32], bottom: [Int32])] { lock.lock(); defer { lock.unlock() }; return bands }
    }

    /// `s` with a record for its first frame: a band painted down to row 120 for `combined-band`.
    private func withRecord(_ s: CorpusManifestSample, method: String, id: String,
                            bandRows: Int = 120, bandWidth: Int = 320) throws -> CorpusManifestSample {
        var s = s
        let first = try XCTUnwrap(s.masks.first)
        var band: CorpusManifestFile?
        if method == "combined-band" {
            let rel = "\(s.path)/interaction/band.png"
            let sha = try writeImage(rel, width: bandWidth, height: 200, horizon: bandRows, bits: 8,
                                     channels: 1, isMask: true)
            band = .init(file: "interaction/band.png", sha256: sha)
        }
        let frame = try XCTUnwrap(s.frames.first)
        s.interaction = [.init(frame: (frame.file as NSString).lastPathComponent, method: method,
                               starVersion: "0.0", band: band,
                               firstMask: .init(file: first.file, sha256: first.sha256))]
        return s
    }

    func testBandGuidedScoredOnlyForCombinedBandRecords() async throws {
        let banded = try withRecord(sample("banded", split: "dev"), method: "combined-band", id: "banded")
        let plain = try sample("plain", split: "dev")
        let auto = try withRecord(sample("auto", split: "dev"), method: "automatic", id: "auto")
        let hidden = try withRecord(sample("hidden", split: "holdout"), method: "combined-band", id: "hidden")
        let m = try manifest([banded, plain, auto, hidden])
        let captured = Captured()
        var evaluator = CorpusEvaluator()
        var detectors = fake
        detectors.bandGuided = { image, top, bottom in
            captured.add(top, bottom)
            return Array(repeating: 140, count: image.width)
        }
        evaluator.detectors = detectors
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        let dev = try XCTUnwrap(results.splits["dev"])
        let rows = (dev.samples ?? []).filter { $0.path == "band-guided" }
        XCTAssertEqual(rows.map(\.id), ["banded"])
        XCTAssertEqual(rows.first?.category, "moving/band-guided/exact")
        XCTAssertEqual(rows.first?.frameCount, 1)
        XCTAssertEqual(dev.aggregates["moving/band-guided/exact"]?.samples, 1)
        // 140 against a painted 130, of 200 rows.
        XCTAssertEqual(try XCTUnwrap(rows.first).metrics["signed_mean_pct"]!, 5, accuracy: 1e-9)
        // The band is white (sky) down to row 120: top 0, bottom 119.
        // The other calls are the simulated bands, none of which reaches row 0.
        let seen = captured.all.filter { $0.top.contains(0) }
        XCTAssertEqual(seen.count, 2)  // dev and holdout
        for band in seen {
            XCTAssertEqual(Set(band.top), [0])
            XCTAssertEqual(Set(band.bottom), [119])
        }
        let holdout = try XCTUnwrap(results.splits["holdout"])
        XCTAssertNil(holdout.samples)
        XCTAssertEqual(holdout.aggregates["moving/band-guided/exact"]?.samples, 1)
    }

    func testSimulatedBandsScoreEverySample() async throws {
        var still = try sample("still", split: "dev", kind: "stationary", frames: 3)
        still.frames[1].role = "extra"
        still.frames[2].role = "extra"
        let m = try manifest([sample("walk", split: "dev", frames: 3), still,
                              sample("hidden", split: "holdout")])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        let dev = try XCTUnwrap(results.splits["dev"])
        let rows = (dev.samples ?? []).filter { $0.path == "band-simulated" }
        XCTAssertEqual(rows.map(\.id).sorted(), ["still", "walk"])
        let walk = try XCTUnwrap(rows.first { $0.id == "walk" })
        XCTAssertEqual(walk.category, "moving/band-simulated/exact")
        XCTAssertEqual(walk.frameCount, 3)
        XCTAssertEqual(walk.frames?.map(\.name), [
            "f0.png follow±250", "f0.png straight±400", "f1.png follow±250", "f1.png straight±400",
            "f2.png follow±250", "f2.png straight±400",
        ])
        // 140 against a painted 130, of 200 rows.
        XCTAssertEqual(walk.metrics["signed_mean_pct"]!, 5, accuracy: 1e-9)
        let stationary = try XCTUnwrap(rows.first { $0.id == "still" })
        XCTAssertEqual(stationary.category, "stationary/band-simulated/exact")
        XCTAssertEqual(stationary.frameCount, 1)
        XCTAssertEqual(stationary.frames?.map(\.name), ["f0.png follow±250", "f0.png straight±400"])

        let holdout = try XCTUnwrap(results.splits["holdout"])
        XCTAssertNil(holdout.samples)
        XCTAssertEqual(holdout.aggregates["moving/band-simulated/exact"]?.samples, 1)
        XCTAssertEqual(holdout.aggregates["moving/band-simulated/exact"]?.frames, 2)
    }

    func testSimulatedBandsFollowThePaintedLine() async throws {
        // Wide enough that the follow band's 1200 px average has columns with no ground near them.
        let width = 1500, height = 200, horizon = 130, ground = 0..<300
        var s = try sample("part", split: "dev", width: width, height: height, horizon: horizon)
        // Ground on the left of the first mask, none at all in the second.
        for (i, columns) in [ground, 0..<0].enumerated() {
            s.masks[i].sha256 = try writeImage(
                "\(s.path)/masks/f\(i).png", width: width, height: height, horizon: horizon, bits: 8,
                channels: 1, isMask: true, groundColumns: columns)
        }
        let captured = Captured()
        var detectors = fake
        detectors.bandGuided = { image, top, bottom in
            captured.add(top, bottom)
            return Array(repeating: 140, count: image.width)
        }
        var evaluator = CorpusEvaluator()
        evaluator.detectors = detectors
        let results = try await evaluator.run(root: tmp, manifestPath: try manifest([s]),
                                              outDir: tmp + "/out", starSHA: "abc")
        let row = try XCTUnwrap(results.splits["dev"]?.samples?.first { $0.path == "band-simulated" })
        XCTAssertEqual(row.frameCount, 1)

        let ref: [Int?] = (0..<width).map { ground.contains($0) ? horizon : nil }
        let made = BandFit.makeBands(ref: ref, height: height)
        let expected = try ["follow±250", "straight±400"].map { name in
            try XCTUnwrap(made.first { $0.name == name })
        }
        let seen = captured.all
        XCTAssertEqual(seen.map(\.top), expected.map(\.top))
        XCTAssertEqual(seen.map(\.bottom), expected.map(\.bot))
        XCTAssertEqual(seen.first?.top.last, -1)
        XCTAssertEqual(seen.first?.bottom.last, -1)
    }

    /// `s` with a record whose first mask has its horizon at `firstHorizon`.
    private func withFirstMask(_ s: CorpusManifestSample, firstHorizon: Int, version: String = "1.0.0")
        throws -> CorpusManifestSample {
        var s = s
        let rel = "\(s.path)/interaction/first.png"
        let sha = try writeImage(rel, width: 320, height: 200, horizon: firstHorizon, bits: 8,
                                 channels: 1, isMask: true)
        let frame = try XCTUnwrap(s.frames.first)
        s.interaction = [.init(frame: (frame.file as NSString).lastPathComponent, method: "automatic",
                               starVersion: version, band: nil,
                               firstMask: .init(file: "interaction/first.png", sha256: sha))]
        return s
    }

    private var throwing: HorizonDetectors {
        HorizonDetectors(
            perFrame: { _ in throw CorpusError("no detector") },
            temporal: { _, _, _ in throw CorpusError("no detector") },
            bandGuided: { _, _, _ in throw CorpusError("no detector") })
    }

    // A1, A2
    func testFirstFitScoresTheStoredFirstMask() async throws {
        let same = try withFirstMask(sample("same", split: "dev"), firstHorizon: 130)
        let off = try withFirstMask(sample("off", split: "dev"), firstHorizon: 150, version: "0.9")
        let plain = try sample("plain", split: "dev")
        let m = try manifest([same, off, plain])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        let rows = (try XCTUnwrap(results.splits["dev"]).samples ?? []).filter { $0.path == "first-fit" }
        XCTAssertEqual(rows.map(\.id).sorted(), ["off", "same"])
        let sameRow = try XCTUnwrap(rows.first { $0.id == "same" })
        let offRow = try XCTUnwrap(rows.first { $0.id == "off" })
        XCTAssertEqual(sameRow.category, "moving/first-fit/exact")
        XCTAssertEqual(sameRow.metrics["mean_error_pct"]!, 0, accuracy: 1e-9)
        // 20 rows of 200.
        XCTAssertEqual(offRow.metrics["mean_error_pct"]!, 10, accuracy: 1e-9)
        XCTAssertEqual(offRow.starVersions, ["0.9"])
    }

    // A3
    func testFirstFitRunsNoDetector() async throws {
        let m = try manifest([try withFirstMask(sample("a", split: "dev"), firstHorizon: 140)])
        for i in 0..<2 {
            _ = try writeImage("pre/a/f\(i).png", width: 320, height: 200, horizon: 130, bits: 8,
                               channels: 1, isMask: true)
        }
        var evaluator = CorpusEvaluator()
        evaluator.detectors = throwing
        evaluator.masksDir = tmp + "/pre"
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        let rows = try XCTUnwrap(results.splits["dev"]).samples ?? []
        XCTAssertTrue(rows.contains { $0.path == "first-fit" })
    }

    /// A moving sample of three frames: the last mask exact, the rest the sample's approximate.
    private func mixedSample(_ id: String, split: String) throws -> CorpusManifestSample {
        var s = try sample(id, split: split, precision: "approximate", frames: 3)
        s.masks[2].precision = "exact"
        return s
    }

    func testAMixedSampleHasARowPerPrecision() async throws {
        var s = try mixedSample("mixed", split: "dev")
        // a banded record on the exact frame only, an automatic one on an approximate frame
        s = try withRecord(s, method: "combined-band", id: "mixed")
        var exact = s.interaction![0]
        exact.frame = "f2.png"
        exact.starVersion = "2.0"
        var rough = s.interaction![0]
        rough.method = "automatic"
        rough.band = nil
        rough.starVersion = "1.0"
        s.interaction = [rough, exact]
        let plain = try sample("plain", split: "dev", precision: "approximate")
        let m = try manifest([s, plain, try mixedSample("held", split: "holdout")])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        let dev = try XCTUnwrap(results.splits["dev"])
        let rows = (dev.samples ?? []).filter { $0.id == "mixed" }
        XCTAssertEqual(rows.map(\.path), ["per-frame", "per-frame/exact", "band-guided/exact",
                                          "band-simulated", "band-simulated/exact",
                                          "first-fit", "first-fit/exact"])
        XCTAssertEqual(rows.map(\.category), [
            "moving/per-frame/approximate", "moving/per-frame/exact", "moving/band-guided/exact",
            "moving/band-simulated/approximate", "moving/band-simulated/exact",
            "moving/first-fit/approximate", "moving/first-fit/exact"])
        XCTAssertEqual(rows.map(\.frameCount), [2, 1, 1, 2, 1, 1, 1])
        XCTAssertEqual(rows.suffix(2).map(\.starVersions), [["1.0"], ["2.0"]])
        XCTAssertNotNil(rows[0].metrics["sky_miss_pct"])
        XCTAssertNil(rows[0].metrics["mean_error_pct"])
        // 140 against a painted 130, of 200 rows.
        XCTAssertEqual(rows[1].metrics["signed_mean_pct"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(dev.aggregates["moving/per-frame/approximate"]?.samples, 2)
        XCTAssertEqual(dev.aggregates["moving/per-frame/exact"]?.samples, 1)
        XCTAssertEqual(results.splits["holdout"]?.aggregates["moving/per-frame/exact"]?.frames, 1)
        XCTAssertEqual(pngs(under: tmp + "/out/overlays/moving_per-frame_exact").count, 1)
    }

    func testAUniformSampleKeepsThePlainPathWhateverCarriesThePrecision() async throws {
        var s = try sample("a", split: "dev", precision: "approximate")
        for i in s.masks.indices { s.masks[i].precision = "exact" }
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let results = try await evaluator.run(root: tmp, manifestPath: try manifest([s]),
                                              outDir: tmp + "/out", starSHA: "abc")
        let rows = results.splits["dev"]?.samples ?? []
        XCTAssertEqual(rows.map(\.path), ["per-frame", "band-simulated"])
        XCTAssertEqual(rows.map(\.category), ["moving/per-frame/exact", "moving/band-simulated/exact"])
    }

    func testTheTunerWeighsAMixedSamplesCostsByFrames() async throws {
        let m = try manifest([try mixedSample("mixed", split: "dev")])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let s = try XCTUnwrap(CorpusLoader.load(root: tmp, manifestPath: m).first)
        let rows = try await evaluator.evaluatePerFrame(s)
        XCTAssertEqual(rows.map(\.frameCount), [2, 1])
        let score = CorpusTuner.Score(rows)
        XCTAssertEqual(
            score.cost,
            (2 * CorpusTuner.cost(rows[0].metrics) + CorpusTuner.cost(rows[1].metrics)) / 3,
            accuracy: 1e-9)
        XCTAssertEqual(score.metrics["mean_error_pct"], rows[1].metrics["mean_error_pct"])
        XCTAssertEqual(score.metrics["sky_miss_pct"], rows[0].metrics["sky_miss_pct"])
    }

    // A5
    func testResultsWithoutStarVersionsStillDecode() throws {
        let row = EvalSampleRow(
            id: "a", sceneGroup: "g", kind: "moving", path: "per-frame", precision: "exact",
            category: "moving/per-frame/exact", tags: [], input: "full", frameCount: 1, metrics: [:],
            frames: nil, starVersions: nil)
        let data = try JSONEncoder().encode(row)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "star_versions")
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(EvalSampleRow.self, from: old), row)
    }

    func testBandOfAnotherShapeFailsTheRun() async throws {
        let bad = try withRecord(sample("bad", split: "dev"), method: "combined-band", id: "bad",
                                 bandWidth: 100)
        let m = try manifest([bad])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        do {
            try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out", starSHA: "abc")
            XCTFail("a band of the wrong shape was scored")
        } catch {
            XCTAssertTrue("\(error)".contains("band.png"), "\(error)")
        }
    }

    private func pngs(under dir: String) -> [String] {
        (FileManager.default.enumerator(atPath: dir)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".png") }
    }

    // A4
    func testHoldoutCarriesNoPerSampleRows() async throws {
        let m = try manifest([
            sample("devmoving", split: "dev", tags: ["trees"]),
            sample("devstill", split: "dev", kind: "stationary", precision: "approximate"),
            sample("secretone", split: "holdout", tags: ["trees"]),
            sample("secrettwo", split: "holdout", kind: "stationary"),
        ])
        let out = tmp + "/out"
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let results = try await evaluator.run(
            root: tmp, manifestPath: m, outDir: out, starSHA: "abc")

        let holdout = try XCTUnwrap(results.splits["holdout"])
        XCTAssertNil(holdout.samples)
        XCTAssertEqual(holdout.aggregates["moving/per-frame/exact"]?.samples, 1)
        XCTAssertEqual(holdout.aggregates["stationary/temporal/exact"]?.frames, 2)
        XCTAssertEqual(holdout.tags["trees"]?["moving/per-frame/exact"]?.samples, 1)

        let dev = try XCTUnwrap(results.splits["dev"])
        XCTAssertEqual(dev.samples?.count, 5)
        XCTAssertEqual(Set(dev.aggregates.keys), [
            "moving/per-frame/exact", "stationary/per-frame/approximate",
            "stationary/temporal/approximate", "moving/band-simulated/exact",
            "stationary/band-simulated/approximate",
        ])
        // 10 rows low of 200.
        XCTAssertEqual(dev.aggregates["moving/per-frame/exact"]!.metrics["signed_mean_pct"]!, 5,
                       accuracy: 1e-9)
        XCTAssertNil(dev.aggregates["stationary/temporal/approximate"]!.metrics["mean_error_pct"])

        let data = try XCTUnwrap(FileManager.default.contents(atPath: out + "/results.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let splits = try XCTUnwrap(json["splits"] as? [String: Any])
        let held = try XCTUnwrap(splits["holdout"] as? [String: Any])
        XCTAssertEqual(Set(held.keys), ["aggregates", "tags"])
        let text = String(decoding: data, as: UTF8.self)
        let summary = try String(contentsOfFile: out + "/summary.md", encoding: .utf8)
        let overlays = pngs(under: out + "/overlays")
        XCTAssertEqual(overlays.count, 5, "\(overlays)")
        for id in ["secretone", "secrettwo"] {
            XCTAssertFalse(text.contains(id))
            XCTAssertFalse(summary.contains(id))
            XCTAssertFalse(overlays.contains { $0.contains(id) })
        }
    }

    /// Counts how many frames the per-frame detector saw.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private func counting(_ calls: Calls) -> HorizonDetectors {
        var d = fake
        let inner = d.perFrame
        d.perFrame = { image in calls.bump(); return try await inner(image) }
        return d
    }

    func testCacheServesAnUnchangedSampleAndMissesOnChange() async throws {
        let m = try manifest([sample("a", split: "dev"), sample("b", split: "dev")])
        let cache = tmp + "/cache"
        let calls = Calls()
        func run(code: String, full: Bool = false, out: String) async throws -> EvalResults {
            var e = CorpusEvaluator()
            e.detectors = counting(calls)
            e.full = full
            e.cacheDir = cache
            e.cacheCodeKey = code
            return try await e.run(root: tmp, manifestPath: m, outDir: out, starSHA: "x")
        }
        let first = try await run(code: "c1", out: tmp + "/o1")
        XCTAssertEqual(calls.count, 4)  // 2 samples x 2 frames
        let second = try await run(code: "c1", out: tmp + "/o2")
        XCTAssertEqual(calls.count, 4, "an unchanged run must be served from the cache")
        XCTAssertEqual(first, second)
        XCTAssertEqual(pngs(under: tmp + "/o1/overlays").count, pngs(under: tmp + "/o2/overlays").count)
        XCTAssertGreaterThan(pngs(under: tmp + "/o2/overlays").count, 0)

        _ = try await run(code: "c2", out: tmp + "/o3")
        XCTAssertEqual(calls.count, 8, "a detector change reruns every sample")
        _ = try await run(code: "c2", full: true, out: tmp + "/o4")
        XCTAssertEqual(calls.count, 12, "the input mode is part of the key")

        // Rewriting one sample's frame changes only that sample's key.
        _ = try writeImage("corpus/moving/a/frames/f0.png", width: 320, height: 200,
                                 horizon: 90, bits: 8)
        _ = try await run(code: "c2", out: tmp + "/o5")
        XCTAssertEqual(calls.count, 14, "only the changed sample is rerun")
    }

    func testCacheIsOffWithoutACodeKeyOrWithPrecomputedMasks() async throws {
        let m = try manifest([sample("a", split: "dev")])
        let calls = Calls()
        var e = CorpusEvaluator()
        e.detectors = counting(calls)
        e.cacheDir = tmp + "/cache"
        try await e.run(root: tmp, manifestPath: m, outDir: tmp + "/o1", starSHA: "x")
        try await e.run(root: tmp, manifestPath: m, outDir: tmp + "/o2", starSHA: "x")
        XCTAssertEqual(calls.count, 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp + "/cache"))
    }

    func testCodeFingerprintTracksUncommittedChange() throws {
        let repo = tmp + "/repo"
        try FileManager.default.createDirectory(atPath: repo + "/horizon_test_bench/Sources",
                                                withIntermediateDirectories: true)
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: EvalCache.gitPath)
            p.standardInput = FileHandle.nullDevice
            p.arguments = ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@t"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, "\(args)")
        }
        try "a".write(toFile: repo + "/horizon_test_bench/Sources/x.swift", atomically: true, encoding: .utf8)
        try git("init"); try git("add", "-A"); try git("commit", "-m", "m")
        let clean = try XCTUnwrap(EvalCache.codeFingerprint(directory: repo))
        XCTAssertEqual(clean, EvalCache.codeFingerprint(directory: repo))
        try "b".write(toFile: repo + "/horizon_test_bench/Sources/x.swift", atomically: true, encoding: .utf8)
        let edited = try XCTUnwrap(EvalCache.codeFingerprint(directory: repo))
        XCTAssertNotEqual(clean, edited)
        try "c".write(toFile: repo + "/horizon_test_bench/Sources/new.swift", atomically: true, encoding: .utf8)
        XCTAssertNotEqual(edited, EvalCache.codeFingerprint(directory: repo))
        XCTAssertNil(EvalCache.codeFingerprint(directory: tmp))
    }

    func testOnlyRefusesAHoldoutSample() async throws {
        let m = try manifest([sample("h", split: "holdout")])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        do {
            try await evaluator.run(root: tmp, manifestPath: m, only: "h", outDir: tmp + "/out",
                                    starSHA: "abc")
            XCTFail("a holdout sample was evaluated on its own")
        } catch {
            XCTAssertTrue("\(error)".contains("holdout"), "\(error)")
        }
    }

    func testOnlyTenWorstOverlaysPerCategory() async throws {
        let samples = try (0..<12).map { try sample("s\($0)", split: "dev", frames: 1) }
        let m = try manifest(samples)
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out", starSHA: "abc")
        for category in ["moving_per-frame_exact", "moving_band-simulated_exact"] {
            XCTAssertEqual(pngs(under: tmp + "/out/overlays/" + category).count, 10, category)
        }
    }

    // A5
    func testResultsRecordStarSHAAndManifestHash() async throws {
        let m = try manifest([])
        let expected = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: m)))
            .map { String(format: "%02x", $0) }.joined()
        try await CorpusEvaluator().run(
            root: tmp, manifestPath: m, outDir: tmp + "/out", starSHA: "0123abc")
        let data = try XCTUnwrap(FileManager.default.contents(atPath: tmp + "/out/results.json"))
        let results = try JSONDecoder().decode(EvalResults.self, from: data)
        XCTAssertEqual(results.schema, 1)
        XCTAssertEqual(results.starSHA, "0123abc")
        XCTAssertEqual(results.manifestSHA256, expected)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["star_sha"] as? String, "0123abc")
        XCTAssertEqual(json["manifest_sha256"] as? String, expected)
    }

    func testStarSHAIsTheCheckoutsHead() throws {
        let sha = try CorpusEvaluator.starSHA()
        XCTAssertNotNil(sha.range(of: "^[0-9a-f]{40}(-dirty)?$", options: .regularExpression), sha)
    }

    func testMissingRootFails() async throws {
        let m = try manifest([])
        do {
            try await CorpusEvaluator().run(
                root: tmp + "/nope", manifestPath: m, outDir: tmp + "/out", starSHA: "abc")
            XCTFail("a missing corpus root was accepted")
        } catch {
            XCTAssertTrue("\(error)".contains(tmp + "/nope"), "\(error)")
        }
    }

    func testReducedFramesAreTheDefaultAndMasksShrinkToThem() async throws {
        var s = try sample("a", split: "dev", frames: 1)
        let sha = try writeImage("corpus/moving/a/frames-reduced/f0.png", width: 160, height: 100,
                                 horizon: 65, bits: 8)
        s.reducedFrames = [.init(file: "frames-reduced/f0.png", sha256: sha)]
        let m = try manifest([s])
        var evaluator = CorpusEvaluator()
        evaluator.detectors = fake
        let small = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                            starSHA: "abc")
        let row = try XCTUnwrap(small.splits["dev"]?.samples?.first)
        XCTAssertEqual(row.input, "reduced")
        // The fake's row 140 is clamped to the 100 row frame; painted is row 65.
        XCTAssertEqual(row.metrics["signed_mean_pct"]!, 35, accuracy: 1e-9)
        evaluator.full = true
        let big = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                          starSHA: "abc")
        XCTAssertEqual(big.splits["dev"]?.samples?.first?.input, "full")
        XCTAssertEqual(big.splits["dev"]!.samples![0].metrics["signed_mean_pct"]!, 5, accuracy: 1e-9)
    }

    // Precomputed masks: the corpus' own masks score perfectly, a missing one fails the run.
    func testMasksDirWithPerfectMasksScoresPerfect() async throws {
        let m = try manifest([
            sample("devmoving", split: "dev"),
            sample("devstill", split: "dev", kind: "stationary", precision: "approximate", frames: 2),
        ])
        let masks = tmp + "/pre"
        for (id, kind) in [("devmoving", "moving"), ("devstill", "stationary")] {
            for i in 0..<(kind == "moving" ? 2 : 2) {
                _ = try writeImage("pre/\(id)/f\(i).png", width: 320, height: 200, horizon: 130,
                                   bits: 8, channels: 1, isMask: true)
            }
        }
        var evaluator = CorpusEvaluator()
        evaluator.masksDir = masks
        let results = try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out",
                                              starSHA: "abc")
        XCTAssertEqual(results.method, "precomputed-masks")
        let dev = try XCTUnwrap(results.splits["dev"])
        XCTAssertEqual(Set(dev.aggregates.keys),
                       ["moving/per-frame/exact", "stationary/per-frame/approximate"])
        XCTAssertEqual(dev.aggregates["moving/per-frame/exact"]!.metrics["mean_error_pct"]!, 0,
                       accuracy: 1e-9)
        XCTAssertEqual(dev.aggregates["moving/per-frame/exact"]!.metrics["sky_iou"]!, 1, accuracy: 1e-9)
        XCTAssertEqual(dev.aggregates["stationary/per-frame/approximate"]!.metrics["ground_leak_pct"]!, 0,
                       accuracy: 1e-9)
    }

    func testMasksDirMissingMaskFailsTheRun() async throws {
        let m = try manifest([sample("devmoving", split: "dev", frames: 2)])
        _ = try writeImage("pre/devmoving/f0.png", width: 320, height: 200, horizon: 130, bits: 8,
                           channels: 1, isMask: true)
        var evaluator = CorpusEvaluator()
        evaluator.masksDir = tmp + "/pre"
        do {
            try await evaluator.run(root: tmp, manifestPath: m, outDir: tmp + "/out", starSHA: "abc")
            XCTFail("a missing precomputed mask was accepted")
        } catch {
            XCTAssertTrue("\(error)".contains("f1.png"), "\(error)")
        }
    }

    // A6: the real detectors on 8 bit JPEG and 16 bit TIFF, narrower and wider than the
    // working width, moving and stationary. Cost: the detectors run at -Onone, so the wide frames
    // dominate (this test took ~250 s with four wide samples); one wide moving frame and one wide
    // stationary sample (the temporal median plus DP path) remain, the rest are narrow (#1774).
    func testEightBitJPEGAndSixteenBitTIFFEvaluate() async throws {
        // One masked-role frame each, as in the corpus, so band-simulated fits the stationary ones once.
        func still(_ s: CorpusManifestSample) -> CorpusManifestSample {
            var s = s
            s.frames[1].role = "extra"
            return s
        }
        let m = try manifest([
            sample("jpeg", split: "dev", ext: "jpg", bits: 8, width: 1800, height: 1200,
                   horizon: 800, frames: 1),
            sample("tiff", split: "dev", ext: "tiff", bits: 16, width: 640, height: 420,
                   horizon: 280, frames: 1),
            still(sample("jpegstill", split: "dev", kind: "stationary", ext: "jpg", bits: 8,
                         width: 640, height: 420, horizon: 280, frames: 2)),
            still(sample("tiffstill", split: "dev", kind: "stationary", ext: "tiff", bits: 16,
                         width: 1800, height: 1200, horizon: 800, frames: 2)),
        ])
        let results = try await CorpusEvaluator().run(
            root: tmp, manifestPath: m, outDir: tmp + "/out", starSHA: "abc")
        let rows = try XCTUnwrap(results.splits["dev"]?.samples)
        XCTAssertEqual(rows.count, 10)
        for row in rows {
            XCTAssertLessThan(row.metrics["mean_error_pct"]!, 2, "\(row.id) \(row.path)")
        }
    }
}
