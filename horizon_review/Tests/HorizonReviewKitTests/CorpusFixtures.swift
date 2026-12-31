// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import HorizonReviewKit

/// Listings as `review.py corpus --json` prints them.
enum CorpusFixtures {
  static func entry(_ id: String, _ changes: [String: Any] = [:]) -> [String: Any] {
    let base: [String: Any] = [
      "id": id, "folder": "/nowhere/corpus/moving/\(id)", "kind": "moving", "created": "2026-10-17T03:00:00Z",
      "width": 7952, "height": 5304, "bit_depth": 16, "format": "tiff", "frame_count": 1, "precision": "exact",
      "tags": [String](), "scene_group": NSNull(), "split": "train", "in_manifest": true, "notes": "",
      "camera": "Sony a9", "owner_notes": "", "error": NSNull(),
      "frames": [["name": "a.tif", "file": "frames/a.tif"]],
      "masks": [["file": "masks/a.tif", "applies_to": "a.tif"]],
    ]
    return base.merging(changes) { $1 }
  }

  static func listing(_ entries: [[String: Any]]) -> String {
    let object: [String: Any] = ["schema": 1, "manifest_error": NSNull(), "samples": entries]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  static func samples(_ entries: [[String: Any]]) -> [CorpusSample] {
    try! CorpusListing(listing(entries)).samples
  }

  static func many(_ count: Int) -> [[String: Any]] {
    (0..<count).map { entry(String(format: "sample-%04d", $0)) }
  }
}

/// Stands in for review.py. `hold()` makes the next run wait for `release()`.
final class FakeReview: ScriptRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var result = ScriptResult(status: 0, output: CorpusFixtures.listing([]), errorOutput: "")
  private var held = false
  private var waiting: CheckedContinuation<Void, Never>?
  private var calls: [[String]] = []

  var runs: [[String]] { lock.withLock { calls } }

  func answer(_ entries: [[String: Any]]) {
    lock.withLock { result = ScriptResult(status: 0, output: CorpusFixtures.listing(entries), errorOutput: "") }
  }

  func answer(output: String) {
    lock.withLock { result = ScriptResult(status: 0, output: output, errorOutput: "") }
  }

  func fail(_ reason: String) {
    lock.withLock { result = ScriptResult(status: 1, output: "", errorOutput: "noise\n\(reason)\n") }
  }

  func hold() { lock.withLock { held = true } }

  func release() {
    let continuation = lock.withLock {
      held = false
      defer { waiting = nil }
      return waiting
    }
    continuation?.resume()
  }

  func run(_ executable: String, arguments: [String], environment: [String: String],
           input: Data?) async throws -> ScriptResult {
    await withCheckedContinuation { continuation in
      let now = lock.withLock {
        calls.append(arguments)
        if held { waiting = continuation }
        return !held
      }
      if now { continuation.resume() }
    }
    return lock.withLock { result }
  }
}
