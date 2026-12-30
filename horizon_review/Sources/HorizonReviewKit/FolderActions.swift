// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// "Show in Finder" and "Copy path" for a submission's or sample's folder.
struct FolderButtons: View {
  let folder: String

  var body: some View {
    HStack {
      Button("Show in Finder") { Self.showInFinder(folder) }
      Button("Copy path") { Self.copy(folder, to: .general) }
    }
  }

  static func copy(_ path: String, to pasteboard: NSPasteboard) {
    pasteboard.clearContents()
    pasteboard.setString(path, forType: .string)
  }

  /// Off the main thread: the folder may be on a mount that does not answer.
  static func showInFinder(_ folder: String) {
    let url = URL(filePath: folder, directoryHint: .isDirectory)
    DispatchQueue.global(qos: .userInitiated).async {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }
}
