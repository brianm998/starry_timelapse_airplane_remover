// SPDX-License-Identifier: GPL-3.0-or-later

import Observation

/// The two sections of the main window's sidebar.
public enum AppSection: String, CaseIterable, Identifiable, Sendable {
  case incoming
  case corpus

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .incoming: "Incoming"
    case .corpus: "Corpus"
    }
  }

  public var symbol: String {
    switch self {
    case .incoming: "tray.and.arrow.down"
    case .corpus: "photo.on.rectangle.angled"
    }
  }

  public var emptyTitle: String {
    switch self {
    case .incoming: "No incoming submissions"
    case .corpus: "No corpus loaded"
    }
  }

  public var emptyDescription: String {
    switch self {
    case .incoming: "Horizon submissions waiting for review will appear here."
    case .corpus: "The horizon corpus will be browsable here."
    }
  }
}

/// What the menu bar and the main window show.
@MainActor @Observable
public final class AppModel {
  /// How many submissions are waiting for review.
  public var waitingCount: Int = 0
  public var selectedSection: AppSection = .incoming

  public init() {}

  /// The text beside the menu bar icon; nil when nothing is waiting.
  public var menuBarCountText: String? {
    waitingCount > 0 ? String(waitingCount) : nil
  }
}
