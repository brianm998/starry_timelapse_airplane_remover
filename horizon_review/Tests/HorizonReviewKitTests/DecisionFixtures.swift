// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
func makeQueue(_ runner: FakeRunner, defaults: UserDefaults? = nil) -> DecisionQueue {
  let defaults = defaults ?? UserDefaults(suiteName: "horizon-review-\(UUID().uuidString)")!
  let settings = AppSettings(defaults: defaults, environment: [:], homeDirectory: "/Users/someone",
                             loginItem: FakeLoginItem())
  return DecisionQueue(settings: settings, runner: runner, defaults: defaults)
}

/// A submission whose folder holds a submission.json, in a temporary directory.
@MainActor
func decidable(_ test: XCTestCase, _ id: String, precision: String? = nil, canDecide: Bool = true) throws
  -> Submission
{
  let folder = try ImageFixtures.folder(test).appending(path: id)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data("{\"id\": \"\(id)\"}".utf8).write(to: folder.appending(path: "submission.json"))
  var entry = SubmissionFixtures.entry(id)
  entry["folder"] = folder.path
  entry["can_decide"] = canDecide
  if let precision { entry["precision"] = precision }
  return try SubmissionFixtures.submission(entry)
}

func answered(_ ok: Bool, _ message: String, output: String = "") -> ScriptResult {
  ScriptResult(status: ok ? 0 : 1,
               output: "{\"ok\": \(ok), \"message\": \"\(message)\", \"output\": \"\(output)\"}\n",
               errorOutput: "")
}
