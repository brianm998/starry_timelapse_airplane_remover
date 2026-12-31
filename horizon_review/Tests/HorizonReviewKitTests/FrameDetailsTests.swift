// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import XCTest
@testable import HorizonReviewKit

@MainActor
final class FrameDetailsTests: XCTestCase {
  /// A moving submission of `count` painted frames and one extra.
  private func entry(count: Int = 3, precision: String = "exact", tags: [String] = ["snow"],
                     kind: String = "moving") throws -> [String: Any]
  {
    let folder = try ImageFixtures.folder(self)
    try Data("{}".utf8).write(to: folder.appending(path: "submission.json"))
    var entry = SubmissionFixtures.entry("a")
    entry["folder"] = folder.path
    entry["kind"] = kind
    if !precision.isEmpty { entry["precision"] = precision }
    entry["tags"] = tags
    let names = (0..<count).map { "f\($0).tif" }
    entry["frames"] = names.map { ["name": $0, "file": "frames/\($0)", "role": "masked"] }
      + [["name": "x.tif", "file": "frames/x.tif", "role": "extra"]]
    entry["masks"] = names.map {
      ["applies_to": $0, "file": "masks/\($0)", "precision": precision, "tags": tags] as [String: Any]
    }
    return entry
  }

  private func moving(count: Int = 3, precision: String = "exact", tags: [String] = ["snow"],
                      kind: String = "moving") throws -> Submission
  {
    try SubmissionFixtures.submission(entry(count: count, precision: precision, tags: tags, kind: kind))
  }

  /// What approving `form` sends to `review.py decide`.
  private func request(_ form: DecisionForm, _ submission: Submission) async throws -> [String: Any] {
    let runner = FakeRunner()
    runner.answer(answered(true, "done").output)
    let (model, store) = makeStore(FakeRunner())
    let context = DecisionContext(model: model, store: store, queue: makeQueue(runner))
    context.approve(submission, form)
    try await eventually { runner.inputs.count == 1 }
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(runner.inputs[0].utf8)) as? [String: Any])
  }

  // A1
  func testSetAllThenOneCorrectionListsEveryMask() async throws {
    let submission = try moving(precision: "")
    var form = DecisionForm(submission)
    form.setPrecision("exact", of: nil)
    form.setTag("moon", true, of: nil)
    let key = try XCTUnwrap(form.key(forItem: "frames/f1.tif", in: submission))
    form.setPrecision("approximate", of: key)
    form.setTag("snow", false, of: key)

    let sent = try await request(form, submission)
    XCTAssertNil(sent["precision"])
    XCTAssertNil(sent["tags"])
    let frames = try XCTUnwrap(sent["frames"] as? [[String: Any]])
    XCTAssertEqual(frames.map { $0["applies_to"] as? String }, ["f0.tif", "f1.tif", "f2.tif"])
    XCTAssertEqual(frames.map { $0["precision"] as? String }, ["exact", "approximate", "exact"])
    XCTAssertEqual(frames.map { $0["tags"] as? [String] }, [["moon", "snow"], ["moon"], ["moon", "snow"]])
  }

  // A2
  func testUniformUnchangedValuesSendNoFrames() async throws {
    let submission = try moving()
    var form = DecisionForm(submission)
    // changed and changed back
    form.setPrecision("approximate", of: "f0.tif")
    XCTAssertNotNil(form.sentFrames)
    form.setPrecision("exact", of: "f0.tif")
    XCTAssertNil(form.sentFrames)

    let sent = try await request(form, submission)
    XCTAssertNil(sent["frames"])
    XCTAssertEqual(sent["precision"] as? String, "exact")
    XCTAssertEqual(sent["tags"] as? [String], ["snow"])
  }

  func testAUniformChangeFromWhatWasSubmittedSendsFrames() throws {
    var form = DecisionForm(try moving())
    form.setPrecision("approximate", of: nil)
    XCTAssertEqual(form.sentFrames?.map(\.precision), ["approximate", "approximate", "approximate"])
  }

  // A3
  func testMixedShowsAndALackingPrecisionBlocksApprove() async throws {
    let submission = try moving(precision: "")
    var form = DecisionForm(submission)
    XCTAssertEqual(form.approveBlocked(submission), "3 frames have no precision.")
    XCTAssertEqual(form.firstLacking(in: submission), "frames/f0.tif")

    form.setPrecision("exact", of: "f0.tif")
    XCTAssertTrue(form.isPrecisionMixed(of: nil))
    XCTAssertNil(form.precision(of: nil), "no one of the values")
    form.setPrecision("approximate", of: "f2.tif")
    XCTAssertEqual(form.approveBlocked(submission), "1 frame has no precision.")
    XCTAssertEqual(form.firstLacking(in: submission), "frames/f1.tif")
    XCTAssertFalse(form.isPrecisionMixed(of: "f2.tif"))

    form.setTag("moon", true, of: "f0.tif")
    XCTAssertEqual(form.state(of: "moon", in: nil), .mixed)
    XCTAssertEqual(form.state(of: "snow", in: nil), .on)
    XCTAssertEqual(form.state(of: "water", in: nil), .off)

    let runner = FakeRunner()
    let (model, store) = makeStore(FakeRunner())
    let context = DecisionContext(model: model, store: store, queue: makeQueue(runner))
    context.approve(submission, form)
    XCTAssertTrue(context.queue.entries.isEmpty)

    form.setPrecision("exact", of: "f1.tif")
    XCTAssertNil(form.approveBlocked(submission))
    XCTAssertNil(form.firstLacking(in: submission))
  }

  // A4
  func testAStationaryOrSingleMaskSubmissionHasNoScope() throws {
    XCTAssertTrue(DecisionForm(try moving()).showsScope)
    XCTAssertFalse(DecisionForm(try moving(count: 1)).showsScope)
    let stationary = try moving(kind: "stationary")
    XCTAssertFalse(DecisionForm(stationary).showsScope)
    XCTAssertNil(DecisionForm(stationary).sentFrames)
    XCTAssertEqual(DecisionForm(stationary).marks(in: stationary), [:])
  }

  func testTheStripMarksApproximateAndChangedFrames() throws {
    var entry = try entry()
    var masks = try XCTUnwrap(entry["masks"] as? [[String: Any]])
    masks[0]["precision"] = "approximate"
    entry["masks"] = masks
    let submission = try SubmissionFixtures.submission(entry)
    var form = DecisionForm(submission)
    XCTAssertEqual(form.marks(in: submission), ["frames/f0.tif": [.approximate]])
    XCTAssertNotNil(form.sentFrames, "the submitted frames differ from each other")
    form.setTag("moon", true, of: "f1.tif")
    XCTAssertEqual(form.marks(in: submission), ["frames/f0.tif": [.approximate], "frames/f1.tif": [.changed]])
    XCTAssertNil(form.key(forItem: "frames/x.tif", in: submission), "an extra frame has no mask")
  }

  func testChangesAreKeptUntilTheSubmissionChangesOrIsDecided() async throws {
    var entry = try entry()
    let runner = FakeRunner()
    runner.answer(try SubmissionFixtures.answer([entry]))
    let (_, store) = makeStore(runner)
    await store.refresh()
    var submission = try XCTUnwrap(store.submissions.first)
    var form = store.form(for: submission)
    form.setPrecision("approximate", of: "f1.tif")
    store.keep(form, for: submission)

    await store.refresh()
    XCTAssertEqual(store.form(for: try XCTUnwrap(store.submissions.first)), form)
    // the checks changing is not the submission changing
    submission.findings.lines = ["soft darkSky: x"]
    XCTAssertEqual(store.form(for: submission), form)
    form.reset()
    XCTAssertEqual(form, DecisionForm(submission))

    entry["notes"] = "again"
    runner.answer(try SubmissionFixtures.answer([entry]))
    await store.refresh()
    let changed = try XCTUnwrap(store.submissions.first)
    XCTAssertFalse(store.form(for: changed).isChanged)

    var next = store.form(for: changed)
    next.setPrecision("approximate", of: nil)
    store.keep(next, for: changed)
    store.remove(changed.id)
    XCTAssertFalse(store.form(for: changed).isChanged)
  }

  func testFramesSurviveARestart() async throws {
    let suite = "horizon-review-frames-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let submission = try moving()
    var form = DecisionForm(submission)
    form.setPrecision("approximate", of: "f1.tif")
    let failing = FakeRunner()
    failing.queue([answered(false, "no")])
    let first = makeQueue(failing, defaults: defaults)
    first.add(.approve, submission, precision: form.sentPrecision, tags: form.sentTags(submission),
              frames: form.sentFrames)
    try await eventually { failing.inputs.count == 1 }

    let other = FakeRunner()
    other.queue([answered(true, "done")])
    let second = makeQueue(other, defaults: defaults)
    XCTAssertEqual(second.entry("a")?.frames, form.sentFrames)
    second.retry("a")
    try await eventually { other.inputs.count == 1 }
    XCTAssertEqual(other.inputs, failing.inputs)
  }

  /// Offscreen: the bar draws differently with a scope switch and per-frame values.
  func testTheBarRenders() throws {
    let runner = FakeRunner()
    let (model, store) = makeStore(runner)
    let context = DecisionContext(model: model, store: store, queue: makeQueue(runner))
    func render(_ submission: Submission) throws -> Data {
      let host = NSHostingView(rootView: DecisionBar(submission: submission, context: context)
        .frame(width: 700, height: 300, alignment: .top))
      host.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
      host.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
        try png.write(to: URL(filePath: folder).appending(path: "frames-\(submission.kind ?? "")-"
          + "\(submission.masks.count).png"))
      }
      return png
    }
    let submission = try moving()
    let plain = try render(submission)
    var form = DecisionForm(submission)
    form.setPrecision("approximate", of: "f1.tif")
    context.keep(form, for: submission)
    XCTAssertNotEqual(try render(submission), plain)
  }
}
