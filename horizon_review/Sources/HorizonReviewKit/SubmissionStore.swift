// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

public enum SubmissionSort: String, CaseIterable, Identifiable, Sendable {
  case newest, oldest

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .newest: "Newest first"
    case .oldest: "Oldest first"
    }
  }
}

/// The waiting submissions, from `review.py list --json`. One run at a time; a run that fails leaves the list as
/// it was. The selection is `AppModel.selectedSubmission`, so that a notification click and the list agree.
@MainActor @Observable
public final class SubmissionStore {
  public nonisolated static let slowAfter = Duration.seconds(120)

  /// Unsorted; see `sorted`.
  public private(set) var submissions: [Submission] = []
  public var sort = SubmissionSort.newest
  public private(set) var githubError: String?
  /// Why the last run gave no list, or that it has not answered yet.
  public private(set) var error: String?
  public private(set) var unreadable = 0
  /// Whether a run has ever given a list.
  public private(set) var hasLoaded = false
  public private(set) var isRefreshing = false

  private let model: AppModel
  private let settings: AppSettings
  @ObservationIgnored private let runner: any ScriptRunning
  @ObservationIgnored private let slowAfter: Duration
  @ObservationIgnored private var current: Task<Void, Never>?
  @ObservationIgnored private var again = false
  /// Whether a submission stays selected when the list no longer has it: it has a decision to show.
  @ObservationIgnored var keeps: (String) -> Bool = { _ in false }

  public init(model: AppModel, settings: AppSettings, runner: any ScriptRunning,
              slowAfter: Duration = SubmissionStore.slowAfter)
  {
    self.model = model
    self.settings = settings
    self.runner = runner
    self.slowAfter = slowAfter
  }

  /// Newest first or oldest first, by when the submission was made; one with no date counts as the oldest.
  public var sorted: [Submission] {
    let ascending = submissions.sorted {
      let a = $0.createdDate ?? .distantPast, b = $1.createdDate ?? .distantPast
      return a == b ? $0.id < $1.id : a < b
    }
    return sort == .oldest ? ascending : ascending.reversed()
  }

  public var selected: Submission? {
    submissions.first { $0.id == model.selectedSubmission }
  }

  /// Takes a decided submission out before the next run says so.
  public func remove(_ id: String) {
    submissions.removeAll { $0.id == id }
    if model.selectedSubmission == id { model.selectedSubmission = nil }
  }

  /// Returns when the list is as new as this call. A call while a run is going queues one more.
  public func refresh() async {
    if let current {
      again = true
      await current.value
      return
    }
    let task = Task {
      isRefreshing = true
      repeat {
        again = false
        await runOnce()
      } while again
      isRefreshing = false
      current = nil
    }
    current = task
    await task.value
  }

  /// Loads the list if the selected submission is not in it: a notification can be ahead of the list.
  public func showSelection() async {
    guard let id = model.selectedSubmission, selected == nil, !keeps(id) else { return }
    await refresh()
  }

  private func runOnce() async {
    let selectedAtStart = model.selectedSubmission
    let watchdog = Task { [slowAfter] in
      try await Task.sleep(for: slowAfter)
      error = "The list command has not answered yet. Is the NAS mounted?"
    }
    defer { watchdog.cancel() }

    let list: SubmissionList
    do {
      let result = try await runner.run(AppController.python,
                                        arguments: [settings.checkoutFolder + "/" + AppSettings.reviewScript,
                                                    "list", "--json"],
                                        environment: ["STAR_HORIZON_CORPUS": settings.corpusFolder])
      guard result.status == 0 else {
        error = Self.failure(of: result)
        return
      }
      list = try SubmissionList(json: Data(result.output.utf8))
    } catch SubmissionList.Failure.unknownSchema {
      error = "The list command's answer is of a version this app does not know."
      return
    } catch is SubmissionList.Failure {
      error = "The list command's answer could not be read."
      return
    } catch {
      self.error = "Could not run the list command: \(error.localizedDescription)"
      return
    }
    apply(list, selectedAtStart: selectedAtStart)
  }

  private func apply(_ list: SubmissionList, selectedAtStart: String?) {
    let before = Set(submissions.map(\.id))
    submissions = list.submissions
    githubError = list.githubError
    unreadable = list.unreadable
    error = nil
    hasLoaded = true

    guard let id = model.selectedSubmission, selected == nil, !keeps(id) else { return }
    // Gone from the list, or asked for before this run began and not in it. One selected while the run was going
    // may be newer than the run, so it gets another.
    if before.contains(id) || selectedAtStart == id {
      model.selectedSubmission = nil
    } else {
      again = true
    }
  }

  private static func failure(of result: ScriptResult) -> String {
    let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
    let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
    return "The list command exited \(result.status)" + (last.map { ": " + $0 } ?? ".")
  }
}
