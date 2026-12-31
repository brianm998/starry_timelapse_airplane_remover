// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// The incoming section: the waiting submissions and the selected one.
struct IncomingView: View {
  let model: AppModel
  @Bindable var store: SubmissionStore
  let queue: DecisionQueue
  let source: any ViewerImageSource
  /// Shows a corpus sample, by its id.
  var showSample: ((String) -> Void)?
  var edits: MaskEditStore?
  /// The cameras to suggest, and the listing that brings more of them.
  var cameras: () -> [String] = { [] }
  var loadCameras: () async -> Void = {}
  var saver: MaskSaver?

  var body: some View {
    VStack(spacing: 0) {
      IncomingBars(store: store)
      DecisionNotices(queue: queue)
      HStack {
        Picker("Sort", selection: $store.sort) {
          ForEach(SubmissionSort.allCases) { Text($0.title).tag($0) }
        }
        .fixedSize()
        Spacer()
        if store.isRefreshing { ProgressView().controlSize(.small) }
        Button("Refresh") { Task { await store.refresh() } }
          .disabled(store.isRefreshing)
      }
      .padding(8)
      Divider()
      if store.submissions.isEmpty && queue.entries.isEmpty {
        IncomingEmptyView(model: model, store: store)
      } else {
        HSplitView {
          SubmissionListView(model: model, store: store, queue: queue, source: source)
            .frame(minWidth: 260, idealWidth: 320, maxWidth: 480, maxHeight: .infinity)
          Group {
            if let submission = store.selected {
              SubmissionDetailView(submission: submission, source: source,
                                   decisions: .init(model: model, store: store, queue: queue, edits: edits,
                                                     saver: saver),
                                   showSample: showSample, edits: store.edits, cameras: cameras())
                .id(submission.id)
                .task { await loadCameras() }
            } else if let entry = model.selectedSubmission.flatMap(queue.entry) {
              UnlistedDecisionView(entry: entry, queue: queue)
            } else {
              ContentUnavailableView("Select a submission", systemImage: AppSection.incoming.symbol)
            }
          }
          .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .task { await store.refresh() }
    .onChange(of: model.waitingIDs) { Task { await store.refresh() } }
    .onChange(of: model.selectedSubmission, initial: true) { Task { await store.showSelection() } }
  }
}

/// What is wrong with the list, above it.
struct IncomingBars: View {
  let store: SubmissionStore

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let error = store.githubError {
        bar("GitHub could not be asked, so uploads cannot be decided: \(error)", .orange)
      }
      if let error = store.error {
        bar(error, .red)
      }
      if store.unreadable > 0 {
        bar(store.unreadable == 1 ? "1 entry of the list could not be read."
          : "\(store.unreadable) entries of the list could not be read.", .orange)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func bar(_ text: String, _ color: Color) -> some View {
    Label {
      Text(verbatim: text)
    } icon: {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(color)
    }
    .padding(.horizontal)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.15))
  }
}

/// No list to show. It never says "none" without a run having answered.
struct IncomingEmptyView: View {
  let model: AppModel
  let store: SubmissionStore

  var body: some View {
    Group {
      if store.hasLoaded {
        unavailable(AppSection.incoming.emptyTitle, drainText)
      } else if store.error != nil {
        unavailable("The submissions could not be listed", "")
      } else {
        unavailable("Looking for submissions…", "")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var drainText: String {
    guard let last = model.drain.lastRun else { return "The drain has not said when it last ran." }
    return "The drain last ran \(last.formatted(date: .abbreviated, time: .shortened))."
  }

  private func unavailable(_ title: String, _ description: String) -> some View {
    ContentUnavailableView(title, systemImage: AppSection.incoming.symbol, description: Text(description))
  }
}

struct SubmissionListView: View {
  @Bindable var model: AppModel
  let store: SubmissionStore
  let queue: DecisionQueue
  let source: any ViewerImageSource

  var body: some View {
    let now = Date()
    let listed = store.sorted
    let ids = Set(listed.map(\.id))
    List(selection: $model.selectedSubmission) {
      // A decision whose submission the list no longer has still needs a row.
      ForEach(queue.entries.filter { !ids.contains($0.id) }) { entry in
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: entry.title).font(.headline).lineLimit(1)
          DecisionStateLabel(entry: entry)
        }
        .tag(entry.id)
      }
      ForEach(listed) { submission in
        SubmissionRow(submission: submission, source: source, now: now, entry: queue.entry(submission.id))
          .tag(submission.id)
      }
    }
  }
}

struct SubmissionRow: View {
  let submission: Submission
  let source: any ViewerImageSource
  let now: Date
  var entry: DecisionEntry?

  var body: some View {
    HStack(spacing: 8) {
      OutlinedThumbnail(item: submission.viewerItems.first, source: source)
        .frame(width: 96, height: 64)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: Self.title(submission)).font(.headline).lineLimit(1)
        Text(verbatim: Self.facts(submission)).font(.caption).lineLimit(1)
        Text(verbatim: Self.origin(submission, now: now)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if let entry { DecisionStateLabel(entry: entry) }
      }
      Spacer(minLength: 0)
      if submission.hasWarning {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
          .help(submission.whyNot ?? "The checks found something.")
      }
    }
    .padding(.vertical, 2)
  }

  nonisolated static func title(_ submission: Submission) -> String {
    submission.sequence.flatMap { $0.isEmpty ? nil : $0 } ?? submission.id
  }

  static func facts(_ submission: Submission) -> String {
    let painted = submission.paintedFrames.count
    return [submission.kind ?? "unknown kind", submission.resolution ?? "unknown size",
            painted == 1 ? "1 painted frame" : "\(painted) painted frames"].joined(separator: " · ")
  }

  static func origin(_ submission: Submission, now: Date) -> String {
    let what = submission.isUpload ? "upload" : "my draft"
    guard let created = submission.createdDate else { return what }
    let style = Date.RelativeFormatStyle(presentation: .numeric, locale: Locale(identifier: "en_US"))
    // `RelativeFormatStyle` measures from the clock; shift the date so that it measures from `now`.
    return "\(what) · \(created.addingTimeInterval(Date().timeIntervalSince(now)).formatted(style))"
  }
}

/// A finished path, which nothing changes again, on its way back to the main thread.
private struct Outline: @unchecked Sendable {
  let path: CGPath
}

/// The first painted frame with its mask's outline.
struct OutlinedThumbnail: View {
  let item: ViewerItem?
  let source: any ViewerImageSource
  @State private var image: CGImage?
  @State private var edge: CGPath?

  var body: some View {
    ZStack {
      Color.black
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .overlay {
            if let edge {
              GeometryReader { space in
                Path(edge)
                  .applying(CGAffineTransform(scaleX: space.size.width / CGFloat(image.width),
                                              y: space.size.height / CGFloat(image.height)))
                  .stroke(Color.red, lineWidth: 1)
              }
            }
          }
      }
    }
    .task(id: item) {
      image = nil
      edge = nil
      guard let item, let thumbnail = try? await source.frameThumbnail(item.frame) else { return }
      image = thumbnail
      guard let file = item.mask, let mask = try? await source.frameMask(file) else { return }
      let size = PixelSize(width: thumbnail.width, height: thumbnail.height)
      edge = await Task.detached {
        Outline(path: mask.fitted(toWidth: size.width, height: size.height)
          .edgePath(in: CGSize(width: size.width, height: size.height)))
      }.value.path
    }
  }
}
