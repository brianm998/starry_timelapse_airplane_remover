import Foundation
import logging

/// A failed validation of a model file; `rule` names what was broken.
public struct TableForestModelError: Error, CustomStringConvertible, Equatable {
    public let rule: String
    public let detail: String
    public var description: String { "\(rule): \(detail)" }
}

/// One tree in flat arrays. A child `c >= 0` is a node, `c < 0` is leaf `~c`.
public struct TableForestTree: Codable, Sendable, Equatable {
    public let feature: [Int]
    public let threshold: [Double]
    public let left: [Int]
    public let right: [Int]
    public let value: [Double]

    public init(feature: [Int], threshold: [Double], left: [Int], right: [Int], value: [Double]) {
        self.feature = feature
        self.threshold = threshold
        self.left = left
        self.right = right
        self.value = value
    }

    /// The tree's output for a sanitised input vector (indexed like the model's features).
    func evaluate(_ x: [Double]) -> Double {
        if feature.isEmpty { return value.first ?? 0 }
        var node = 0
        // bound the walk so a malformed model cannot loop
        for _ in 0..<feature.count {
            let child = x[feature[node]] <= threshold[node] ? left[node] : right[node]
            if child < 0 { return value[~child] }
            node = child
        }
        return 0
    }
}

/// A version 1 gradient-boosted tree model, loaded from JSON.
public struct TableForestModel: Codable, Sendable, Equatable {
    public let version: Int
    public let name: String
    public let treeType: String
    public let features: [String]
    public let decisionThreshold: Double
    public let trashThreshold: Double
    public let trees: [TableForestTree]

    public static let supportedVersion = 1

    public init(data: Data) throws {
        let model: TableForestModel
        do {
            model = try JSONDecoder().decode(TableForestModel.self, from: data)
        } catch {
            throw TableForestModelError(rule: "json", detail: "\(error)")
        }
        try model.validate()
        self = model
    }

    public init(version: Int = 1, name: String, treeType: String, features: [String],
                decisionThreshold: Double, trashThreshold: Double,
                trees: [TableForestTree]) throws {
        self.version = version
        self.name = name
        self.treeType = treeType
        self.features = features
        self.decisionThreshold = decisionThreshold
        self.trashThreshold = trashThreshold
        self.trees = trees
        try validate()
    }

    public var type: TreeType { TreeType(rawValue: treeType) ?? .all }

    /// The model's features as enum cases (valid after validation).
    public var featureCases: [OutlierGroupFeature] {
        features.compactMap { OutlierGroupFeature(rawValue: $0) }
    }

    private func validate() throws {
        func fail(_ rule: String, _ detail: String) -> TableForestModelError {
            TableForestModelError(rule: rule, detail: detail)
        }
        guard version == Self.supportedVersion else {
            throw fail("version", "\(version) is not supported, expected \(Self.supportedVersion)")
        }
        guard let type = TreeType(rawValue: treeType) else {
            throw fail("treeType", "\"\(treeType)\" is not one of \(TreeType.allCases.map(\.rawValue))")
        }
        var seen = Set<String>()
        for name in features {
            guard let feature = OutlierGroupFeature(rawValue: name) else {
                throw fail("feature-name", "\"\(name)\" is not an OutlierGroupFeature")
            }
            guard seen.insert(name).inserted else {
                throw fail("feature-duplicate", "\"\(name)\" is listed twice")
            }
            if !feature.isUsed(for: type) {
                throw fail("feature-unused", "\"\(name)\" is not used by \(type.rawValue) models")
            }
        }
        guard trashThreshold > 0, trashThreshold < decisionThreshold, decisionThreshold < 1 else {
            throw fail("thresholds",
                       "need 0 < trashThreshold (\(trashThreshold)) < decisionThreshold (\(decisionThreshold)) < 1")
        }
        for (t, tree) in trees.enumerated() {
            let n = tree.feature.count
            guard tree.threshold.count == n, tree.left.count == n, tree.right.count == n else {
                throw fail("node-arrays", "tree \(t): feature, threshold, left and right differ in length")
            }
            guard tree.value.allSatisfy(\.isFinite), tree.threshold.allSatisfy(\.isFinite) else {
                throw fail("finite", "tree \(t): a threshold or value is not finite")
            }
            if n == 0 {
                guard tree.value.count == 1 else {
                    throw fail("leaf-count", "tree \(t): a tree with no split needs exactly one value")
                }
                continue
            }
            for i in 0..<n {
                guard tree.feature[i] >= 0, tree.feature[i] < features.count else {
                    throw fail("feature-index", "tree \(t) node \(i): feature index \(tree.feature[i]) out of range")
                }
                for child in [tree.left[i], tree.right[i]] {
                    if child >= 0 {
                        guard child < n else {
                            throw fail("child", "tree \(t) node \(i): node \(child) does not exist")
                        }
                    } else {
                        guard ~child < tree.value.count else {
                            throw fail("child", "tree \(t) node \(i): leaf \(~child) does not exist")
                        }
                    }
                }
            }
        }
    }

    /// The model shipped for a tree type, or nil when none ships (silently) or it is invalid (logged).
    public static func bundled(
      for type: TreeType,
      lookup: (_ name: String, _ ext: String, _ subdirectory: String) -> URL? = {
          StarResources.url(forResource: $0, withExtension: $1, subdirectory: $2)
      }) -> TableForestModel?
    {
        guard let url = lookup("outlier_\(type.rawValue)", "json", "Classifiers") else { return nil }
        do {
            let model = try TableForestModel(data: try Data(contentsOf: url))
            guard model.type == type else {
                throw TableForestModelError(rule: "treeType",
                                            detail: "\(url.lastPathComponent) holds a \(model.treeType) model")
            }
            return model
        } catch {
            Log.e("invalid classifier model \(url.path): \(error)")
            return nil
        }
    }
}

/// Classifies a blob by evaluating a ``TableForestModel``.
public struct TableForestClassifier: OutlierGroupClassifier {
    public let model: TableForestModel
    private let cases: [OutlierGroupFeature]

    public init(model: TableForestModel) {
        self.model = model
        self.cases = model.featureCases
    }

    /// Whether classifying a group asks for its sky persistence, which is worth working out for a
    /// whole frame's groups at once.
    var usesSkyPersistence: Bool {
        cases.contains { $0 == .skyPersistence || $0 == .skyPersistenceFraction }
    }

    static func sanitise(_ v: Double) -> Double {
        if v.isNaN { return 0 }
        return min(1e30, max(-1e30, v))
    }

    /// Sum of the trees' outputs; `vector` is indexed like `model.features`.
    public func rawScore(_ vector: [Double]) -> Double {
        var x = vector.map(Self.sanitise)
        if x.count < cases.count { x += Array(repeating: 0, count: cases.count - x.count) }
        var sum = 0.0
        for tree in model.trees { sum += tree.evaluate(x) }
        return sum
    }

    public func probability(_ vector: [Double]) -> Double {
        1 / (1 + exp(-rawScore(vector)))
    }

    public func score(_ vector: [Double]) -> Double {
        let p = probability(vector)
        let t = model.trashThreshold, d = model.decisionThreshold
        if p <= t { return -1 + 0.5 * p / t }
        if p <= d { return -0.5 + 0.5 * (p - t) / (d - t) }
        return (p - d) / (1 - d)
    }

    public func classification(of group: ClassifiableOutlierGroup) async -> Double {
        var vector: [Double] = []
        vector.reserveCapacity(cases.count)
        for feature in cases { vector.append(await group.decisionTreeValueAsync(for: feature)) }
        return score(vector)
    }

    public func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double {
        var lookup: [OutlierGroupFeature: Double] = [:]
        for (f, v) in zip(features, values) { lookup[f] = v }
        return score(cases.map { lookup[$0] ?? 0 })
    }
}
