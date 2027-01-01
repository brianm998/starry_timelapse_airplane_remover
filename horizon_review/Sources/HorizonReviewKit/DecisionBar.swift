// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// What a decision bar acts on.
@MainActor
struct DecisionContext {
  let model: AppModel
  let store: SubmissionStore
  let queue: DecisionQueue
  var edits: MaskEditStore?
  var saver: MaskSaver?

  private func isSaving(_ submission: Submission) -> Bool {
    edits?.isSaving(submission.id) == true
  }

  /// Why Approve is disabled: the form's reason, or mask edits that would be left behind.
  func approveBlocked(_ submission: Submission, _ form: DecisionForm) -> String? {
    if isSaving(submission) { return MaskEditStore.savingRefusal }
    return form.approveBlocked(submission)
      ?? (edits?.hasUnsaved(submission.id) == true ? MaskEditStore.approveBlocked : nil)
  }

  func form(for submission: Submission) -> DecisionForm {
    store.form(for: submission)
  }

  /// Keeps the owner's changes while other submissions are looked at.
  func keep(_ form: DecisionForm, for submission: Submission) {
    store.keep(form, for: submission)
  }

  func approve(_ submission: Submission, _ form: DecisionForm, seen: Task<String, any Error>? = nil) {
    guard approveBlocked(submission, form) == nil else { return }
    decide(.approve, submission, form, seen: seen)
  }

  /// Only asks; `confirmDeny` queues it.
  func deny(_ submission: Submission, _ form: inout DecisionForm) {
    guard DecisionForm.cannotDecide(submission) == nil, queue.entry(submission.id) == nil, !isSaving(submission)
    else { return }
    form.confirmingDeny = true
  }

  func confirmDeny(_ submission: Submission, _ form: inout DecisionForm, seen: Task<String, any Error>? = nil) {
    guard form.confirmingDeny else { return }
    form.confirmingDeny = false
    guard !isSaving(submission) else { return }
    decide(.deny, submission, form, seen: seen)
  }

  private func decide(_ decision: Decision, _ submission: Submission, _ form: DecisionForm,
                      seen: Task<String, any Error>?)
  {
    guard queue.entry(submission.id) == nil else { return }
    queue.add(decision, submission, precision: form.sentPrecision, tags: form.sentTags(submission),
              frames: form.sentFrames, seen: seen)
    guard queue.entry(submission.id) != nil else { return }
    model.selectedSubmission = queue.nextUndecided(after: submission.id, in: store.sorted)
  }
}

/// Precision, tags, Approve and Deny below a submission; once decided, what became of the decision.
struct DecisionBar: View {
  let submission: Submission
  let context: DecisionContext
  /// The viewer's selected item, which This frame acts on.
  @Binding var frame: String?
  /// The digest of the submission.json being looked at.
  @State private var seen: Task<String, any Error>?

  init(submission: Submission, context: DecisionContext, frame: Binding<String?> = .constant(nil)) {
    self.submission = submission
    self.context = context
    _frame = frame
  }

  private var form: DecisionForm {
    get { context.form(for: submission) }
    nonmutating set { context.keep(newValue, for: submission) }
  }

  private func binding<Value>(_ path: WritableKeyPath<DecisionForm, Value>) -> Binding<Value> {
    Binding(get: { form[keyPath: path] }, set: { form[keyPath: path] = $0 })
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
    // read again when the list brings a changed submission; a camera or a note saved here is not in submission.json
    .onChange(of: submission.uncatalogued, initial: true) { seen = SubmissionDigest.read(folder: submission.folder) }
    .alert(DecisionForm.denyQuestion(submission), isPresented: binding(\.confirmingDeny)) {
      Button("Deny and delete", role: .destructive) {
        // The alert has already cleared the flag by the time this runs.
        var confirmed = form
        confirmed.confirmingDeny = true
        context.confirmDeny(submission, &confirmed, seen: seen)
        form = confirmed
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var choices: some View {
    let form = form
    // nil: all frames
    let key = form.scope == .frame ? form.key(forItem: frame, in: submission) : nil
    let noFrame = form.scope == .frame && key == nil
    return VStack(alignment: .leading, spacing: 8) {
      if form.showsScope {
        HStack {
          Picker("Set", selection: binding(\.scope)) {
            ForEach(DecisionForm.Scope.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .fixedSize()
          Button("Reset to submitted") { self.form.reset() }
            .disabled(!form.isChanged)
          if noFrame {
            Text("This frame has no mask of its own.").foregroundStyle(.secondary)
          }
        }
      }
      Group {
        HStack {
          Picker("Precision", selection: Binding(get: { noFrame ? nil : self.form.precision(of: key) },
                                                 set: { if let new = $0 { self.form.setPrecision(new, of: key) } }))
          {
            ForEach(DecisionForm.precisions, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
          }
          .pickerStyle(.radioGroup)
          .horizontalRadioGroupLayout()
          .fixedSize()
          if !noFrame, form.isPrecisionMixed(of: key) {
            Text("Mixed").foregroundStyle(.secondary)
          }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading,
                  spacing: 4)
        {
          ForEach(DecisionForm.tagChoices(submission), id: \.self) { tag in
            let state = noFrame ? DecisionForm.TagState.off : form.state(of: tag, in: key)
            Toggle(isOn: Binding(get: { state == .on }, set: { self.form.setTag(tag, $0, of: key) })) {
              Text(verbatim: state == .mixed ? "\(tag) (Mixed)" : tag).lineLimit(1)
            }
          }
        }
      }
      .disabled(noFrame)
      if let note = DecisionForm.duplicateNote(submission) {
        Text(verbatim: note).foregroundStyle(.orange)
      }
      HStack {
        Button("Approve") { context.approve(submission, self.form, seen: seen) }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(context.approveBlocked(submission, form) != nil)
        Button("Deny…", role: .destructive) {
          var asked = self.form
          context.deny(submission, &asked)
          self.form = asked
        }
        .disabled(!submission.canDecide || context.edits?.isSaving(submission.id) == true)
        if let reason = context.approveBlocked(submission, form) {
          if submission.canDecide, let first = form.firstLacking(in: submission) {
            Button {
              self.form.scope = .frame
              frame = first
            } label: {
              Text(verbatim: reason)
            }
            .buttonStyle(.link)
            .help("Show the first of them")
          } else {
            Text(verbatim: reason).foregroundStyle(.secondary)
          }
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
    var precision = entry.precision ?? ""
    if let frames = entry.frames {
      let approximate = frames.count { $0.precision == "approximate" }
      precision = "per frame, \(approximate) of \(frames.count) approximate"
    }
    return (["Approve", precision] + entry.tags).joined(separator: " · ")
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
