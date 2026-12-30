// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// One sample: its frames in the viewer and all that is known of it. Only the camera and the owner's notes can be
/// changed; masks, precision and tags are tied to the manifest and the baseline.
struct CorpusDetailView: View {
  let sample: CorpusSample
  let images: any ViewerImageSource
  var edits: CatalogEditor?
  var cameras: [String] = []
  var sameScene: [CorpusSample] = []
  /// Opens another sample, by its `id`.
  var select: (String) -> Void = { _ in }
  let close: () -> Void
  @State private var frame: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Back to results", action: close)
          .keyboardShortcut(.cancelAction)
        Text(sample.sampleID).font(.headline).textSelection(.enabled)
        Spacer()
        if !sample.folder.isEmpty { FolderButtons(folder: sample.folder) }
      }
      .padding(8)
      if let error = sample.error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      if sample.split == "holdout" {
        Label("Holdout: this sample is kept for blind scoring.", systemImage: "eye.slash")
          .foregroundStyle(.orange)
          .padding(.bottom, 4)
      }
      Divider()
      HStack(spacing: 0) {
        HorizonViewer(items: sample.viewerItems, selection: $frame, source: images)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            if let edits {
              CatalogFields(id: sample.sampleID, values: sample.catalog, cameras: cameras, edits: edits)
              Divider()
            }
            ForEach(facts, id: \.0) { title, value in
              VStack(alignment: .leading) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).textSelection(.enabled)
              }
            }
            if !sameScene.isEmpty { sceneLinks }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
        }
        .frame(width: 260)
      }
    }
  }

  private var sceneLinks: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("Same scene").font(.caption).foregroundStyle(.secondary)
      ForEach(sameScene) { other in
        Button(other.sampleID) { select(other.id) }
          .buttonStyle(.link)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
  }

  var facts: [(String, String)] {
    let editable = edits != nil
    return [("Camera", editable ? "" : sample.cameraName),
            ("Resolution", sample.resolutionName),
            ("Kind", sample.kindName),
            ("Format", sample.formatName),
            ("Bit depth", sample.bitDepthName),
            ("Sequence length", String(sample.frameTotal)),
            ("Precision", sample.precisionName),
            ("Split", sample.splitName),
            ("Scene group", sample.sceneGroupName),
            ("Date", sample.day ?? CorpusSample.unknown),
            ("Source", sample.source ?? CorpusSample.unknown),
            ("Id", sample.sampleID),
            ("Tags", sample.tags.isEmpty ? "none" : sample.tags.joined(separator: ", ")),
            ("Submitter's notes", sample.notes),
            ("Your notes", editable ? "" : sample.ownerNotes)]
      .filter { !$0.1.isEmpty }
  }
}
