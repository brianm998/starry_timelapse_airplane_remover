// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SidebarView: View {
  @Bindable var model: AppModel

  var body: some View {
    List(AppSection.allCases, selection: selection) { section in
      Label(section.title, systemImage: section.symbol)
        .tag(section)
    }
  }

  /// A list's selection is optional; the app's section is not, so a deselection is ignored.
  private var selection: Binding<AppSection?> {
    Binding(get: { model.selectedSection },
            set: { if let section = $0 { model.selectedSection = section } })
  }
}

struct EmptyStateView: View {
  let section: AppSection

  var body: some View {
    ContentUnavailableView(section.emptyTitle,
                           systemImage: section.symbol,
                           description: Text(section.emptyDescription))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct MainView: View {
  let model: AppModel
  var corpus: CorpusBrowser?

  var body: some View {
    NavigationSplitView {
      SidebarView(model: model)
        .navigationSplitViewColumnWidth(min: 160, ideal: 200)
    } detail: {
      VStack(spacing: 0) {
        StatusBanner(model: model)
        if model.selectedSection == .incoming {
          IncomingStateView(model: model)
        } else if let corpus {
          CorpusView(browser: corpus)
        } else {
          EmptyStateView(section: model.selectedSection)
        }
      }
      .navigationTitle(model.selectedSection.title)
    }
  }
}

/// The warnings and the drain's state, above the section; nothing when there is nothing to say.
struct StatusBanner: View {
  let model: AppModel

  var body: some View {
    let warnings = model.warnings
    if !warnings.isEmpty || model.drain.note != nil || model.checkMessage != nil || model.isCheckingGitHub {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(warnings, id: \.self) { warning in
          Label(warning, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.red)
        }
        if let note = model.drain.note { Text(note).foregroundStyle(.secondary) }
        if let message = model.checkMessage { Text(message) }
        if model.isCheckingGitHub { Text("Checking GitHub…").foregroundStyle(.secondary) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
    }
  }
}

/// The incoming section until it has its list: how many wait. It never says "none" without having looked.
struct IncomingStateView: View {
  let model: AppModel

  var body: some View {
    if model.waitingCount > 0 {
      unavailable(model.waitingCount == 1 ? "1 submission waiting" : "\(model.waitingCount) submissions waiting",
                  description: model.selectedSubmission.map { "Selected: \($0)" } ?? "")
    } else if model.corpusUnreachable {
      unavailable("Corpus unreachable", description: "Is the NAS mounted?")
    } else if !model.hasScanned {
      unavailable("Looking for submissions…", description: "")
    } else {
      EmptyStateView(section: .incoming)
    }
  }

  private func unavailable(_ title: String, description: String) -> some View {
    ContentUnavailableView(title, systemImage: AppSection.incoming.symbol, description: Text(description))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct SettingsView: View {
  @Bindable var settings: AppSettings
  var model: AppModel?
  var refreshNotifications: () async -> Void = {}

  var body: some View {
    Form {
      Section {
        FolderField(title: "Corpus folder",
                    text: $settings.corpusOverride,
                    placeholder: settings.defaultCorpusFolder)
        FolderField(title: "star main checkout",
                    text: $settings.checkoutOverride,
                    placeholder: settings.defaultCheckoutFolder)
        if let message = settings.checkoutStatus.message {
          Label(message, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.red)
        }
      }
      Section {
        Toggle("Open at login", isOn: Binding(get: { settings.opensAtLogin },
                                              set: { settings.setOpensAtLogin($0) }))
        if settings.loginItemStatus == .requiresApproval {
          Text("Allow Horizon Review in System Settings > General > Login Items.")
            .foregroundStyle(.secondary)
        }
        if let error = settings.loginItemError {
          Text(error).foregroundStyle(.red)
        }
        if model?.notificationsRefused == true {
          Text("Notifications are off. Allow them in System Settings > Notifications > Horizon Review.")
            .foregroundStyle(.secondary)
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 560)
    .fixedSize(horizontal: false, vertical: true)
    .task(id: settings.checkoutFolder) { await settings.checkCheckout() }
    .onAppear { settings.refreshLoginItem() }
    .task { await refreshNotifications() }
  }
}

/// A path field with a button that picks the folder.
struct FolderField: View {
  let title: String
  @Binding var text: String
  let placeholder: String
  @State private var choosing = false

  var body: some View {
    HStack {
      TextField(title, text: $text, prompt: Text(placeholder))
      Button("Choose…") { choosing = true }
    }
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
      if case let .success(url) = result { text = url.path(percentEncoded: false) }
    }
  }
}
