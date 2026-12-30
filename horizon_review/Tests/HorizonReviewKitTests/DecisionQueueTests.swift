// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class DecisionQueueTests: XCTestCase {
  private func failure(_ queue: DecisionQueue, _ id: String) -> String? {
    if case let .failed(message, _) = queue.entry(id)?.state { message } else { nil }
  }

  func testRequestsMatchTheChoicesOneAtATimeAndInOrder() async throws {
    let runner = FakeRunner()
    runner.queue([answered(true, "Accepted a. MASON task #7 lands its manifest entry and baseline."),
                  answered(true, "Rejected b."), answered(true, "Accepted c.")])
    runner.hold()
    let queue = makeQueue(runner)
    var done: [String] = []
    queue.succeeded = { done.append($0) }
    queue.add(.approve, try decidable(self, "a"), precision: "approximate", tags: ["moon", "snow"])
    queue.add(.deny, try decidable(self, "b"), precision: "exact", tags: ["moon"])
    queue.add(.approve, try decidable(self, "c"), precision: "exact", tags: [])
    try await eventually { runner.calls.count == 1 }
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.calls.count, 1)
    XCTAssertEqual(queue.entries.map(\.stateLabel), ["Approving…", "Waiting", "Waiting"])

    // the running one stays
    queue.remove("a")
    XCTAssertNotNil(queue.entry("a"))

    runner.release()
    try await eventually { done.count == 3 }
    XCTAssertEqual(done, ["a", "b", "c"])
    XCTAssertEqual(runner.inputs, [
      #"{"decision":"accept","id":"a","precision":"approximate","tags":["moon","snow"]}"#,
      #"{"decision":"reject","id":"b"}"#,
      #"{"decision":"accept","id":"c","precision":"exact","tags":[]}"#,
    ])
    XCTAssertEqual(runner.calls[0], ["/usr/bin/python3",
                                     "/Users/someone/git/nighttime_timelapse_airplane_remover/horizon_corpus/review.py",
                                     "decide", "--json", "/mammoth/star_horizon_test_data"])
    XCTAssertTrue(queue.entries.isEmpty)
    XCTAssertEqual(queue.notices.first, "Accepted a. MASON task #7 lands its manifest entry and baseline.")
  }

  func testAWaitingDecisionCanBeTakenBack() async throws {
    let runner = FakeRunner()
    runner.queue([answered(true, "one"), answered(true, "two")])
    runner.hold()
    let queue = makeQueue(runner)
    queue.add(.deny, try decidable(self, "a"), precision: nil, tags: [])
    queue.add(.deny, try decidable(self, "b"), precision: nil, tags: [])
    queue.remove("b")
    try await eventually { runner.calls.count == 1 }
    runner.release()
    try await eventually { queue.entries.isEmpty }
    XCTAssertEqual(runner.calls.count, 1)
  }

  func testAFailureKeepsItsMessageAndTheNextStillRuns() async throws {
    let runner = FakeRunner()
    runner.queue([answered(false, "ingest accept failed", output: "why"),
                  ScriptResult(status: 2, output: "", errorOutput: "noise\nTraceback: boom\n"),
                  answered(true, "Rejected c.")])
    let queue = makeQueue(runner)
    for id in ["a", "b", "c"] {
      queue.add(.deny, try decidable(self, id), precision: nil, tags: [])
    }
    try await eventually { queue.entries.count == 2 && queue.notices == ["Rejected c."] }
    XCTAssertEqual(queue.entry("a")?.state, .failed(message: "ingest accept failed", output: "why"))
    XCTAssertEqual(failure(queue, "b"), "The decide command exited 2: Traceback: boom")

    // nothing is retried by itself
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.calls.count, 3)

    runner.queue([answered(true, "Rejected a.")])
    queue.retry("a")
    try await eventually { queue.entry("a") == nil }
    XCTAssertEqual(runner.inputs.last, #"{"decision":"reject","id":"a"}"#)
    queue.remove("b")
    XCTAssertTrue(queue.entries.isEmpty)
  }

  func testARestartRunsNothingByItself() async throws {
    let suite = "horizon-review-restart-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let runner = FakeRunner()
    runner.queue([answered(false, "no")])
    let first = makeQueue(runner, defaults: defaults)
    first.add(.deny, try decidable(self, "failed"), precision: nil, tags: [])
    try await eventually { self.failure(first, "failed") != nil }
    runner.hold()
    first.add(.approve, try decidable(self, "running"), precision: "exact", tags: ["moon"])
    first.add(.deny, try decidable(self, "waiting"), precision: nil, tags: [])
    XCTAssertNotNil(first.quitQuestion)
    try await eventually { runner.calls.count == 2 }

    let other = FakeRunner()
    other.queue([answered(true, "Accepted running.")])
    let second = makeQueue(other, defaults: defaults)
    XCTAssertEqual(second.entries.map(\.id), ["failed", "running", "waiting"])
    XCTAssertEqual(second.entries.map(\.stateLabel), ["Failed", "Failed", "Failed"])
    XCTAssertEqual(failure(second, "failed"), "no")
    XCTAssertEqual(failure(second, "running"), "not finished: check and retry")
    XCTAssertEqual(failure(second, "waiting"), "not finished: check and retry")
    XCTAssertNil(second.quitQuestion)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertTrue(other.calls.isEmpty)

    second.retry("running")
    try await eventually { second.entry("running") == nil }
    XCTAssertEqual(other.inputs, [#"{"decision":"accept","id":"running","precision":"exact","tags":["moon"]}"#])
    runner.release()
  }

  func testASubmissionThatChangedAfterTheDecisionIsNotDecided() async throws {
    let runner = FakeRunner()
    runner.answer(answered(true, "done").output)
    let queue = makeQueue(runner)
    let submission = try decidable(self, "a")
    let seen = SubmissionDigest.read(folder: submission.folder)
    _ = try await seen.value
    try Data("{}".utf8).write(to: URL(filePath: submission.folder).appending(path: "submission.json"))

    queue.add(.deny, submission, precision: nil, tags: [], seen: seen)
    try await eventually { self.failure(queue, "a") != nil }
    XCTAssertEqual(failure(queue, "a"), "changed since you decided")
    XCTAssertTrue(runner.calls.isEmpty)
  }

  func testAChangeWhileItWaitsIsNoticedWhenItsTurnComes() async throws {
    let runner = FakeRunner()
    runner.answer(answered(true, "done").output)
    runner.hold()
    let queue = makeQueue(runner)
    queue.add(.deny, try decidable(self, "first"), precision: nil, tags: [])
    let submission = try decidable(self, "b")
    let seen = SubmissionDigest.read(folder: submission.folder)
    _ = try await seen.value
    queue.add(.deny, submission, precision: nil, tags: [], seen: seen)
    try await eventually { runner.calls.count == 1 }
    try FileManager.default.removeItem(at: URL(filePath: submission.folder).appending(path: "submission.json"))
    runner.release()
    try await eventually { self.failure(queue, "b") != nil }
    XCTAssertTrue(failure(queue, "b")?.hasPrefix("submission.json could not be read") == true)
    XCTAssertEqual(runner.calls.count, 1)
  }

  func testTheNextUndecidedSubmissionAndAKeptSelection() async throws {
    let runner = FakeRunner()
    runner.hold()
    let queue = makeQueue(runner)
    let list = try ["a", "b", "c"].map { try decidable(self, $0) }
    queue.add(.deny, list[1], precision: nil, tags: [])
    XCTAssertEqual(queue.nextUndecided(after: "a", in: list), "c")
    XCTAssertEqual(queue.nextUndecided(after: "c", in: list), "a")
    queue.add(.deny, list[0], precision: nil, tags: [])
    XCTAssertNil(queue.nextUndecided(after: "c", in: list))

    let listRunner = FakeRunner()
    listRunner.answer(try SubmissionFixtures.answer([]))
    let (model, store) = makeStore(listRunner)
    store.keeps = { queue.entry($0) != nil }
    model.selectedSubmission = "a"
    await store.refresh()
    XCTAssertEqual(model.selectedSubmission, "a", "a decision to show keeps it selected")
    runner.set(nil)
    runner.release()
  }
}
