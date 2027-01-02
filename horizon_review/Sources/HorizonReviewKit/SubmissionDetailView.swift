// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// One submission, large: the viewer, then everything needed to judge it.
struct SubmissionDetailView: View {
  let submission: Submission
  let source: any ViewerImageSource
  /// What the decision bar works on.
  let decisions: DecisionContext
  /// Shows a corpus sample. Without it the links are not shown.
  var showSample: ((String) -> Void)?
  var edits: CatalogEditor?
  var cameras: [String] = []
  /// Told where the decision bar is, in the window.
  var decisionBarMoved: ((CGRect) -> Void)?
  @State private var frame: String?

  private var editing: MaskEditContext? {
    decisions.edits.map {
      MaskEditContext(store: $0, submission: submission.id,
                      refusal: $0.isSaving(submission.id) ? MaskEditStore.savingRefusal
                        : MaskEditStore.refusal(submission.id, queue: decisions.queue),
                      save: decisions.saver.map { MaskSaveContext(saver: $0, submission: submission) })
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      DetailSplit {
        HorizonViewer(items: submission.viewerItems, selection: $frame, source: source,
                      marks: decisions.form(for: submission).marks(in: submission))
          .maskEditing(editing)
          .frame(maxHeight: .infinity)
      } bottom: {
        ScrollView {
          SubmissionInfoView(submission: submission, showSample: showSample, edits: edits, cameras: cameras)
        }
      }
      Divider()
      DecisionBar(submission: submission, context: decisions, frame: $frame)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { decisionBarMoved?($0) }
    }
  }
}

/// The facts and checks of a submission. Text from the submitter is shown verbatim, never as Markdown or links.
struct SubmissionInfoView: View {
  let submission: Submission
  var showSample: ((String) -> Void)?
  var edits: CatalogEditor?
  var cameras: [String] = []
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        if let link = submission.issueLink {
          Button("Open issue on GitHub") { openURL(link) }
        }
        FolderButtons(folder: submission.folder)
        if submission.masks.contains(where: { $0.revised == true }) {
          Label("mask edited", systemImage: "pencil.circle.fill").foregroundStyle(.orange)
        }
      }
      if let edits {
        CatalogFields(id: submission.id, values: submission.catalog, cameras: cameras, edits: edits)
          .frame(maxWidth: 420, alignment: .leading)
      }
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 3) {
        ForEach(facts, id: \.label) { fact in
          GridRow {
            Text(verbatim: fact.label).foregroundStyle(.secondary)
            Text(verbatim: fact.value).textSelection(.enabled)
          }
        }
      }
      section("Notes", submission.notes.isEmpty ? [] : [submission.notes])
      section("Import problems", submission.importProblems)
      checks
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
  }

  private var facts: [(label: String, value: String)] {
    let unknown = "unknown"
    return [
      ("Resolution", submission.resolution ?? unknown),
      ("Bit depth", submission.bitDepth.map { "\($0)" } ?? unknown),
      ("Format", submission.format ?? unknown),
      ("Frames in sequence", submission.frameCount.map { "\($0)" } ?? unknown),
      ("Date", submission.createdDate?.formatted(date: .abbreviated, time: .shortened)
        ?? submission.created ?? unknown),
      ("Id", submission.id),
      ("Precision", submission.precision ?? "not reviewed"),
      ("Tags", submission.tags.isEmpty ? "none" : submission.tags.joined(separator: ", ")),
    ]
  }

  @ViewBuilder private func section(_ title: String, _ lines: [String]) -> some View {
    if !lines.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(.headline)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(verbatim: line).textSelection(.enabled)
        }
      }
    }
  }

  @ViewBuilder private var checks: some View {
    let findings = submission.findings
    let fits = findings.firstFit.filter { $0.text != nil }
    if !findings.lines.isEmpty || !findings.duplicateOf.isEmpty || !fits.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        Text("Checks").font(.headline)
        ForEach(Array(findings.lines.enumerated()), id: \.offset) { _, line in
          let duplicate = line.contains("nearDuplicate")
          Text(verbatim: line)
            .foregroundStyle(duplicate ? Color.red : Color.primary)
            .fontWeight(duplicate ? .bold : .regular)
        }
        ForEach(findings.duplicateOf.sorted { $0.key < $1.key }, id: \.key) { sample, count in
          HStack {
            Text(verbatim: "Same footage as corpus sample \(sample) (\(count) frame(s))")
              .foregroundStyle(.red)
              .fontWeight(.bold)
            if let showSample {
              Button("Show") { showSample(sample) }.buttonStyle(.link)
            }
          }
        }
        ForEach(Array(fits.enumerated()), id: \.offset) { _, fit in
          Text(verbatim: fit.text ?? "")
            .foregroundStyle(fit.bad == true ? Color.red : Color.primary)
        }
      }
    }
  }
}
