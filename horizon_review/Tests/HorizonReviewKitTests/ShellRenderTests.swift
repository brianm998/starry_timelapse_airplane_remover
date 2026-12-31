// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import XCTest
@testable import HorizonReviewKit

/// Views drawn into a bitmap with nothing on screen. A list only builds its rows inside a window, so each view
/// gets one that is never ordered in. Set `HORIZON_REVIEW_RENDERS` to a folder to keep the PNGs.
@MainActor
final class ShellRenderTests: XCTestCase {
  private func render(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws -> Data {
    let host = NSHostingView(rootView: view.frame(width: width, height: height)
      .background(Color.white)
      .environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    // A list builds its rows on a later turn of the run loop.
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)

    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try png.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }

    var colors: Set<String> = []
    for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
      for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
        colors.insert(bitmap.colorAt(x: x, y: y)?.description ?? "")
      }
    }
    XCTAssertGreaterThan(colors.count, 2, "\(name) rendered blank")
    return png
  }

  private func main(_ model: AppModel) -> MainView {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "horizon-review-render")!,
                               environment: [:], homeDirectory: "/Users/someone", loginItem: FakeLoginItem())
    return MainView(model: model, store: SubmissionStore(model: model, settings: settings, runner: FakeRunner()),
                    queue: makeQueue(FakeRunner()), source: FrameImageLoader())
  }

  func testEmptyStatesRender() throws {
    let incoming = try render(EmptyStateView(section: .incoming), width: 500, height: 300, name: "incoming")
    let corpus = try render(EmptyStateView(section: .corpus), width: 500, height: 300, name: "corpus")
    XCTAssertNotEqual(incoming, corpus)
  }

  func testSidebarRenders() throws {
    XCTAssertEqual(AppSection.allCases.map(\.title), ["Incoming", "Corpus"])
    let model = AppModel()
    let first = try render(SidebarView(model: model), width: 200, height: 200, name: "sidebar-incoming")
    model.selectedSection = .corpus
    let second = try render(SidebarView(model: model), width: 200, height: 200, name: "sidebar-corpus")
    XCTAssertNotEqual(first, second, "the selection should show")
  }

  func testMainWindowAndSettingsRender() throws {
    _ = try render(main(AppModel()), width: 800, height: 500, name: "main")
    let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "horizon-review-render")),
                               environment: [:], homeDirectory: "/Users/someone",
                               loginItem: FakeLoginItem())
    _ = try render(SettingsView(settings: settings), width: 560, height: 300, name: "settings")
  }

  func testWarningsRender() throws {
    let model = AppModel()
    let quiet = try render(main(model), width: 800, height: 500, name: "main-looking")
    model.apply(.scanned(CorpusScan(waiting: [IncomingSubmission(id: "a", kind: .moving, frameCount: 2)],
                                    drainStatus: .unreadable)), now: Date())
    model.apply(.unreachable, now: Date())
    let warned = try render(main(model), width: 800, height: 500, name: "main-warnings")
    XCTAssertNotEqual(quiet, warned)
  }

}
