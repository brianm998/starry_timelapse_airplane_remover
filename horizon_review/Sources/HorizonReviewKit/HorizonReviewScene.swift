// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

public final class AppDelegate: NSObject, NSApplicationDelegate {
  /// The app lives on in the menu bar.
  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }
}

/// The menu bar item, the main window and the settings window.
public struct HorizonReviewScene: Scene {
  static let mainWindowID = "main"

  private let model: AppModel
  private let settings: AppSettings

  public init(model: AppModel, settings: AppSettings) {
    self.model = model
    self.settings = settings
  }

  public var body: some Scene {
    MenuBarExtra {
      MenuBarMenu()
    } label: {
      MenuBarLabel(model: model)
    }

    Window("Horizon Review", id: Self.mainWindowID) {
      MainView(model: model)
        .frame(minWidth: 640, minHeight: 400)
        .background(WindowTracker())
    }
    .defaultSize(width: 960, height: 640)

    Settings {
      SettingsView(settings: settings)
        .background(WindowTracker())
    }
  }
}

struct MenuBarLabel: View {
  let model: AppModel

  var body: some View {
    Image(systemName: "mountain.2")
    if let count = model.menuBarCountText {
      Text(count)
    }
  }
}

struct MenuBarMenu: View {
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Button("Open Horizon Review") {
      openWindow(id: HorizonReviewScene.mainWindowID)
      NSApp.activate()
    }
    Button("Settings…") {
      openSettings()
      NSApp.activate()
    }
    Divider()
    Button("Quit") { NSApp.terminate(nil) }
  }
}
