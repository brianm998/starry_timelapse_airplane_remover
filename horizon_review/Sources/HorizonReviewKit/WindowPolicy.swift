// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Switches the app between a menu bar accessory and a regular app. Behind a protocol so tests never
/// activate anything.
@MainActor
public protocol ActivationControlling {
  /// `true`: Dock icon and menus. `false`: menu bar icon only.
  func setRegular(_ regular: Bool)
}

public struct SystemActivation: ActivationControlling {
  public init() {}

  public func setRegular(_ regular: Bool) {
    NSApp.setActivationPolicy(regular ? .regular : .accessory)
    if regular { NSApp.activate() }
  }
}

/// The app is regular while any of its windows is open, and an accessory when the last one closes.
@MainActor
public final class WindowPolicy {
  public static let shared = WindowPolicy(activation: SystemActivation())

  private let activation: any ActivationControlling
  private var openWindows: Set<ObjectIdentifier> = []

  public init(activation: any ActivationControlling) {
    self.activation = activation
  }

  public func windowOpened(_ id: ObjectIdentifier) {
    let wasEmpty = openWindows.isEmpty
    openWindows.insert(id)
    if wasEmpty { activation.setRegular(true) }
  }

  public func windowClosed(_ id: ObjectIdentifier) {
    guard openWindows.remove(id) != nil else { return }
    if openWindows.isEmpty { activation.setRegular(false) }
  }
}

/// Reports the window a view is in to `WindowPolicy`.
struct WindowTracker: NSViewRepresentable {
  func makeNSView(context: Context) -> TrackingView { TrackingView() }
  func updateNSView(_ view: TrackingView, context: Context) {}

  final class TrackingView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard let window else { return }
      // SwiftUI may show a closed window again without moving this view, so watch it becoming key too.
      center.addObserver(self, selector: #selector(opened(_:)),
                         name: NSWindow.didBecomeKeyNotification, object: window)
      center.addObserver(self, selector: #selector(closing(_:)),
                         name: NSWindow.willCloseNotification, object: window)
      WindowPolicy.shared.windowOpened(ObjectIdentifier(window))
    }

    @objc private func opened(_ notification: Notification) {
      guard let window = notification.object as? NSWindow else { return }
      WindowPolicy.shared.windowOpened(ObjectIdentifier(window))
    }

    @objc private func closing(_ notification: Notification) {
      guard let window = notification.object as? NSWindow else { return }
      WindowPolicy.shared.windowClosed(ObjectIdentifier(window))
    }
  }
}
