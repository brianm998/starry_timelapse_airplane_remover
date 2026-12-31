// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

/// The incoming list and detail drawn into bitmaps, in windows that are never ordered in.
@MainActor
final class SubmissionRenderTests: XCTestCase {
  private func render(_ view: some View, width: CGFloat = 700, height: CGFloat = 600, name: String,
                      until ready: () -> Bool = { true }) async throws -> Data
  {
    let host = NSHostingView(rootView: view.frame(width: width, height: height, alignment: .top)
      .background(Color.white)
      .environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    for _ in 0..<200 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
      if ready() { break }
    }
    XCTAssertTrue(ready(), "\(name) never became ready")
    try await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try png.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
    return png
  }

  private func info(notes: String) throws -> SubmissionInfoView {
    var entry = SubmissionFixtures.entry("a")
    entry["notes"] = notes
    return SubmissionInfoView(submission: try SubmissionFixtures.submission(entry))
  }

  func testMarkdownInANoteIsShownLiterally() async throws {
    // Read as Markdown, both links would show as "here" and look the same.
    let first = try await render(try info(notes: "[here](https://one.example)"), name: "note-one")
    let second = try await render(try info(notes: "[here](https://two.example)"), name: "note-two")
    XCTAssertNotEqual(first, second)
    // and emphasis would drop its asterisks and look like the plain word
    let stars = try await render(try info(notes: "**bold**"), name: "note-stars")
    let bold = try await render(try info(notes: "bold"), name: "note-bold")
    XCTAssertNotEqual(stars, bold)
    let same = try await render(try info(notes: "bold"), name: "note-bold-again")
    XCTAssertEqual(bold, same, "the comparison means something only if a render repeats")
  }

  func testTheChecksAndTheReasonRender() async throws {
    let list = try SubmissionList(json: SubmissionFixtures.listJSON())
    let draft = list.submissions[1]
    let full = try await render(SubmissionInfoView(submission: draft), name: "info")
    let linked = try await render(SubmissionInfoView(submission: draft, showSample: { _ in }), name: "info-linked")
    XCTAssertNotEqual(full, linked, "the link to the sample is hidden until there is somewhere to go")
    var refused = draft
    refused.canDecide = false
    refused.whyNot = "it has no open issue to carry the decision"
    let runner = FakeRunner()
    let (model, store) = makeStore(runner)
    let context = DecisionContext(model: model, store: store, queue: makeQueue(runner))
    let bar = try await render(DecisionBar(submission: draft, context: context), name: "bar")
    let why = try await render(DecisionBar(submission: refused, context: context), name: "bar-why-not")
    XCTAssertNotEqual(bar, why)

    var failed = draft
    failed.folder = "/nowhere"
    context.queue.add(.deny, failed, precision: nil, tags: [])
    let entry = { context.queue.entry(failed.id) }
    let status = try await render(DecisionBar(submission: failed, context: context), name: "bar-failed") {
      if case .failed = entry()?.state { true } else { false }
    }
    XCTAssertNotEqual(bar, status)
  }

  func testTheListAndDetailRenderFromFiles() async throws {
    let root = try ImageFixtures.folder(self)
    let folder = root.appending(path: "incoming/a")
    let frame = try ImageFixtures.image(width: 300, height: 200, bits: 8, channels: 3) { _, y in
      [60, 90, y < 100 ? 220 : 30]
    }
    let mask = try ImageFixtures.image(width: 300, height: 200, bits: 8, channels: 1) { _, y in [y < 100 ? 255 : 0] }
    try ImageFixtures.write(frame, to: folder.appending(path: "frames/a.tif"), type: .tiff)
    try ImageFixtures.write(mask, to: folder.appending(path: "masks/a.tif"), type: .tiff)
    var entry = SubmissionFixtures.entry("a")
    entry["folder"] = folder.path
    entry["sequence"] = "seq"
    entry["frames"] = [["name": "a.tif", "file": "frames/a.tif", "role": "masked"]]
    entry["masks"] = [["applies_to": "a.tif", "file": "masks/a.tif"]]

    let runner = FakeRunner()
    runner.answer(try SubmissionFixtures.answer([entry], githubError: "no token"))
    let (model, store) = makeStore(runner)
    let loader = FrameImageLoader(thumbnailFolder: root.appending(path: "thumbnails"))
    model.open(submission: "a")
    let view = IncomingView(model: model, store: store, queue: makeQueue(runner), source: loader)
    _ = try await render(view, width: 1000, height: 800, name: "incoming-detail") { store.selected != nil }
  }

  func testTheEmptyStateSaysWhenTheDrainLastRan() async throws {
    let runner = FakeRunner()
    runner.answer(try SubmissionFixtures.answer([]))
    let (model, store) = makeStore(runner)
    await store.refresh()
    let unknown = try await render(IncomingEmptyView(model: model, store: store), name: "empty")
    let status = #"{"schema": 1, "finished_at": "2026-12-28T10:00:00Z", "ok": true, "errors": []}"#
    model.apply(.scanned(CorpusScan(waiting: [], drainStatus: .contents(Data(status.utf8)))), now: Date())
    XCTAssertNotNil(model.drain.lastRun)
    let known = try await render(IncomingEmptyView(model: model, store: store), name: "empty-drain")
    XCTAssertNotEqual(unknown, known)
  }
}
