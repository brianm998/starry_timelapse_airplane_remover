// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The owner's choices for one submission, and what its buttons do.
struct DecisionForm: Equatable {
  static let precisions = ["exact", "approximate"]
  /// `TAGS` of horizon_corpus/review.py.
  static let standardTags = ["trees_near", "trees_far", "mountains", "snow", "moon", "clouds",
                             "lit_foreground", "dark_foreground", "water", "city_lights"]

  /// nil until chosen: there is no default when none was submitted.
  var precision: String?
  var tags: Set<String>
  /// Deny has been pressed and waits to be confirmed.
  var confirmingDeny = false

  init(_ submission: Submission) {
    precision = submission.precision.flatMap { Self.precisions.contains($0) ? $0 : nil }
    tags = Set(submission.tags)
  }

  /// The ten tags, then the submission's own.
  static func tagChoices(_ submission: Submission) -> [String] {
    var seen = Set(standardTags)
    return standardTags + submission.tags.filter { seen.insert($0).inserted }
  }

  static func cannotDecide(_ submission: Submission) -> String? {
    submission.canDecide ? nil : "Cannot be decided: \(submission.whyNot ?? "no reason was given")"
  }

  /// Why Approve is disabled; nil when it is not.
  func approveBlocked(_ submission: Submission) -> String? {
    Self.cannotDecide(submission) ?? (precision == nil ? "Choose a precision to approve." : nil)
  }

  /// What a near-duplicate means for approving; it does not block.
  static func duplicateNote(_ submission: Submission) -> String? {
    let findings = submission.findings
    guard !findings.duplicateOf.isEmpty || findings.lines.contains(where: { $0.contains("nearDuplicate") })
    else { return nil }
    return "Near-duplicate: if approved, the sample will join the existing scene group."
  }

  static func denyQuestion(_ submission: Submission) -> String {
    let title = SubmissionRow.title(submission)
    let name = title == submission.id ? title : "\(title) (\(submission.id))"
    return "Deny \(name)? Its files are permanently deleted."
  }
}

/// What a decision bar acts on.
@MainActor
struct DecisionContext {
  let model: AppModel
  let store: SubmissionStore
  let queue: DecisionQueue
  var edits: MaskEditStore?

  /// Why Approve is disabled: the form's reason, or mask edits that would be left behind.
  func approveBlocked(_ submission: Submission, _ form: DecisionForm) -> String? {
    form.approveBlocked(submission)
      ?? (edits?.hasUnsaved(submission.id) == true ? MaskEditStore.approveBlocked : nil)
  }

  func approve(_ submission: Submission, _ form: DecisionForm, seen: Task<String, any Error>? = nil) {
    guard approveBlocked(submission, form) == nil else { return }
    decide(.approve, submission, form, seen: seen)
  }

  /// Only asks; `confirmDeny` queues it.
  func deny(_ submission: Submission, _ form: inout DecisionForm) {
    guard DecisionForm.cannotDecide(submission) == nil, queue.entry(submission.id) == nil else { return }
    form.confirmingDeny = true
  }

  func confirmDeny(_ submission: Submission, _ form: inout DecisionForm, seen: Task<String, any Error>? = nil) {
    guard form.confirmingDeny else { return }
    form.confirmingDeny = false
    decide(.deny, submission, form, seen: seen)
  }

  private func decide(_ decision: Decision, _ submission: Submission, _ form: DecisionForm,
                      seen: Task<String, any Error>?)
  {
    guard queue.entry(submission.id) == nil else { return }
    queue.add(decision, submission, precision: form.precision, tags: form.tags.sorted(), seen: seen)
    guard queue.entry(submission.id) != nil else { return }
    model.selectedSubmission = queue.nextUndecided(after: submission.id, in: store.sorted)
  }
}

/// Precision, tags, Approve and Deny below a submission; once decided, what became of the decision.
struct DecisionBar: View {
  let submission: Submission
  let context: DecisionContext
  @State private var form: DecisionForm
  /// The digest of the submission.json being looked at.
  @State private var seen: Task<String, any Error>?

  init(submission: Submission, context: DecisionContext) {
    self.submission = submission
    self.context = context
    _form = State(initialValue: DecisionForm(submission))
  }

  var body: some View {
    Group {
      if let entry = context.queue.entry(submission.id) {
        DecisionStatusView(entry: entry, queue: context.queue,
                           retryBlocked: DecisionForm.cannotDecide(submission))
      } else {
        choices
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    // read again when the list brings a changed submission
    .onChange(of: submission, initial: true) { seen = SubmissionDigest.read(folder: submission.folder) }
    .alert(DecisionForm.denyQuestion(submission), isPresented: $form.confirmingDeny) {
      Button("Deny and delete", role: .destructive) {
        // The alert has already cleared the flag by the time this runs.
        form.confirmingDeny = true
        context.confirmDeny(submission, &form, seen: seen)
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var choices: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Precision", selection: $form.precision) {
        ForEach(DecisionForm.precisions, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
      }
      .pickerStyle(.radioGroup)
      .horizontalRadioGroupLayout()
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading,
                spacing: 4)
      {
        ForEach(DecisionForm.tagChoices(submission), id: \.self) { tag in
          Toggle(isOn: Binding(get: { form.tags.contains(tag) },
                               set: { if $0 { form.tags.insert(tag) } else { form.tags.remove(tag) } }))
          {
            Text(verbatim: tag).lineLimit(1)
          }
        }
      }
      if let note = DecisionForm.duplicateNote(submission) {
        Text(verbatim: note).foregroundStyle(.orange)
      }
      HStack {
        Button("Approve") { context.approve(submission, form, seen: seen) }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(context.approveBlocked(submission, form) != nil)
        Button("Deny…", role: .destructive) { context.deny(submission, &form) }
          .disabled(!submission.canDecide)
        if let reason = context.approveBlocked(submission, form) {
          Text(verbatim: reason).foregroundStyle(.secondary)
        }
      }
    }
  }
}

struct DecisionStateLabel: View {
  let entry: DecisionEntry

  var body: some View {
    Text(verbatim: entry.stateLabel)
      .font(.caption.bold())
      .foregroundStyle(failed ? Color.red : Color.accentColor)
  }

  private var failed: Bool {
    if case .failed = entry.state { true } else { false }
  }
}

/// A queued decision: its state, and what can still be done about it.
struct DecisionStatusView: View {
  let entry: DecisionEntry
  let queue: DecisionQueue
  var retryBlocked: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        DecisionStateLabel(entry: entry)
        Text(verbatim: summary).foregroundStyle(.secondary)
      }
      switch entry.state {
      case .waiting:
        Button("Take back") { queue.remove(entry.id) }
      case .running:
        ProgressView().controlSize(.small)
      case let .failed(message, output):
        Text(verbatim: message).foregroundStyle(.red).textSelection(.enabled)
        if !output.isEmpty {
          ScrollView {
            Text(verbatim: output)
              .font(.caption.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(height: 100)
        }
        HStack {
          Button("Retry") { queue.retry(entry.id) }
            .disabled(retryBlocked != nil)
          Button("Drop") { queue.remove(entry.id) }
          if let retryBlocked {
            Text(verbatim: retryBlocked).foregroundStyle(.secondary)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var summary: String {
    if entry.decision == .deny { return "Deny" }
    return (["Approve", entry.precision ?? ""] + entry.tags).joined(separator: " · ")
  }
}

/// The detail of a decision whose submission the list no longer has.
struct UnlistedDecisionView: View {
  let entry: DecisionEntry
  let queue: DecisionQueue

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: entry.title).font(.title2)
      Text("This submission is not in the list any more.").foregroundStyle(.secondary)
      DecisionStatusView(entry: entry, queue: queue)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// What the decisions that succeeded had to say.
struct DecisionNotices: View {
  let queue: DecisionQueue

  var body: some View {
    if !queue.notices.isEmpty {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(Array(queue.notices.enumerated()), id: \.offset) { _, notice in
            Text(verbatim: notice).textSelection(.enabled)
          }
        }
        Spacer()
        Button("Dismiss") { queue.dismissNotices() }
      }
      .padding(.horizontal)
      .padding(.vertical, 4)
      .background(Color.green.opacity(0.15))
    }
  }
}
