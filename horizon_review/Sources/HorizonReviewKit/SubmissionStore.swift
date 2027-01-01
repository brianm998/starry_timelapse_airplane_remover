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
  /// The owner's undecided changes, by submission id, each with the submission they were made to.
  private var drafts: [String: (basis: Submission, form: DecisionForm)] = [:]
  /// `Submission.maskRevision` of each id, which a new listing does not carry.
  @ObservationIgnored private var maskRevisions: [String: Int] = [:]

  /// Saves changes to the submissions' cameras and notes.
  @ObservationIgnored public let edits: CatalogEditor?
  private let model: AppModel
  private let settings: AppSettings
  @ObservationIgnored private let runner: any ScriptRunning
  @ObservationIgnored private let slowAfter: Duration
  @ObservationIgnored private var current: Task<Void, Never>?
  @ObservationIgnored private var again = false
  /// Whether a submission stays selected when the list no longer has it: it has a decision to show.
  @ObservationIgnored var keeps: (String) -> Bool = { _ in false }

  public init(model: AppModel, settings: AppSettings, runner: any ScriptRunning,
              slowAfter: Duration = SubmissionStore.slowAfter, edits: CatalogEditor? = nil)
  {
    self.edits = edits
    self.model = model
    self.settings = settings
    self.runner = runner
    self.slowAfter = slowAfter
    edits?.observe { [weak self] corpus, id, values in self?.show(values, of: id, corpus: corpus) }
  }

  /// The corpus `submissions` belongs to.
  @ObservationIgnored private var listedCorpus: String?

  private func show(_ values: CatalogValues, of id: String, corpus: String) {
    guard corpus == listedCorpus else { return }
    for index in submissions.indices where submissions[index].id == id {
      submissions[index].catalog = values
    }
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

  /// The owner's choices for `submission`: as submitted, unless changed since it last changed.
  func form(for submission: Submission) -> DecisionForm {
    if let draft = drafts[submission.id], DecisionForm.sameAsDecided(draft.basis, submission) { return draft.form }
    return DecisionForm(submission)
  }

  func keep(_ form: DecisionForm, for submission: Submission) {
    drafts[submission.id] = (submission, form)
  }

  /// A mask of `id` was rewritten: `fresh` is its new entry, when the command gave one. A run that is going
  /// may have read the old files, so it gets another.
  func maskSaved(_ id: String, _ fresh: Submission?) {
    maskRevisions[id, default: 0] += 1
    if let index = submissions.firstIndex(where: { $0.id == id }) {
      var submission = fresh ?? submissions[index]
      // a mask save leaves the catalogue alone, and a camera or notes save may still be going
      submission.catalog = submissions[index].catalog
      submission.maskRevision = maskRevisions[id, default: 0]
      submissions[index] = submission
    }
    if isRefreshing || fresh == nil { Task { await refresh() } }
  }

  /// Takes a decided submission out before the next run says so.
  public func remove(_ id: String) {
    submissions.removeAll { $0.id == id }
    drafts[id] = nil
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

    let corpus = settings.corpusFolder
    let mark = edits?.mark() ?? 0
    var list: SubmissionList
    do {
      let output = try await ReviewListing.run("list", runner: runner, checkout: settings.checkoutFolder,
                                               corpus: corpus)
      list = try SubmissionList(json: Data(output.utf8))
    } catch SubmissionList.Failure.unknownSchema {
      error = "The list command's answer is of a version this app does not know."
      return
    } catch is SubmissionList.Failure {
      error = "The list command's answer could not be read."
      return
    } catch {
      self.error = (error as? ReviewListing.Failure)?.reason ?? error.localizedDescription
      return
    }
    if let edits {
      list.submissions = list.submissions.map {
        var submission = $0
        submission.catalog = edits.reconcile(corpus: corpus, id: submission.id, listed: submission.catalog,
                                             since: mark)
        return submission
      }
    }
    listedCorpus = corpus
    apply(list, selectedAtStart: selectedAtStart)
  }

  private func apply(_ list: SubmissionList, selectedAtStart: String?) {
    let before = Set(submissions.map(\.id))
    submissions = list.submissions.map {
      var submission = $0
      submission.maskRevision = maskRevisions[submission.id] ?? 0
      return submission
    }
    githubError = list.githubError
    // a changed submission drops its draft for good, also when it changes back later
    for submission in submissions {
      if let draft = drafts[submission.id], !DecisionForm.sameAsDecided(draft.basis, submission) {
        drafts[submission.id] = nil
      }
    }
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
}
