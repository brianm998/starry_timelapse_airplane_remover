import XCTest
@testable import StarCore

private struct LegacyStub: NamedOutlierGroupClassifier {
    init() {}
    var type: ClassifierType { .tree(DecisionTreeParams(name: "legacy", inputSequences: [], positiveTrainingSize: 0, negativeTrainingSize: 0, decisionTypes: [], decisionSplitTypes: [], maxDepth: nil)) }
    var name: String { "legacy" }
    func classification(of group: ClassifiableOutlierGroup) async -> Double { 0.625 }
    func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double { 0.625 }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}

final class OutlierClassifierRegistrationTests: XCTestCase {
    func testChoiceLogLine() {
        XCTAssertEqual(OutlierClassifierChoice.legacy(reason: "STAR_CLASSIFIER=legacy").logLine,
                       "outlier classifiers: generated forests (STAR_CLASSIFIER=legacy)")
        XCTAssertEqual(OutlierClassifierChoice.table(all: "a", isolated: "i").logLine,
                       "outlier classifiers: table models a, i")
    }

    private func allModel() throws -> TableForestModel {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("decision_tree_generator/trainer/fixtures/synthetic_all.json")
        return try TableForestModel(data: try Data(contentsOf: url))
    }

    private func isolatedModel() throws -> TableForestModel {
        try TableForestModel(
          name: "small isolated", treeType: "isolated", features: ["width", "height"],
          decisionThreshold: 0.6, trashThreshold: 0.3,
          trees: [TableForestTree(feature: [0], threshold: [1.0], left: [-1], right: [-2], value: [-1, 1])])
    }

    private func loader(_ counter: CallCounter, all: TableForestModel?, isolated: TableForestModel?)
      -> (TreeType) -> TableForestModel?
    {
        { type in
            counter.bump()
            return type == .all ? all : isolated
        }
    }

    func testBothModelsRegistersTheTableClassifiers() async throws {
        let all = try allModel(), iso = try isolatedModel()
        let registry = Classifier()
        let choice = await registerOutlierClassifiers(
          legacyAll: { LegacyStub() }, legacyIsolated: { LegacyStub() }, environment: [:],
          models: loader(CallCounter(), all: all, isolated: iso), registry: registry)
        XCTAssertEqual(choice, .table(all: all.name, isolated: iso.name))
        let a = await registry.get(for: .all) as? TableForestClassifier
        let i = await registry.get(for: .isolated) as? TableForestClassifier
        XCTAssertEqual(a?.model, all)
        XCTAssertEqual(i?.model, iso)
    }

    func testTheEnvironmentKeepsTheLegacyForests() async throws {
        let registry = Classifier()
        let choice = await registerOutlierClassifiers(
          legacyAll: { LegacyStub() }, legacyIsolated: { LegacyStub() },
          environment: ["STAR_CLASSIFIER": "legacy"],
          models: loader(CallCounter(), all: try allModel(), isolated: try isolatedModel()), registry: registry)
        guard case .legacy = choice else { return XCTFail("\(choice)") }
        let a = await registry.get(for: .all)
        let i = await registry.get(for: .isolated)
        XCTAssertTrue(a is LegacyStub)
        XCTAssertTrue(i is LegacyStub)
    }

    func testAMissingModelFallsBackForBoth() async throws {
        for (all, iso) in [(try allModel(), nil), (nil, try isolatedModel())] as [(TableForestModel?, TableForestModel?)] {
            let registry = Classifier()
            let choice = await registerOutlierClassifiers(
              legacyAll: { LegacyStub() }, legacyIsolated: { LegacyStub() }, environment: [:],
              models: loader(CallCounter(), all: all, isolated: iso), registry: registry)
            guard case .legacy = choice else { return XCTFail("\(choice)") }
            let a = await registry.get(for: .all)
            let i = await registry.get(for: .isolated)
            XCTAssertTrue(a is LegacyStub)
            XCTAssertTrue(i is LegacyStub)
        }
    }

    func testModelsAreLoadedOnce() async throws {
        let counter = CallCounter()
        let registry = Classifier()
        await registerOutlierClassifiers(
          legacyAll: { LegacyStub() }, legacyIsolated: { LegacyStub() }, environment: [:],
          models: loader(counter, all: try allModel(), isolated: try isolatedModel()), registry: registry)
        let afterRegister = counter.count
        XCTAssertEqual(afterRegister, 2)
        for _ in 0..<5 {
            _ = await registry.get(for: .all)
            _ = await registry.get(for: .isolated)
        }
        XCTAssertEqual(counter.count, afterRegister)
    }

    func testWithoutModelsTheLegacyClosureIsUsedUnchanged() async throws {
        let registry = Classifier()
        await registerOutlierClassifiers(
          legacyAll: { LegacyStub() }, legacyIsolated: { LegacyStub() }, environment: [:],
          models: { _ in nil }, registry: registry)
        let c = await registry.get(for: .all)
        let value = await c?.classification(of: [.width], and: [3])
        XCTAssertEqual(value, 0.625)
    }
}
