// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
@preconcurrency import UserNotifications

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  public private(set) lazy var controller = AppController.system()

  /// Before launching finishes, so that the click that launched the app is delivered.
  public func applicationWillFinishLaunching(_ notification: Notification) {
    if SystemNotifier.isAvailable { UNUserNotificationCenter.current().delegate = self }
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    controller.start()
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                 willPresent notification: UNNotification,
                                                 withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void)
  {
    done([.banner, .sound])
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                 didReceive response: UNNotificationResponse,
                                                 withCompletionHandler done: @escaping () -> Void)
  {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      let id = response.notification.request.content.userInfo[SystemNotifier.submissionKey] as? String
      Task { @MainActor in self.controller.model.open(submission: id) }
    }
    done()
  }

  /// Decisions not yet carried out are only picked up again by hand, and mask edits are lost, so quitting with
  /// either asks first.
  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let question = Self.quitQuestion(controller) else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "Quit Horizon Review?"
    alert.informativeText = question
    alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
  }

  static func quitQuestion(_ controller: AppController) -> String? {
    let questions = [controller.decisions.quitQuestion, controller.maskEdits.unsavedQuestion].compactMap { $0 }
    return questions.isEmpty ? nil : questions.joined(separator: " ")
  }

  /// The app lives on in the menu bar.
  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }
}

/// The menu bar item, the main window and the settings window.
public struct HorizonReviewScene: Scene {
  static let mainWindowID = "main"

  private let controller: AppController

  public init(controller: AppController) {
    self.controller = controller
  }

  public var body: some Scene {
    MenuBarExtra {
      MenuBarMenu(controller: controller)
    } label: {
      MenuBarLabel(model: controller.model)
    }

    Window("Horizon Review", id: Self.mainWindowID) {
      MainView(model: controller.model, store: controller.submissions, queue: controller.decisions,
               source: controller.images, corpus: controller.corpus, edits: controller.maskEdits,
               saver: controller.maskSaver)
        .frame(minWidth: 900, minHeight: 600)
        .background(WindowTracker())
        .background(CloseGuard(question: { controller.maskEdits.unsavedQuestion }))
        .task { await controller.scan() }
    }
    .defaultSize(width: 1200, height: 800)

    Settings {
      SettingsView(settings: controller.settings, model: controller.model,
                   refreshNotifications: { await controller.refreshNotificationPermission() })
        .background(WindowTracker())
    }
  }
}

struct MenuBarLabel: View {
  let model: AppModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    // The only view that is always alive, so it opens the window a notification asks for.
    Image(systemName: model.warnings.isEmpty ? "mountain.2" : "exclamationmark.triangle")
      .onChange(of: model.windowRequested, initial: true) {
        guard model.windowRequested else { return }
        model.windowRequested = false
        openWindow(id: HorizonReviewScene.mainWindowID)
        NSApp.activate()
      }
    if let count = model.menuBarCountText {
      Text(count)
    }
  }
}

struct MenuBarMenu: View {
  let controller: AppController
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  private var model: AppModel { controller.model }

  var body: some View {
    ForEach(model.warnings, id: \.self) { Text($0) }
    if let note = model.drain.note { Text(note) }
    if let message = model.checkMessage { Text(message) }
    if !model.warnings.isEmpty || model.drain.note != nil || model.checkMessage != nil {
      Divider()
    }
    Button(model.isCheckingGitHub ? "Checking GitHub…" : "Check GitHub now") {
      Task { await controller.checkGitHubNow() }
    }
    .disabled(model.isCheckingGitHub)
    Button("Open Horizon Review") {
      openWindow(id: HorizonReviewScene.mainWindowID)
      NSApp.activate()
      Task { await controller.scan() }
    }
    Button("Settings…") {
      openSettings()
      NSApp.activate()
    }
    Divider()
    Button("Quit") { NSApp.terminate(nil) }
  }
}
