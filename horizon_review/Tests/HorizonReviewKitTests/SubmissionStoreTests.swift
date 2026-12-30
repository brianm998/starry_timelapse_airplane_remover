// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class SubmissionStoreTests: XCTestCase {
  private typealias Fixtures = SubmissionFixtures

  func testTheCommandsOutputDecodes() throws {
    let list = try SubmissionList(json: Fixtures.listJSON())
    XCTAssertNil(list.githubError)
    XCTAssertEqual(list.unreadable, 0)
    XCTAssertEqual(list.submissions.map(\.id), [Fixtures.upload, Fixtures.draft])
    let upload = list.submissions[0], draft = list.submissions[1]
    XCTAssertTrue(upload.isUpload)
    XCTAssertEqual(upload.issueLink?.absoluteString, "https://github.com/brianm998/star-horizon-test-data/issues/1")
    XCTAssertFalse(upload.hasWarning)
    XCTAssertEqual([draft.kind, draft.format, draft.resolution], ["moving", "tiff", "8×4"])
    XCTAssertEqual([draft.bitDepth, draft.frameCount], [16, 885])
    XCTAssertEqual(draft.tags, ["snow", "trees_near"])
    XCTAssertEqual(draft.importProblems, ["frame 7 is missing"])
    XCTAssertEqual(draft.findings.duplicateOf, ["p0-old": 2])
    XCTAssertEqual(draft.findings.firstFit.map(\.bad), [true])
    XCTAssertEqual(draft.findings.lines.count, 2)
    XCTAssertEqual(draft.paintedFrames.count, 2)
    XCTAssertTrue(draft.hasWarning)
    XCTAssertNil(draft.issueLink)
    XCTAssertNotNil(draft.createdDate)
  }

  func testUnknownKeysAndOneBadEntryLoseNothingElse() throws {
    var document = try Fixtures.document()
    var entries = try XCTUnwrap(document["submissions"] as? [[String: Any]])
    entries[0]["added_later"] = ["deep": [1, 2]]
    entries[0]["width"] = "eight"
    var frames = try XCTUnwrap(entries[1]["frames"] as? [Any])
    frames.append("not a frame")
    entries[1]["frames"] = frames
    document["added_later"] = true
    document["submissions"] = [entries[0], ["folder": "/no/id"], "nonsense", entries[1]] as [Any]
    let list = try SubmissionList(json: JSONSerialization.data(withJSONObject: document))
    XCTAssertEqual(list.submissions.map(\.id), [Fixtures.upload, Fixtures.draft])
    XCTAssertEqual(list.unreadable, 2)
    XCTAssertNil(list.submissions[0].width)
    XCTAssertEqual(list.submissions[1].frames.count, 2)
  }

  func testOnlyHttpsGitHubAddressesAreLinks() throws {
    for address in ["http://github.com/a/b/issues/1", "https://github.com.evil.example/a", "file:///etc/passwd",
                    "https://user@github.com/a", "https://evil.example/github.com"]
    {
      var entry = Fixtures.entry("a")
      entry["origin"] = "github"
      entry["issue_url"] = address
      XCTAssertNil(try Fixtures.submission(entry).issueLink, address)
    }
  }

  func testRefreshRunsTheCommandFromTheCheckout() async throws {
    let runner = FakeRunner()
    runner.answer(String(decoding: try Fixtures.listJSON(), as: UTF8.self))
    let (_, store) = makeStore(runner)
    await store.refresh()
    XCTAssertEqual(runner.calls, [["/usr/bin/python3",
                                   "/Users/someone/git/nighttime_timelapse_airplane_remover/horizon_corpus/review.py",
                                   "list", "--json", "/mammoth/star_horizon_test_data"]])
    XCTAssertTrue(store.hasLoaded)
    XCTAssertEqual(store.sorted.map(\.id), [Fixtures.draft, Fixtures.upload], "newest first")
    store.sort = .oldest
    XCTAssertEqual(store.sorted.map(\.id), [Fixtures.upload, Fixtures.draft])
  }

  func testAFailedRunKeepsTheListAndSaysWhy() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([Fixtures.entry("a")]))
    let (_, store) = makeStore(runner)
    await store.refresh()

    runner.set(ScriptResult(status: 1, output: "", errorOutput: "noise\nreview failed: corpus not found\n"))
    await store.refresh()
    XCTAssertEqual(store.error, "The list command exited 1: review failed: corpus not found")
    XCTAssertEqual(store.submissions.map(\.id), ["a"])

    runner.answer("not json")
    await store.refresh()
    XCTAssertEqual(store.error, "The list command's answer could not be read.")
    runner.answer(#"{"schema": 2, "submissions": []}"#)
    await store.refresh()
    XCTAssertEqual(store.error, "The list command's answer is of a version this app does not know.")
    runner.set(nil)
    await store.refresh()
    XCTAssertTrue(store.error?.hasPrefix("Could not run the list command") == true)
    XCTAssertEqual(store.submissions.map(\.id), ["a"])

    runner.answer(try Fixtures.answer([Fixtures.entry("b")], githubError: "502"))
    await store.refresh()
    XCTAssertNil(store.error)
    XCTAssertEqual(store.githubError, "502")
    XCTAssertEqual(store.submissions.map(\.id), ["b"])
  }

  func testASlowRunKeepsTheListAndSaysSo() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([Fixtures.entry("a")]))
    let (_, store) = makeStore(runner, slowAfter: .milliseconds(50))
    await store.refresh()

    runner.hold()
    runner.answer(try Fixtures.answer([Fixtures.entry("b")]))
    let run = Task { await store.refresh() }
    try await eventually { store.error != nil }
    XCTAssertTrue(store.isRefreshing)
    XCTAssertEqual(store.submissions.map(\.id), ["a"])
    XCTAssertEqual(store.error, "The list command has not answered yet. Is the NAS mounted?")

    runner.release()
    await run.value
    XCTAssertNil(store.error)
    XCTAssertFalse(store.isRefreshing)
    XCTAssertEqual(store.submissions.map(\.id), ["b"])
  }

  func testOneRunAtATimeAndACallDuringOneQueuesOneMore() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([]))
    let (_, store) = makeStore(runner)
    runner.hold()
    let first = Task { await store.refresh() }
    try await eventually { runner.calls.count == 1 }
    let second = Task { await store.refresh() }
    let third = Task { await store.refresh() }
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.calls.count, 1)
    runner.release()
    await first.value
    await second.value
    await third.value
    XCTAssertEqual(runner.calls.count, 2)
  }

  func testANotifiedSelectionLoadsTheListAndSurvivesARefresh() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([Fixtures.entry("a"), Fixtures.entry("b")]))
    let (model, store) = makeStore(runner)
    model.open(submission: "b")
    await store.showSelection()
    XCTAssertEqual(store.selected?.id, "b")
    await store.refresh()
    XCTAssertEqual(model.selectedSubmission, "b")
    await store.showSelection()
    XCTAssertEqual(runner.calls.count, 2, "nothing to load when it is listed")
  }

  func testASubmissionThatDisappearsClearsTheSelection() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([Fixtures.entry("a"), Fixtures.entry("b")]))
    let (model, store) = makeStore(runner)
    await store.refresh()
    model.selectedSubmission = "b"

    // a failed run clears nothing
    runner.set(nil)
    await store.refresh()
    XCTAssertEqual(model.selectedSubmission, "b")

    runner.answer(try Fixtures.answer([Fixtures.entry("a")]))
    await store.refresh()
    XCTAssertNil(model.selectedSubmission)

    // one that was never there, asked for before the run began
    model.selectedSubmission = "gone"
    await store.showSelection()
    XCTAssertNil(model.selectedSubmission)
  }

  func testASelectionMadeWhileARunIsGoingGetsAnotherRun() async throws {
    let runner = FakeRunner()
    runner.answer(try Fixtures.answer([Fixtures.entry("a")]))
    let (model, store) = makeStore(runner)
    await store.refresh()

    runner.hold()
    let run = Task { await store.refresh() }
    try await eventually { runner.calls.count == 2 }
    // the notification is newer than the run in flight
    model.open(submission: "new")
    runner.answer(try Fixtures.answer([Fixtures.entry("a"), Fixtures.entry("new")]))
    runner.release()
    await run.value
    XCTAssertEqual(store.selected?.id, "new")
    XCTAssertEqual(runner.calls.count, 3)
  }
}
