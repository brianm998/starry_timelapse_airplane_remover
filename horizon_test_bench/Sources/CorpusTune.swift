/*
 CorpusTune.swift — `corpus-tune`: tune `CombinedHorizonDetector.Params` on the dev split of the
 horizon corpus, one scene group held out at a time.

 Coordinate descent from the defaults over the chosen parameters, minimizing the mean over
 samples of `mean_error_pct + 0.25 * p95_error_pct` of the per-frame path (a sample with only
 approximate masks has no such error: its `sky_miss_pct + ground_leak_pct` stands in; a sample
 with both takes the frame-weighted mean of the two costs).  For each
 dev scene group G the search sees only the other groups; G is then scored with the tuned and
 with the default parameters.  Holdout is never loaded for scoring.  Nothing here changes a
 shipped default.
*/

import Foundation
import ArgumentParser
import StarCore

// MARK: - Parameter space

struct TuneParam: Sendable, Equatable {
    let name: String
    /// Canonical value texts, the default first.
    let values: [String]
}

enum TuneSpace {
    enum Kind { case int, double, ints, doubles, bool }

    static let kinds: [String: Kind] = [
        "baseWorkingSize": .int,
        "brushRadii": .ints,
        "rwBeta": .double,
        "outlierThreshold": .int,
        "sioxBandTopFraction": .double,
        "sioxBandBottomFraction": .double,
        "searchTopFraction": .double,
        "searchBottomFraction": .double,
        "dpLambdas": .doubles,
        "dpSobelWeights": .doubles,
        "dpCannyWeights": .doubles,
        "chainStairSteps": .bool,
    ]

    /// Searched when no `--param` is given: rwBeta, outlierThreshold and brushRadii.
    static let defaultSpecs = [
        "rwBeta=45,90,180",
        "outlierThreshold=40,80,120",
        "brushRadii=40;80;160,80;160,40;80,160;20;40;80",
    ]

    /// `text` parsed for `name` and written back in one canonical form.
    static func canonical(_ name: String, _ text: String) throws -> String {
        guard let kind = kinds[name] else {
            throw CorpusError("Unknown parameter '\(name)'; one of \(kinds.keys.sorted().joined(separator: ", "))")
        }
        let t = text.trimmingCharacters(in: .whitespaces)
        func bad() -> CorpusError { CorpusError("Parameter \(name): cannot read '\(text)'") }
        func double(_ s: String) throws -> Double {
            guard let v = Double(s.trimmingCharacters(in: .whitespaces)), v.isFinite else { throw bad() }
            return v
        }
        func int(_ s: String) throws -> Int {
            guard let v = Int(s.trimmingCharacters(in: .whitespaces)), v > 0 else { throw bad() }
            return v
        }
        switch kind {
        case .int: return String(try int(t))
        case .double: return String(try double(t))
        case .bool:
            switch t.lowercased() {
            case "true": return "true"
            case "false": return "false"
            default: throw bad()
            }
        case .ints:
            return try t.split(separator: ";", omittingEmptySubsequences: false)
                .map { String(try int(String($0))) }.joined(separator: ";")
        case .doubles:
            return try t.split(separator: ";", omittingEmptySubsequences: false)
                .map { String(try double(String($0))) }.joined(separator: ";")
        }
    }

    static func value(_ name: String, of p: CombinedHorizonDetector.Params) -> String {
        func ints(_ a: [Int]) -> String { a.map(String.init).joined(separator: ";") }
        func doubles(_ a: [Double]) -> String { a.map { String($0) }.joined(separator: ";") }
        switch name {
        case "baseWorkingSize": return String(p.baseWorkingSize)
        case "brushRadii": return ints(p.brushRadii)
        case "rwBeta": return String(p.rwBeta)
        case "outlierThreshold": return String(p.outlierThreshold)
        case "sioxBandTopFraction": return String(p.sioxBandTopFraction)
        case "sioxBandBottomFraction": return String(p.sioxBandBottomFraction)
        case "searchTopFraction": return String(p.searchTopFraction)
        case "searchBottomFraction": return String(p.searchBottomFraction)
        case "dpLambdas": return doubles(p.dpLambdas)
        case "dpSobelWeights": return doubles(p.dpSobelWeights)
        case "dpCannyWeights": return doubles(p.dpCannyWeights)
        case "chainStairSteps": return p.chainStairSteps ? "true" : "false"
        default: return ""
        }
    }

    /// `choice` (name -> canonical text) laid over the defaults.
    static func params(_ choice: [String: String]) -> CombinedHorizonDetector.Params {
        var p = CombinedHorizonDetector.Params()
        func ints(_ s: String) -> [Int] { s.split(separator: ";").compactMap { Int($0) } }
        func doubles(_ s: String) -> [Double] { s.split(separator: ";").compactMap { Double($0) } }
        for (name, v) in choice {
            switch name {
            case "baseWorkingSize": p.baseWorkingSize = Int(v) ?? p.baseWorkingSize
            case "brushRadii": p.brushRadii = ints(v)
            case "rwBeta": p.rwBeta = Double(v) ?? p.rwBeta
            case "outlierThreshold": p.outlierThreshold = Int(v) ?? p.outlierThreshold
            case "sioxBandTopFraction": p.sioxBandTopFraction = Double(v) ?? p.sioxBandTopFraction
            case "sioxBandBottomFraction": p.sioxBandBottomFraction = Double(v) ?? p.sioxBandBottomFraction
            case "searchTopFraction": p.searchTopFraction = Double(v) ?? p.searchTopFraction
            case "searchBottomFraction": p.searchBottomFraction = Double(v) ?? p.searchBottomFraction
            case "dpLambdas": p.dpLambdas = doubles(v)
            case "dpSobelWeights": p.dpSobelWeights = doubles(v)
            case "dpCannyWeights": p.dpCannyWeights = doubles(v)
            case "chainStairSteps": p.chainStairSteps = v == "true"
            default: break
            }
        }
        return p
    }

    /// `name=v1,v2,...` specs.  Every name and value is checked here, before any evaluation.
    /// The default value is always a candidate, first.
    static func parse(_ specs: [String]) throws -> [TuneParam] {
        var out: [TuneParam] = []
        for spec in specs {
            guard let eq = spec.firstIndex(of: "=") else {
                throw CorpusError("--param '\(spec)' is not name=v1,v2,...")
            }
            let name = String(spec[..<eq]).trimmingCharacters(in: .whitespaces)
            let list = String(spec[spec.index(after: eq)...])
            _ = try canonical(name, value(name, of: CombinedHorizonDetector.Params()))
            guard !out.contains(where: { $0.name == name }) else {
                throw CorpusError("--param \(name) given twice")
            }
            var values = [value(name, of: CombinedHorizonDetector.Params())]
            for item in list.split(separator: ",", omittingEmptySubsequences: false) {
                let c = try canonical(name, String(item))
                if !values.contains(c) { values.append(c) }
            }
            out.append(TuneParam(name: name, values: values))
        }
        return out
    }
}

// MARK: - Report

struct TuneFold: Codable, Sendable, Equatable {
    var heldOut: String
    var trainGroups: [String]
    /// name -> canonical value, for every searched parameter.
    var chosen: [String: String]
    var defaultMetrics: Metrics
    var tunedMetrics: Metrics
    var defaultCost: Double
    var tunedCost: Double
    var trainDefaultCost: Double
    var trainTunedCost: Double

    /// Positive = the tuned values did better on the held-out group.
    var improvement: Double { defaultCost - tunedCost }

    enum CodingKeys: String, CodingKey {
        case chosen
        case heldOut = "held_out"
        case trainGroups = "train_groups"
        case defaultMetrics = "default_metrics"
        case tunedMetrics = "tuned_metrics"
        case defaultCost = "default_cost"
        case tunedCost = "tuned_cost"
        case trainDefaultCost = "train_default_cost"
        case trainTunedCost = "train_tuned_cost"
    }
}

struct TuneOverall: Codable, Sendable, Equatable {
    var folds: Int
    var meanDefaultCost: Double
    var meanTunedCost: Double
    /// Mean over folds of default - tuned held-out cost; positive = tuned is better.
    var meanImprovement: Double
    var foldsWorse: Int
    var foldsWorseOver10Pct: Int

    enum CodingKeys: String, CodingKey {
        case folds
        case meanDefaultCost = "mean_default_cost"
        case meanTunedCost = "mean_tuned_cost"
        case meanImprovement = "mean_improvement"
        case foldsWorse = "folds_worse"
        case foldsWorseOver10Pct = "folds_worse_over_10pct"
    }
}

struct TuneReport: Codable, Sendable, Equatable {
    var schema = 1
    var starSHA: String
    var manifestSHA256: String
    var objective = "mean over samples of mean_error_pct + 0.25 * p95_error_pct (per-frame path)"
    var rounds: Int
    var searched: [String: [String]]
    var folds: [TuneFold]
    var overall: TuneOverall

    enum CodingKeys: String, CodingKey {
        case schema, objective, rounds, searched, folds, overall
        case starSHA = "star_sha"
        case manifestSHA256 = "manifest_sha256"
    }
}

// MARK: - Tuner

struct CorpusTuner: Sendable {
    /// The detectors for one candidate parameter set.
    var detectors: @Sendable (CombinedHorizonDetector.Params) -> HorizonDetectors = { params in
        var d = HorizonDetectors.star
        d.perFrame = { try await CombinedHorizonDetector.detectAtWorkingSize(image: $0, params: params).image }
        return d
    }
    var full = false
    var jobs = 4
    var rounds = 2

    static func cost(_ m: Metrics) -> Double {
        if let e = m["mean_error_pct"] { return e + 0.25 * (m["p95_error_pct"] ?? e) }
        return (m["sky_miss_pct"] ?? 0) + (m["ground_leak_pct"] ?? 0)
    }

    /// One sample's per-frame result: `cost` and each metric are frame-weighted means over its
    /// rows (one per precision), a metric over the rows that have it.
    struct Score: Sendable {
        let cost: Double
        let metrics: Metrics

        init(_ rows: [EvalSampleRow]) {
            func weighted(_ values: [(Double, Int)]) -> Double {
                values.reduce(0) { $0 + $1.0 * Double($1.1) } / Double(values.reduce(0) { $0 + $1.1 })
            }
            if rows.count == 1 {
                cost = CorpusTuner.cost(rows[0].metrics)
                metrics = rows[0].metrics
                return
            }
            cost = weighted(rows.map { (CorpusTuner.cost($0.metrics), $0.frameCount) })
            metrics = Dictionary(uniqueKeysWithValues: Set(rows.flatMap(\.metrics.keys)).map { key in
                (key, weighted(rows.compactMap { row in row.metrics[key].map { ($0, row.frameCount) } }))
            })
        }
    }

    /// Tunes and writes `tune.json` and `tune.md` into `outDir`.
    @discardableResult
    func run(root: String, manifestPath: String, specs: [String], outDir: String, starSHA: String,
             progress: @Sendable (String) -> Void = { _ in }) async throws -> TuneReport {
        // Everything that can be wrong with the request is found before the first evaluation.
        let space = try TuneSpace.parse(specs.isEmpty ? TuneSpace.defaultSpecs : specs)
        guard rounds >= 1 else { throw CorpusError("--rounds must be at least 1") }
        var samples = try CorpusLoader.load(root: root, manifestPath: manifestPath)
        let manifestSHA = try CorpusLoader.sha256Hex(path: manifestPath)
        samples = samples.filter { $0.split == "dev" }
        let groups = Set(samples.map(\.sceneGroup)).sorted()
        guard groups.count >= 2 else {
            throw CorpusError("Leave-one-group-out needs at least 2 dev scene groups, found \(groups.count)")
        }

        // Per candidate (canonical choice), each dev sample's score.
        var cache: [String: [String: Score]] = [:]
        func key(_ choice: [String: String]) -> String {
            choice.keys.sorted().map { "\($0)=\(choice[$0]!)" }.joined(separator: "|")
        }
        func scores(_ choice: [String: String]) async throws -> [String: Score] {
            let k = key(choice)
            if let hit = cache[k] { return hit }
            progress("evaluating \(k.isEmpty ? "defaults" : k)")
            var evaluator = CorpusEvaluator(detectors: detectors(TuneSpace.params(choice)), full: full, jobs: jobs)
            evaluator.cacheDir = nil
            var out: [String: Score] = [:]
            for s in samples { out[s.id] = Score(try await evaluator.evaluatePerFrame(s)) }
            cache[k] = out
            return out
        }
        func mean(_ table: [String: Score], _ ids: [String]) -> Double {
            ids.map { table[$0]!.cost }.reduce(0, +) / Double(ids.count)
        }

        let defaults = Dictionary(uniqueKeysWithValues: space.map {
            ($0.name, TuneSpace.value($0.name, of: CombinedHorizonDetector.Params())) })
        var folds: [TuneFold] = []
        for g in groups {
            progress("fold: holding out \(g)")
            let train = samples.filter { $0.sceneGroup != g }.map(\.id)
            let test = samples.filter { $0.sceneGroup == g }.map(\.id)
            var current = defaults
            var best = mean(try await scores(current), train)
            for _ in 0..<rounds {
                var changed = false
                for p in space {
                    for v in p.values where v != current[p.name] {
                        var trial = current
                        trial[p.name] = v
                        let c = mean(try await scores(trial), train)
                        if c < best { best = c; current = trial; changed = true }
                    }
                }
                if !changed { break }
            }
            let tuned = try await scores(current)
            let base = try await scores(defaults)
            folds.append(TuneFold(
                heldOut: g, trainGroups: groups.filter { $0 != g }, chosen: current,
                defaultMetrics: CorpusScoring.mean(test.map { base[$0]!.metrics }),
                tunedMetrics: CorpusScoring.mean(test.map { tuned[$0]!.metrics }),
                defaultCost: mean(base, test), tunedCost: mean(tuned, test),
                trainDefaultCost: mean(base, train), trainTunedCost: best))
        }

        let n = Double(folds.count)
        let overall = TuneOverall(
            folds: folds.count,
            meanDefaultCost: folds.map(\.defaultCost).reduce(0, +) / n,
            meanTunedCost: folds.map(\.tunedCost).reduce(0, +) / n,
            meanImprovement: folds.map(\.improvement).reduce(0, +) / n,
            foldsWorse: folds.filter { $0.tunedCost > $0.defaultCost }.count,
            foldsWorseOver10Pct: folds.filter { $0.tunedCost > $0.defaultCost * 1.1 }.count)
        let report = TuneReport(
            starSHA: starSHA, manifestSHA256: manifestSHA, rounds: rounds,
            searched: Dictionary(uniqueKeysWithValues: space.map { ($0.name, $0.values) }),
            folds: folds, overall: overall)

        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(
            to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("tune.json")), options: .atomic)
        try Self.markdown(report).write(
            toFile: (outDir as NSString).appendingPathComponent("tune.md"), atomically: true, encoding: .utf8)
        return report
    }

    static func markdown(_ r: TuneReport) -> String {
        func f(_ x: Double) -> String { String(format: "%.3f", x) }
        var lines = [
            "# Horizon corpus tuning (leave one scene group out)",
            "",
            "- star: `\(r.starSHA)`",
            "- manifest sha256: `\(r.manifestSHA256)`",
            "- objective: \(r.objective)",
            "- rounds: \(r.rounds)",
            "- searched: " + r.searched.keys.sorted()
                .map { "\($0) in {\(r.searched[$0]!.joined(separator: ", "))}" }.joined(separator: "; "),
            "",
            "## Folds",
            "",
            "| held out | chosen | default cost | tuned cost | improvement | default mean_error_pct | tuned mean_error_pct |",
            "|---|---|---|---|---|---|---|",
        ]
        for fold in r.folds {
            let chosen = fold.chosen.keys.sorted().map { "\($0)=\(fold.chosen[$0]!)" }.joined(separator: " ")
            lines.append("| \(fold.heldOut) | \(chosen) | \(f(fold.defaultCost)) | \(f(fold.tunedCost)) | "
                + "\(f(fold.improvement)) | \(f(fold.defaultMetrics["mean_error_pct"] ?? .nan)) | "
                + "\(f(fold.tunedMetrics["mean_error_pct"] ?? .nan)) |")
        }
        let o = r.overall
        lines += [
            "",
            "## Overall",
            "",
            "- folds: \(o.folds)",
            "- mean held-out cost, default: \(f(o.meanDefaultCost)); tuned: \(f(o.meanTunedCost))",
            "- mean held-out improvement: \(f(o.meanImprovement)) (positive = tuned is better)",
            "- folds made worse: \(o.foldsWorse); more than 10% worse: \(o.foldsWorseOver10Pct)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Subcommand

struct CorpusTune: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "corpus-tune",
        abstract: "Tune CombinedHorizonDetector.Params on the dev corpus, one scene group held out at a time"
    )

    @Option(name: .long, help: "Only dev is allowed: holdout is never used for tuning")
    var split: SplitChoice = .dev

    @Option(name: .long, help: "name=v1,v2,... (repeatable; arrays use ';': brushRadii=40;80;160,80;160). Default: rwBeta, outlierThreshold, brushRadii")
    var param: [String] = []

    @Option(name: .long, help: "Coordinate-descent rounds")
    var rounds: Int = 2

    @Flag(name: .long, help: "Use the original frames")
    var full = false

    @Option(name: .long, help: "Output directory")
    var out: String = "corpus-tune-out"

    @Option(name: .shortAndLong, help: "Frames processed at once")
    var jobs: Int = 4

    @Option(name: .long, help: "Corpus root (default: $STAR_HORIZON_CORPUS, else /mammoth/star_horizon_test_data)")
    var corpusRoot: String?

    @Option(name: .long, help: "Manifest (default: horizon_test_bench/corpus/manifest.json)")
    var manifest: String?

    func validate() throws {
        if split != .dev { throw ValidationError("corpus-tune uses the dev split only; holdout is never tuned on") }
        if jobs < 1 { throw ValidationError("--jobs must be at least 1") }
        if rounds < 1 { throw ValidationError("--rounds must be at least 1") }
    }

    mutating func run() async throws {
        var tuner = CorpusTuner()
        tuner.full = full
        tuner.jobs = jobs
        tuner.rounds = rounds
        let report = try await tuner.run(
            root: CorpusLoader.resolveRoot(option: corpusRoot),
            manifestPath: manifest ?? CorpusLoader.defaultManifestPath,
            specs: param, outDir: out, starSHA: try CorpusEvaluator.starSHA(),
            progress: { print($0); fflush(stdout) })
        print(CorpusTuner.markdown(report))
        print("Written to \(out)")
    }
}
