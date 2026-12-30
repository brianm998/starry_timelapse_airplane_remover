// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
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
  /// The ids waiting for review, as last seen.
  public var waitingIDs: [String] = [] {
    didSet { waitingCount = waitingIDs.count }
  }
  /// The submission a notification was clicked for.
  public var selectedSubmission: String?
  /// Set to have the main window opened; the menu bar item, which can, clears it.
  public var windowRequested = false
  /// Whether `incoming/` has ever been listed.
  public private(set) var hasScanned = false
  public private(set) var corpusUnreachable = false
  public private(set) var drain = DrainHealth()
  public var isCheckingGitHub = false
  /// What the last "Check GitHub now" had to say.
  public var checkMessage: String?
  public var notificationsRefused = false

  public init() {}

  /// Takes in a scan. An unreachable corpus keeps the last list: it is not "nothing waiting".
  public func apply(_ outcome: ScanOutcome, now: Date) {
    switch outcome {
    case let .scanned(scan):
      corpusUnreachable = false
      hasScanned = true
      waitingIDs = scan.waiting.map(\.id)
      drain = DrainHealth(scan.drainStatus, now: now)
    case .unreachable:
      corpusUnreachable = true
    }
  }

  /// Everything wrong, for the menu and the window.
  public var warnings: [String] {
    (corpusUnreachable ? ["Corpus unreachable"] : []) + drain.warnings
  }

  /// A notification was clicked: show its submission (a summary has none).
  public func open(submission: String?) {
    selectedSection = .incoming
    selectedSubmission = submission
    windowRequested = true
  }

  /// The text beside the menu bar icon; nil when nothing is waiting.
  public var menuBarCountText: String? {
    waitingCount > 0 ? String(waitingCount) : nil
  }
}
