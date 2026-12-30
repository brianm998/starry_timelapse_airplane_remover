// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class DecisionBarTests: XCTestCase {
  private let runner = FakeRunner()

  private func context() -> DecisionContext {
    runner.answer(answered(true, "done").output)
    let (model, store) = makeStore(FakeRunner())
    return DecisionContext(model: model, store: store, queue: makeQueue(runner))
  }

  private func assertNothingSent(_ context: DecisionContext, file: StaticString = #filePath,
                                 line: UInt = #line) async throws
  {
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertTrue(context.queue.entries.isEmpty, file: file, line: line)
    XCTAssertTrue(runner.calls.isEmpty, file: file, line: line)
  }

  func testNoPrecisionSendsNothing() async throws {
    let context = context()
    let submission = try decidable(self, "p0-a")
    let form = DecisionForm(submission)
    XCTAssertNil(form.precision)
    XCTAssertEqual(form.approveBlocked(submission), "Choose a precision to approve.")
    context.approve(submission, form)
    context.queue.add(.approve, submission, precision: nil, tags: [])
    try await assertNothingSent(context)
  }

  func testASubmissionThatCannotBeDecidedSendsNothing() async throws {
    let context = context()
    let submission = try decidable(self, "a", precision: "exact", canDecide: false)
    var form = DecisionForm(submission)
    XCTAssertEqual(form.approveBlocked(submission), "Cannot be decided: no reason was given")
    context.approve(submission, form)
    context.deny(submission, &form)
    XCTAssertFalse(form.confirmingDeny)
    form.confirmingDeny = true
    context.confirmDeny(submission, &form)
    try await assertNothingSent(context)
  }

  func testAnUnconfirmedDenySendsNothing() async throws {
    let context = context()
    let submission = try decidable(self, "a")
    var form = DecisionForm(submission)
    context.confirmDeny(submission, &form)
    context.deny(submission, &form)
    XCTAssertTrue(form.confirmingDeny)
    try await assertNothingSent(context)

    context.confirmDeny(submission, &form)
    try await eventually { self.runner.inputs == [#"{"decision":"reject","id":"a"}"#] }
  }

  func testApproveSendsTheChoicesAndMovesOn() async throws {
    let runner = FakeRunner()
    runner.answer(try SubmissionFixtures.answer([SubmissionFixtures.entry("a"), SubmissionFixtures.entry("b")]))
    let (model, store) = makeStore(runner)
    await store.refresh()
    let context = DecisionContext(model: model, store: store, queue: context().queue)
    let submission = try decidable(self, "a", precision: "approximate")
    var form = DecisionForm(submission)
    XCTAssertEqual(form.precision, "approximate", "the submitter's choice is preselected")
    form.tags.insert("water")
    model.selectedSubmission = "a"
    context.approve(submission, form)
    XCTAssertEqual(model.selectedSubmission, "b")
    try await eventually {
      self.runner.inputs == [#"{"decision":"accept","id":"a","precision":"approximate","tags":["water"]}"#]
    }
  }

  func testTagsNearDuplicatesAndTheDenyQuestion() throws {
    var entry = SubmissionFixtures.entry("a")
    entry["tags"] = ["snow", "aurora"]
    entry["sequence"] = "night"
    var submission = try SubmissionFixtures.submission(entry)
    XCTAssertEqual(DecisionForm.tagChoices(submission), DecisionForm.standardTags + ["aurora"])
    XCTAssertEqual(DecisionForm(submission).tags, ["snow", "aurora"])
    XCTAssertEqual(DecisionForm.denyQuestion(submission), "Deny night (a)? Its files are permanently deleted.")
    XCTAssertNil(DecisionForm.duplicateNote(submission))
    submission.findings.duplicateOf = ["p0-old": 2]
    XCTAssertNotNil(DecisionForm.duplicateNote(submission))
    var form = DecisionForm(submission)
    form.precision = "exact"
    XCTAssertNil(form.approveBlocked(submission), "a near-duplicate does not block")
  }
}
