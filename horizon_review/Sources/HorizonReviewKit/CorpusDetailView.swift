// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// One sample, read only: its frames in the viewer and what is known of it.
struct CorpusDetailView: View {
  let sample: CorpusSample
  let images: any ViewerImageSource
  let close: () -> Void
  @State private var frame: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Back to results", action: close)
          .keyboardShortcut(.cancelAction)
        Text(sample.sampleID).font(.headline).textSelection(.enabled)
        Spacer()
      }
      .padding(8)
      if let error = sample.error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      Divider()
      HStack(spacing: 0) {
        HorizonViewer(items: sample.viewerItems, selection: $frame, source: images)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(facts, id: \.0) { title, value in
              VStack(alignment: .leading) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
        }
        .frame(width: 220)
      }
    }
  }

  private var facts: [(String, String)] {
    [("Camera", sample.cameraName),
     ("Resolution", sample.resolutionName),
     ("Kind", sample.kindName),
     ("Format", sample.formatName),
     ("Bit depth", sample.bitDepthName),
     ("Frames", String(sample.frameTotal)),
     ("Precision", sample.precisionName),
     ("Split", sample.splitName),
     ("Scene group", sample.sceneGroupName),
     ("Date", sample.day ?? CorpusSample.unknown),
     ("Source", sample.source ?? CorpusSample.unknown),
     ("Tags", sample.tags.joined(separator: ", ")),
     ("Submitter's notes", sample.notes),
     ("Your notes", sample.ownerNotes)]
      .filter { !$0.1.isEmpty }
  }
}
