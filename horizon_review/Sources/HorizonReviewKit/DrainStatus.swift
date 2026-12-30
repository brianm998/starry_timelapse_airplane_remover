// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How the hourly drain is doing, from its status file (horizon_corpus/README.md, "The status file").
public struct DrainHealth: Sendable, Equatable {
  /// The drain runs hourly; a pass older than this means it has stopped.
  public static let staleAfter: TimeInterval = 3 * 60 * 60

  /// What is wrong, one line each; empty when all is well or there is no status.
  public var warnings: [String]
  /// Something to say that is not a failure.
  public var note: String?
  /// When the last pass finished, when the status says.
  public var lastRun: Date?

  public init(warnings: [String] = [], note: String? = nil, lastRun: Date? = nil) {
    self.lastRun = lastRun
    self.warnings = warnings
    self.note = note
  }

  private struct Status: Decodable {
    struct Failure: Decodable {
      var what: String
      var message: String
    }

    var schema: Int
    var finished_at: String
    var ok: Bool
    var errors: [Failure]
  }

  public init(_ file: DrainStatusFile, now: Date) {
    let unreadable = "The drain status file could not be read."
    switch file {
    case .absent:
      self.init(note: "No drain status")
    case .unreadable:
      self.init(warnings: [unreadable])
    case let .contents(data):
      guard let status = try? JSONDecoder().decode(Status.self, from: data), status.schema == 1,
            let finished = try? Date(status.finished_at, strategy: .iso8601)
      else {
        self.init(warnings: [unreadable])
        return
      }
      var warnings: [String] = []
      if !status.ok {
        warnings = status.errors.map { "Drain failed to \($0.what): \($0.message)" }
        if warnings.isEmpty { warnings = ["The last drain failed."] }
      }
      if now.timeIntervalSince(finished) > Self.staleAfter {
        let when = finished.formatted(date: .abbreviated, time: .shortened)
        warnings.append("The drain has not finished a pass in over 3 hours (last: \(when)).")
      }
      self.init(warnings: warnings, lastRun: finished)
    }
  }
}
