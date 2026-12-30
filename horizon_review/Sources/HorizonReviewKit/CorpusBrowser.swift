// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

public enum CorpusLayout: String, CaseIterable, Identifiable, Sendable {
  case grid, table

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .grid: "Grid"
    case .table: "Table"
    }
  }
}

/// The Corpus section's state. The filter and the layout are remembered.
@MainActor @Observable
public final class CorpusBrowser {
  static let filterKey = "corpusFilter"
  static let layoutKey = "corpusLayout"

  public let store: CorpusStore
  @ObservationIgnored public let images: any ViewerImageSource
  @ObservationIgnored private let defaults: UserDefaults

  public var filter: CorpusFilter {
    didSet { defaults.set(try? JSONEncoder().encode(filter), forKey: Self.filterKey) }
  }

  public var layout: CorpusLayout {
    didSet { defaults.set(layout.rawValue, forKey: Self.layoutKey) }
  }

  /// The `id` of the sample being looked at, or its `sampleID` when it was asked for by that.
  public var selection: String?

  public init(store: CorpusStore, images: any ViewerImageSource, defaults: UserDefaults = .standard) {
    self.store = store
    self.images = images
    self.defaults = defaults
    filter = defaults.data(forKey: Self.filterKey)
      .flatMap { try? JSONDecoder().decode(CorpusFilter.self, from: $0) } ?? CorpusFilter()
    layout = defaults.string(forKey: Self.layoutKey).flatMap(CorpusLayout.init) ?? .grid
  }

  public var results: [CorpusSample] { filter.results(store.samples) }

  public var selectedSample: CorpusSample? {
    store.samples.first { $0.id == selection || $0.sampleID == selection }
  }

  public func clearFilters() {
    filter = CorpusFilter()
  }
}
