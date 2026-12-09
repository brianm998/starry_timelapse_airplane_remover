import XCTest
import Foundation
@testable import StarCore

/// The outlier-classifier models star ships, checked against the trainer that wrote them.
///
/// `Resources/Classifiers/outlier_<type>.json` is data: nothing compiles it, so a model that the
/// validator rejects, or that the evaluator scores differently from LightGBM, would otherwise
/// only show up as worse removals.  The trainer writes a parity file beside each model (rows, and
/// LightGBM's own raw score, probability and score for them); those are checked in under
/// `decision_tree_generator/trainer/models/` and replayed here.
final class ShippedClassifierModelsTests: XCTestCase {

    private static let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    private static let shipped = repoRoot
      .appendingPathComponent("StarCore/Sources/StarCore/Resources/Classifiers")
    private static let parity = repoRoot.appendingPathComponent("decision_tree_generator/trainer/models")

    private func shippedURL(_ type: TreeType) -> URL {
        Self.shipped.appendingPathComponent("outlier_\(type.rawValue).json")
    }

    private func skipUnlessModelsShip() throws {
        let present = TreeType.allCases.filter { FileManager.default.fileExists(atPath: shippedURL($0).path) }
        try XCTSkipIf(present.isEmpty, "no classifier model ships yet")
        XCTAssertEqual(present.count, TreeType.allCases.count,
                       "a model ships for \(present.map(\.rawValue)) only; star uses the table models "
                       + "only when every tree type has one")
    }

    /// The trainer writes NaN and the infinities as strings, since JSON has no literal for them.
    private func number(_ any: Any) -> Double? {
        if let d = any as? Double { return d }
        if let n = any as? NSNumber { return n.doubleValue }
        switch any as? String {
        case "nan": return .nan
        case "inf": return .infinity
        case "-inf": return -.infinity
        default: return nil
        }
    }

    func testEveryShippedModelIsValidAndOfItsTreeType() throws {
        try skipUnlessModelsShip()
        for type in TreeType.allCases {
            let model = try TableForestModel(data: Data(contentsOf: shippedURL(type)))
            XCTAssertEqual(model.type, type)
            XCTAssertFalse(model.trees.isEmpty)
        }
    }

    func testShippedModelsScoreTheirParityRowsAsTheTrainerDid() throws {
        try skipUnlessModelsShip()
        let cases = OutlierGroupFeature.allCases
        for type in TreeType.allCases {
            let model = try TableForestModel(data: Data(contentsOf: shippedURL(type)))
            let classifier = TableForestClassifier(model: model)
            let url = Self.parity.appendingPathComponent("outlier_\(type.rawValue)_parity.json")
            let doc = try XCTUnwrap(
              try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              "no parity file for the shipped \(type.rawValue) model at \(url.path)")
            let rows = try XCTUnwrap(doc["rows"] as? [[Any]])
            let raw = try XCTUnwrap(doc["raw"] as? [Double])
            let prob = try XCTUnwrap(doc["probability"] as? [Double])
            let score = try XCTUnwrap(doc["score"] as? [Double])
            XCTAssertGreaterThanOrEqual(rows.count, 100)
            XCTAssertEqual(raw.count, rows.count)
            for (i, anyRow) in rows.enumerated() {
                let row = try anyRow.map { try XCTUnwrap(number($0), "row \(i) holds \($0)") }
                XCTAssertEqual(row.count, cases.count)
                let byFeature = Dictionary(uniqueKeysWithValues: zip(cases, row))
                let vector = model.featureCases.map { byFeature[$0] ?? 0 }
                XCTAssertEqual(classifier.rawScore(vector), raw[i], accuracy: 1e-9,
                               "\(type.rawValue) raw, row \(i)")
                XCTAssertEqual(classifier.probability(vector), prob[i], accuracy: 1e-9,
                               "\(type.rawValue) probability, row \(i)")
                XCTAssertEqual(classifier.score(vector), score[i], accuracy: 1e-9,
                               "\(type.rawValue) score, row \(i)")
            }
        }
    }

    /// The copy the package ships is the one star loads: found through `StarResources`, valid, and
    /// the same model as the source file.
    func testTheBundledLookupFindsTheShippedModels() throws {
        try skipUnlessModelsShip()
        for type in TreeType.allCases {
            let bundled = try XCTUnwrap(TableForestModel.bundled(for: type),
                                        "the \(type.rawValue) model is in the source tree but not in the bundle")
            let source = try TableForestModel(data: Data(contentsOf: shippedURL(type)))
            XCTAssertEqual(bundled.name, source.name)
            XCTAssertEqual(bundled.trees.count, source.trees.count)
            XCTAssertEqual(bundled.decisionThreshold, source.decisionThreshold)
        }
    }
}
