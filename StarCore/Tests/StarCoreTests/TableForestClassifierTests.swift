import XCTest
import Foundation
@testable import StarCore

final class TableForestClassifierTests: XCTestCase {

    private static let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    private static let fixtures = repoRoot.appendingPathComponent("decision_tree_generator/trainer/fixtures")

    private func fixtureModel() throws -> TableForestModel {
        try TableForestModel(data: Data(contentsOf: Self.fixtures.appendingPathComponent("synthetic_all.json")))
    }

    private func oneSplit(threshold: Double = 0, low: Double = -1, high: Double = 1,
                          thresholds: (Double, Double) = (0.1, 0.5)) throws -> TableForestModel {
        try TableForestModel(
          name: "t", treeType: "all", features: ["size"],
          decisionThreshold: thresholds.1, trashThreshold: thresholds.0,
          trees: [TableForestTree(feature: [0], threshold: [threshold], left: [-1], right: [-2],
                                  value: [low, high])])
    }

    func testFixtureRowsMatchTheTrainer() throws {
        let model = try fixtureModel()
        let classifier = TableForestClassifier(model: model)
        let parity = try JSONSerialization.jsonObject(
          with: Data(contentsOf: Self.fixtures.appendingPathComponent("synthetic_all_parity.json"))) as! [String: Any]
        let rows = parity["rows"] as! [[Double]]
        let raw = parity["raw"] as! [Double]
        let prob = parity["probability"] as! [Double]
        let score = parity["score"] as! [Double]
        XCTAssertFalse(rows.isEmpty)
        let cases = OutlierGroupFeature.allCases
        for (i, row) in rows.enumerated() {
            // the fixture predates the resolution independent features, which follow these
            XCTAssertEqual(row.count, 35)
            let byFeature = Dictionary(uniqueKeysWithValues: zip(cases, row))
            let vector = model.featureCases.map { byFeature[$0] ?? 0 }
            XCTAssertEqual(classifier.rawScore(vector), raw[i], accuracy: 1e-9, "raw row \(i)")
            XCTAssertEqual(classifier.probability(vector), prob[i], accuracy: 1e-9, "probability row \(i)")
            XCTAssertEqual(classifier.score(vector), score[i], accuracy: 1e-9, "score row \(i)")
        }
    }

    private final class Stub: ClassifiableOutlierGroup, @unchecked Sendable {
        let values: [OutlierGroupFeature: Double]
        private let lock = NSLock()
        private var asked: [OutlierGroupFeature: Int] = [:]
        init(_ values: [OutlierGroupFeature: Double]) { self.values = values }
        var counts: [OutlierGroupFeature: Int] { lock.lock(); defer { lock.unlock() }; return asked }
        func decisionTreeValue(for type: OutlierGroupFeature) -> Double { values[type] ?? 0 }
        private func record(_ type: OutlierGroupFeature) {
            lock.lock(); defer { lock.unlock() }
            asked[type, default: 0] += 1
        }
        func decisionTreeValueAsync(for type: OutlierGroupFeature) async -> Double {
            record(type)
            return values[type] ?? 0
        }
    }

    func testAGroupIsAskedForEachFeatureOnce() async throws {
        let model = try fixtureModel()
        let classifier = TableForestClassifier(model: model)
        let values: [OutlierGroupFeature: Double] = [.width: 0.3, .minX: -0.7,
                                                     .averagebrightness: 1.2, .medianLineVariance: 0.1]
        let stub = Stub(values)
        let fromGroup = await classifier.classification(of: stub)
        let fromVector = classifier.score(model.featureCases.map { values[$0] ?? 0 })
        XCTAssertEqual(fromGroup, fromVector, accuracy: 1e-12)
        XCTAssertEqual(Set(stub.counts.keys), Set(model.featureCases))
        XCTAssertTrue(stub.counts.values.allSatisfy { $0 == 1 })
        let parallel = await classifier.classification(of: Array(values.keys), and: Array(values.values))
        XCTAssertEqual(parallel, fromVector, accuracy: 1e-12)
        let missing = await classifier.classification(of: [], and: [])
        XCTAssertEqual(missing, classifier.score([0, 0, 0, 0]), accuracy: 1e-12)
    }

    /// A tree whose single leaf outputs `raw` gives probability `p` = sigmoid(raw).
    private func scoreAt(p: Double, trash: Double = 0.1, decision: Double = 0.5) throws -> Double {
        let raw = log(p / (1 - p))
        let model = try TableForestModel(
          name: "a", treeType: "all", features: ["size"], decisionThreshold: decision,
          trashThreshold: trash,
          trees: [TableForestTree(feature: [], threshold: [], left: [], right: [], value: [raw])])
        return TableForestClassifier(model: model).score([0])
    }

    func testScoreAnchors() throws {
        XCTAssertEqual(try scoreAt(p: 1e-300), -1, accuracy: 1e-9)
        XCTAssertEqual(try scoreAt(p: 0.1), -0.5, accuracy: 1e-9)
        XCTAssertEqual(try scoreAt(p: 0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(try scoreAt(p: 1 - 1e-12), 1, accuracy: 1e-9)
        // direct formula at p = 0 and p = 1 via a model with extreme raw values
        let low = try oneSplit(low: -800, high: 800)
        let c = TableForestClassifier(model: low)
        XCTAssertEqual(c.score([-1]), -1, accuracy: 1e-12)
        XCTAssertEqual(c.score([1]), 1, accuracy: 1e-12)
    }

    func testInputsAreSanitised() throws {
        let model = try oneSplit(threshold: 0)
        let c = TableForestClassifier(model: model)
        // NaN reads as 0, which is <= 0: left leaf (-1)
        XCTAssertEqual(c.rawScore([.nan]), -1)
        XCTAssertEqual(c.rawScore([.infinity]), 1)
        XCTAssertEqual(c.rawScore([-.infinity]), -1)
        let big = try oneSplit(threshold: 1e30)
        let b = TableForestClassifier(model: big)
        XCTAssertEqual(b.rawScore([1e300]), -1, "clamped to 1e30, which is <= threshold")
        XCTAssertEqual(b.rawScore([.infinity]), -1)
    }

    func testInvalidModelsAreRejected() throws {
        func base() -> [String: Any] {
            ["version": 1, "name": "x", "treeType": "all", "features": ["size", "width"],
             "decisionThreshold": 0.5, "trashThreshold": 0.1,
             "trees": [["feature": [0], "threshold": [0.0], "left": [-1], "right": [-2],
                        "value": [0.0, 1.0]]]]
        }
        func tree(_ mutate: (inout [String: Any]) -> Void) -> [String: Any] {
            var m = base()
            var t = (m["trees"] as! [[String: Any]])[0]
            mutate(&t)
            m["trees"] = [t]
            return m
        }
        func rule(_ m: [String: Any]) -> String? {
            let data = try! JSONSerialization.data(withJSONObject: m)
            do { _ = try TableForestModel(data: data); return nil }
            catch let e as TableForestModelError { return e.rule }
            catch { return "other:\(error)" }
        }
        XCTAssertNil(rule(base()))
        var m = base(); m["version"] = 2; XCTAssertEqual(rule(m), "version")
        m = base(); m["treeType"] = "bogus"; XCTAssertEqual(rule(m), "treeType")
        m = base(); m["features"] = ["size", "nope"]; XCTAssertEqual(rule(m), "feature-name")
        m = base(); m["features"] = ["size", "size"]; XCTAssertEqual(rule(m), "feature-duplicate")
        m = base(); m["treeType"] = "isolated"
        m["features"] = [OutlierGroupFeature.allCases.first { !$0.isUsed(for: .isolated) }!.rawValue]
        XCTAssertEqual(rule(m), "feature-unused")
        for (t, d) in [(0.0, 0.5), (0.5, 0.5), (0.1, 1.0), (0.6, 0.5)] {
            m = base(); m["trashThreshold"] = t; m["decisionThreshold"] = d
            XCTAssertEqual(rule(m), "thresholds", "\(t) \(d)")
        }
        XCTAssertEqual(rule(tree { $0["threshold"] = [0.0, 1.0] }), "node-arrays")
        XCTAssertEqual(rule(tree { $0["feature"] = [2] }), "feature-index")
        XCTAssertEqual(rule(tree { $0["feature"] = [-1] }), "feature-index")
        XCTAssertEqual(rule(tree { $0["left"] = [1] }), "child")
        XCTAssertEqual(rule(tree { $0["right"] = [-3] }), "child")
        // Out-of-range numbers can't go through JSONSerialization (it raises on an
        // infinite Double), so these models are written as JSON text.
        func ruleText(threshold: String = "0.0", value: String = "0.0, 1.0") -> String? {
            let text = """
              {"version": 1, "name": "x", "treeType": "all", "features": ["size", "width"],
               "decisionThreshold": 0.5, "trashThreshold": 0.1,
               "trees": [{"feature": [0], "threshold": [\(threshold)], "left": [-1], "right": [-2],
                          "value": [\(value)]}]}
              """
            do { _ = try TableForestModel(data: Data(text.utf8)); return nil }
            catch let e as TableForestModelError { return e.rule }
            catch { return "other:\(error)" }
        }
        XCTAssertNil(ruleText())
        XCTAssertEqual(ruleText(value: "0.0, 1e999"), "json")
        XCTAssertEqual(ruleText(threshold: "1e999"), "json")
        XCTAssertEqual(rule(tree { $0["feature"] = []; $0["threshold"] = []
                                   $0["left"] = []; $0["right"] = [] }), "leaf-count")
        // non-finite via direct construction
        XCTAssertThrowsError(try TableForestModel(
          name: "x", treeType: "all", features: ["size"], decisionThreshold: 0.5, trashThreshold: 0.1,
          trees: [TableForestTree(feature: [0], threshold: [.nan], left: [-1], right: [-2], value: [0, 1])])) {
            XCTAssertEqual(($0 as? TableForestModelError)?.rule, "finite")
        }
        XCTAssertThrowsError(try TableForestModel(data: Data("not json".utf8)))
    }

    func testATreeWithNoSplit() throws {
        let model = try TableForestModel(
          name: "x", treeType: "all", features: ["size"], decisionThreshold: 0.5, trashThreshold: 0.1,
          trees: [TableForestTree(feature: [], threshold: [], left: [], right: [], value: [0.75])])
        XCTAssertEqual(TableForestClassifier(model: model).rawScore([123]), 0.75)
    }

    func testBundledModelLookup() throws {
        let dir = FileManager.default.temporaryDirectory
          .appendingPathComponent("TableForestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertNil(TableForestModel.bundled(for: .all, lookup: { _, _, _ in nil }))

        var asked: [String] = []
        let good = Self.fixtures.appendingPathComponent("synthetic_all.json")
        let found = TableForestModel.bundled(for: .all, lookup: { name, ext, sub in
            asked.append("\(sub)/\(name).\(ext)"); return good })
        XCTAssertEqual(found?.name, "synthetic all")
        XCTAssertEqual(asked, ["Classifiers/outlier_all.json"])

        let bad = dir.appendingPathComponent("bad.json")
        try Data("{\"version\": 9}".utf8).write(to: bad)
        XCTAssertNil(TableForestModel.bundled(for: .all, lookup: { _, _, _ in bad }))
        // an "all" model found for the isolated slot is not accepted either
        XCTAssertNil(TableForestModel.bundled(for: .isolated, lookup: { _, _, _ in good }))
    }
}
