// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import HorizonReviewKit

enum SubmissionFixtures {
  static let upload = "0123456789abcdef"
  static let draft = "p0-03_21_2026-m1x-1"

  /// What `review.py list --json` printed for the submissions of horizon_corpus/tests/test_review.py
  /// (one upload, one moving local draft), with the temporary root replaced by `/corpus`.
  static func listJSON() throws -> Data {
    try Data(contentsOf: try XCTUnwrap(Bundle.module.url(forResource: "list", withExtension: "json",
                                                          subdirectory: "Fixtures")))
  }

  static func document() throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: listJSON()) as? [String: Any])
  }

  /// A `list` answer holding these entries.
  static func answer(_ entries: [[String: Any]], githubError: String? = nil) throws -> String {
    let document: [String: Any] = ["schema": 1, "github_error": githubError as Any? ?? NSNull(),
                                   "submissions": entries]
    return String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
  }

  static func entry(_ id: String, created: String = "2026-12-20T10:00:00Z") -> [String: Any] {
    ["id": id, "folder": "/corpus/incoming/\(id)", "origin": "local", "created": created, "can_decide": true]
  }

  static func submission(_ entry: [String: Any]) throws -> Submission {
    try XCTUnwrap(try SubmissionList(json: Data(answer([entry]).utf8)).submissions.first)
  }
}

/// Answers `list --json` with what it was given; `hold()` makes the next run wait for `release()`.
final class FakeRunner: ScriptRunning, @unchecked Sendable {
  struct Failed: Error {}

  private let lock = NSLock()
  private var result: ScriptResult?
  private var holding = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var runs: [[String]] = []
  private var sent: [String] = []
  private var queued: [ScriptResult] = []

  var calls: [[String]] { lock.withLock { runs } }
  /// What each run that was given input got.
  var inputs: [String] { lock.withLock { sent } }
  /// Answers for the next runs, one each, ahead of `answer`.
  func queue(_ results: [ScriptResult]) { lock.withLock { queued = results } }

  func answer(_ output: String) { set(ScriptResult(status: 0, output: output, errorOutput: "")) }
  func set(_ result: ScriptResult?) { lock.withLock { self.result = result } }
  func hold() { lock.withLock { holding = true } }

  func release() {
    let resumed = lock.withLock {
      holding = false
      defer { waiting = [] }
      return waiting
    }
    resumed.forEach { $0.resume() }
  }

  func run(_ executable: String, arguments: [String], environment: [String: String],
           input: Data?) async throws -> ScriptResult
  {
    // the answer is what was set when the run started
    let answer = lock.withLock {
      runs.append([executable] + arguments + [environment["STAR_HORIZON_CORPUS"] ?? ""])
      if let input { sent.append(String(decoding: input, as: UTF8.self)) }
      return queued.isEmpty ? result : queued.removeFirst()
    }
    await withCheckedContinuation { continuation in
      let now = lock.withLock {
        if holding { waiting.append(continuation) }
        return !holding
      }
      if now { continuation.resume() }
    }
    guard let answer else { throw Failed() }
    return answer
  }
}

@MainActor
func makeStore(_ runner: FakeRunner, slowAfter: Duration = .seconds(60)) -> (AppModel, SubmissionStore) {
  let model = AppModel()
  let settings = AppSettings(defaults: UserDefaults(suiteName: "horizon-review-\(UUID().uuidString)")!,
                             environment: [:], homeDirectory: "/Users/someone", loginItem: FakeLoginItem())
  return (model, SubmissionStore(model: model, settings: settings, runner: runner, slowAfter: slowAfter))
}

/// Waits, on the main actor, until `ready` or five seconds have passed.
@MainActor
func eventually(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
  for _ in 0..<500 where !ready() {
    try await Task.sleep(for: .milliseconds(10))
  }
  XCTAssertTrue(ready(), "never happened", file: file, line: line)
}
