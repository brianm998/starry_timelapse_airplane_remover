import Foundation
import logging

/// What `registerOutlierClassifiers` chose.
public enum OutlierClassifierChoice: Sendable, Equatable {
    /// The table-driven models, named by the model of each tree type.
    case table(all: String, isolated: String)
    /// The generated forests, and why.
    case legacy(reason: String)

    /// The line every client logs, so the wording is the same everywhere.
    public var logLine: String {
        switch self {
        case .table(let a, let i): return "outlier classifiers: table models \(a), \(i)"
        case .legacy(let r): return "outlier classifiers: generated forests (\(r))"
        }
    }
}

/// Registers the outlier classifiers for both tree types.  The table models are used when both
/// ship and `STAR_CLASSIFIER` is not `legacy`; otherwise the generated forests passed in by the
/// client (StarCore cannot import StarDecisionTrees).  Models are loaded once, here.
@discardableResult
public func registerOutlierClassifiers(
  legacyAll: @escaping @Sendable () -> any OutlierGroupClassifier,
  legacyIsolated: @escaping @Sendable () -> any OutlierGroupClassifier,
  environment: [String: String] = ProcessInfo.processInfo.environment,
  models: (TreeType) -> TableForestModel? = { TableForestModel.bundled(for: $0) },
  registry: Classifier = currentClassifier) async -> OutlierClassifierChoice
{
    let choice: OutlierClassifierChoice
    var allModel: TableForestModel?
    var isolatedModel: TableForestModel?
    if environment["STAR_CLASSIFIER"]?.lowercased() == "legacy" {
        choice = .legacy(reason: "STAR_CLASSIFIER=legacy")
    } else {
        allModel = models(.all)
        isolatedModel = models(.isolated)
        if let a = allModel, let i = isolatedModel {
            choice = .table(all: a.name, isolated: i.name)
        } else {
            var missing: [String] = []
            if allModel == nil { missing.append("all") }
            if isolatedModel == nil { missing.append("isolated") }
            choice = .legacy(reason: "no model for \(missing.joined(separator: ", "))")
        }
    }
    if case .table = choice, let a = allModel, let i = isolatedModel {
        await registry.set(for: .all) { TableForestClassifier(model: a) }
        await registry.set(for: .isolated) { TableForestClassifier(model: i) }
    } else {
        await registry.set(for: .all, classifier: legacyAll)
        await registry.set(for: .isolated, classifier: legacyIsolated)
    }
    Log.i(choice.logLine)
    return choice
}
