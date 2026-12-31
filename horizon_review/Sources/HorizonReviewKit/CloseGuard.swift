// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Asks before the window it is in closes, when there is something to ask.
struct CloseGuard: NSViewRepresentable {
  let question: @MainActor () -> String?

  func makeNSView(context: Context) -> GuardView { GuardView(question: question) }
  func updateNSView(_ view: GuardView, context: Context) { view.question = question }

  final class GuardView: NSView {
    var question: @MainActor () -> String?
    /// Whether to close all the same. Tests answer here; no alert is shown to them.
    var confirm: @MainActor (String) -> Bool = { question in
      let alert = NSAlert()
      alert.messageText = "Close the window?"
      alert.informativeText = question + " They are kept while the app runs, and lost when it quits."
      alert.addButton(withTitle: "Close")
      alert.addButton(withTitle: "Cancel")
      return alert.runModal() == .alertFirstButtonReturn
    }
    private var proxy: CloseDelegate?

    init(question: @escaping @MainActor () -> String?) {
      self.question = question
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard let window else { return }
      // SwiftUI sets its own delegate, at times after this view is in the window
      center.addObserver(self, selector: #selector(becameKey(_:)), name: NSWindow.didBecomeKeyNotification,
                         object: window)
      install(in: window)
    }

    @objc private func becameKey(_ notification: Notification) {
      if let window { install(in: window) }
    }

    func install(in window: NSWindow) {
      if let proxy, window.delegate === proxy { return }
      let proxy = CloseDelegate(original: window.delegate) { [weak self] in
        guard let self, let question = self.question() else { return true }
        return self.confirm(question)
      }
      self.proxy = proxy
      window.delegate = proxy
    }
  }
}

/// A window delegate that adds `windowShouldClose` to another one, and passes everything else on to it.
final class CloseDelegate: NSObject, NSWindowDelegate {
  private weak var original: (any NSWindowDelegate)?
  private let shouldClose: @MainActor () -> Bool

  init(original: (any NSWindowDelegate)?, shouldClose: @escaping @MainActor () -> Bool) {
    self.original = original
    self.shouldClose = shouldClose
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if original?.windowShouldClose?(sender) == false { return false }
    return shouldClose()
  }

  override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || (original?.responds(to: selector) ?? false)
  }

  override func forwardingTarget(for selector: Selector!) -> Any? {
    original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
  }
}
