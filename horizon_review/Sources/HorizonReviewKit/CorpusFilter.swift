// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A property the corpus can be narrowed by.
public enum CorpusFacet: String, CaseIterable, Identifiable, Codable, Sendable {
  case camera, resolution, kind, format, bitDepth, precision, tags, split, sceneGroup

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .camera: "Camera"
    case .resolution: "Resolution"
    case .kind: "Kind"
    case .format: "Format"
    case .bitDepth: "Bit depth"
    case .precision: "Precision"
    case .tags: "Tags"
    case .split: "Split"
    case .sceneGroup: "Scene group"
    }
  }

  /// Every chosen tag is needed; the values of the others are alternatives.
  var needsAll: Bool { self == .tags }

  func values(of sample: CorpusSample) -> [String] {
    switch self {
    case .camera: [sample.cameraName]
    case .resolution: [sample.resolutionName]
    case .kind: [sample.kindName]
    case .format: [sample.formatName]
    case .bitDepth: [sample.bitDepthName]
    case .precision: [sample.precisionName]
    case .tags: sample.tags
    case .split: [sample.splitName]
    case .sceneGroup: [sample.sceneGroupName]
    }
  }
}

public struct FacetValue: Identifiable, Equatable, Sendable {
  public let value: String
  /// How many samples it would give under the other filters.
  public let count: Int
  public let isChosen: Bool

  public var id: String { value }
}

/// What the corpus is narrowed by: search words, facet values and a range of days.
public struct CorpusFilter: Equatable, Codable, Sendable {
  public var search = ""
  public var chosen: [CorpusFacet: Set<String>] = [:]
  /// `yyyy-MM-dd`, both ends included.
  public var from: String?
  public var to: String?

  public init(search: String = "", chosen: [CorpusFacet: Set<String>] = [:], from: String? = nil, to: String? = nil) {
    self.search = search
    self.chosen = chosen
    self.from = from
    self.to = to
  }

  public var isActive: Bool {
    !words.isEmpty || chosen.values.contains { !$0.isEmpty } || from != nil || to != nil
  }

  public mutating func toggle(_ value: String, in facet: CorpusFacet) {
    var values = chosen[facet] ?? []
    if values.remove(value) == nil { values.insert(value) }
    chosen[facet] = values.isEmpty ? nil : values
  }

  static func folded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }

  private var words: [String] {
    Self.folded(search).split(whereSeparator: \.isWhitespace).map(String.init)
  }

  public func results(_ samples: [CorpusSample]) -> [CorpusSample] {
    let words = words
    return samples.filter { sample in
      matchesTextAndDate(sample, words: words) && CorpusFacet.allCases.allSatisfy { matches(sample, $0) }
    }
  }

  /// Each facet's values, those of the whole corpus and any chosen one it no longer has (so it can be
  /// unchosen), with the number of samples each would give.
  public func facets(_ samples: [CorpusSample]) -> [CorpusFacet: [FacetValue]] {
    let words = words
    var counts: [CorpusFacet: [String: Int]] = [:]
    var sizes: [String: Int] = [:]
    for facet in CorpusFacet.allCases {
      counts[facet] = Dictionary(uniqueKeysWithValues: (chosen[facet] ?? []).map { ($0, 0) })
    }
    for sample in samples {
      let passes = matchesTextAndDate(sample, words: words)
      let failing = CorpusFacet.allCases.filter { !matches(sample, $0) }
      sizes[sample.resolutionName] = sample.pixelCount
      for facet in CorpusFacet.allCases {
        // alternatives ignore their own facet; a needed value adds to it
        let counted = passes && (failing.isEmpty || (!facet.needsAll && failing == [facet]))
        for value in Set(facet.values(of: sample)) {
          counts[facet]![value, default: 0] += counted ? 1 : 0
        }
      }
    }
    return Dictionary(uniqueKeysWithValues: CorpusFacet.allCases.map { facet in
      let values = counts[facet]!.keys.sorted { a, b in
        if (a == CorpusSample.unknown) != (b == CorpusSample.unknown) { return b == CorpusSample.unknown }
        if facet == .resolution, sizes[a] != sizes[b] { return (sizes[a] ?? 0) < (sizes[b] ?? 0) }
        return a.localizedStandardCompare(b) == .orderedAscending
      }
      return (facet, values.map {
        FacetValue(value: $0, count: counts[facet]![$0]!, isChosen: chosen[facet]?.contains($0) == true)
      })
    })
  }

  private func matchesTextAndDate(_ sample: CorpusSample, words: [String]) -> Bool {
    guard words.allSatisfy({ sample.searchText.contains($0) }) else { return false }
    guard from != nil || to != nil else { return true }
    guard let day = sample.day else { return false }
    return day >= (from ?? day) && day <= (to ?? day)
  }

  private func matches(_ sample: CorpusSample, _ facet: CorpusFacet) -> Bool {
    guard let wanted = chosen[facet], !wanted.isEmpty else { return true }
    let values = facet.values(of: sample)
    return facet.needsAll ? wanted.isSubset(of: values) : values.contains { wanted.contains($0) }
  }
}
