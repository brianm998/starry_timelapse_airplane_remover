// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// Whether the chosen star checkout can run the review tools.
public enum CheckoutStatus: Sendable, Equatable {
  case checking
  case ok
  case missingReviewScript

  /// What the settings field says; nil when there is nothing to report.
  public var message: String? {
    switch self {
    case .checking, .ok: nil
    case .missingReviewScript: "This folder has no \(AppSettings.reviewScript), so it is not a star checkout."
    }
  }
}

/// The app's settings. The folders are kept in `UserDefaults`; an empty field means the default.
/// "Open at login" is the system's own state, read through `LoginItem`.
@MainActor @Observable
public final class AppSettings {
  public nonisolated static let reviewScript = "horizon_corpus/review.py"
  public nonisolated static let drainScript = "horizon_corpus/drain.py"
  public nonisolated static let defaultCorpusPath = "/mammoth/star_horizon_test_data"
  nonisolated static let corpusKey = "corpusFolder"
  nonisolated static let checkoutKey = "checkoutFolder"

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let environment: [String: String]
  @ObservationIgnored private let homeDirectory: String
  @ObservationIgnored private let loginItem: any LoginItem

  /// What the user typed; empty for the default.
  public var corpusOverride: String {
    didSet { store(corpusOverride, forKey: Self.corpusKey) }
  }

  public var checkoutOverride: String {
    didSet { store(checkoutOverride, forKey: Self.checkoutKey) }
  }

  public private(set) var checkoutStatus = CheckoutStatus.checking
  public private(set) var loginItemStatus = LoginItemStatus.disabled
  public private(set) var loginItemError: String?

  public init(defaults: UserDefaults = .standard,
              environment: [String: String] = ProcessInfo.processInfo.environment,
              homeDirectory: String = NSHomeDirectory(),
              loginItem: any LoginItem)
  {
    self.defaults = defaults
    self.environment = environment
    self.homeDirectory = homeDirectory
    self.loginItem = loginItem
    corpusOverride = defaults.string(forKey: Self.corpusKey) ?? ""
    checkoutOverride = defaults.string(forKey: Self.checkoutKey) ?? ""
  }

  public var defaultCorpusFolder: String {
    if let path = environment["STAR_HORIZON_CORPUS"], !path.isEmpty { return path }
    return Self.defaultCorpusPath
  }

  public var defaultCheckoutFolder: String {
    homeDirectory + "/git/nighttime_timelapse_airplane_remover"
  }

  public var corpusFolder: String {
    resolve(corpusOverride) ?? defaultCorpusFolder
  }

  public var checkoutFolder: String {
    resolve(checkoutOverride) ?? defaultCheckoutFolder
  }

  /// Looks for review.py off the main thread: the folder may be on an NFS mount that is away.
  public func checkCheckout() async {
    let folder = checkoutFolder
    checkoutStatus = .checking
    let found = await Self.fileExists(folder + "/" + Self.reviewScript)
    // The field may have changed while the file system was answering.
    guard folder == checkoutFolder else { return }
    checkoutStatus = found ? .ok : .missingReviewScript
  }

  public var opensAtLogin: Bool {
    loginItemStatus != .disabled
  }

  public func refreshLoginItem() {
    loginItemStatus = loginItem.status
  }

  public func setOpensAtLogin(_ enabled: Bool) {
    loginItemError = nil
    do {
      try loginItem.setEnabled(enabled)
    } catch {
      loginItemError = error.localizedDescription
    }
    refreshLoginItem()
  }

  /// The path an override stands for, with `~` expanded; nil when it is blank.
  private func resolve(_ override: String) -> String? {
    let path = override.trimmingCharacters(in: .whitespacesAndNewlines)
    if path.isEmpty { return nil }
    if path == "~" { return homeDirectory }
    if path.hasPrefix("~/") { return homeDirectory + path.dropFirst(1) }
    return path
  }

  private func store(_ value: String, forKey key: String) {
    if value.isEmpty {
      defaults.removeObject(forKey: key)
    } else {
      defaults.set(value, forKey: key)
    }
  }

  /// On a GCD thread, so that a hung mount does not hold one of Swift concurrency's few threads.
  private nonisolated static func fileExists(_ path: String) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: FileManager.default.fileExists(atPath: path))
      }
    }
  }
}
