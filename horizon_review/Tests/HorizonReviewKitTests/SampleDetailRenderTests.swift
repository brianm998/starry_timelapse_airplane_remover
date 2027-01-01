// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import XCTest
@testable import HorizonReviewKit

/// A sample's detail drawn into a bitmap, in a window that is never ordered in.
@MainActor
final class SampleDetailRenderTests: XCTestCase {
  private func render(_ view: some View, name: String) async throws -> (png: Data, editable: [String]) {
    let host = NSHostingView(rootView: view.frame(width: 900, height: 900)
      .background(Color.white)
      .environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    for _ in 0..<25 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try png.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
    return (png, editableTexts(host))
  }

  private func editableTexts(_ view: NSView) -> [String] {
    let own = (view as? NSTextField).flatMap { $0.isEditable ? [$0.stringValue] : nil } ?? []
    return own + view.subviews.flatMap(editableTexts)
  }

  private var edits: CatalogEditor {
    CatalogEditor(runner: FakeCatalogScript(), folders: { ("/nas", "/star") })
  }

  private func sample(_ changes: [String: Any] = [:]) -> CorpusSample {
    CorpusFixtures.samples([CorpusFixtures.entry("a", changes)])[0]
  }

  private func detail(_ sample: CorpusSample, sameScene: [CorpusSample] = []) -> CorpusDetailView {
    CorpusDetailView(sample: sample, images: FrameImageLoader(), edits: edits, cameras: ["Sony a9"],
                     sameScene: sameScene, close: {})
  }

  func testOnlyTheCameraAndTheNotesCanBeChanged() async throws {
    let shown = sample(["tags": ["snow"], "owner_notes": "tripod moved", "scene_group": "group"])
    let rendered = try await render(detail(shown), name: "sample-detail")
    XCTAssertEqual(rendered.editable.sorted(), ["Sony a9", "tripod moved"])
    let facts = Dictionary(uniqueKeysWithValues: detail(shown).facts)
    XCTAssertEqual(facts["Precision"], "exact")
    XCTAssertEqual(facts["Tags"], "snow")
    XCTAssertEqual(facts["Sequence length"], "1")
    XCTAssertEqual(facts["Id"], "a")
  }

  func testHoldoutShootNameAndSameSceneShow() async throws {
    let plain = try await render(detail(sample()), name: "sample-plain")
    let holdout = try await render(detail(sample(["split": "holdout"])), name: "sample-holdout")
    let named = try await render(detail(sample(["camera_source": "name"])), name: "sample-named")
    let others = CorpusFixtures.samples([CorpusFixtures.entry("b")])
    let scene = try await render(detail(sample(), sameScene: others), name: "sample-scene")
    let again = try await render(detail(sample()), name: "sample-plain-again")
    XCTAssertEqual(plain.png, again.png, "the comparisons mean something only if a render repeats")
    XCTAssertNotEqual(plain.png, holdout.png)
    XCTAssertNotEqual(plain.png, named.png)
    XCTAssertNotEqual(plain.png, scene.png)
  }

  func testTheIncomingDetailHasTheTwoFields() async throws {
    var entry = SubmissionFixtures.entry("a")
    entry["camera"] = "Sony FX3"
    entry["owner_notes"] = "mine"
    let submission = try SubmissionFixtures.submission(entry)
    let view = SubmissionInfoView(submission: submission, edits: edits)
    let rendered = try await render(view, name: "info-catalog")
    XCTAssertEqual(rendered.editable.sorted(), ["Sony FX3", "mine"])
  }
}
