// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class DrainStatusTests: XCTestCase {
  private let finished = "2026-12-28T20:00:00Z"

  private func health(ok: Bool, errors: String = "[]", after: TimeInterval) throws -> DrainHealth {
    let json = #"{"schema": 1, "finished_at": "\#(finished)", "ok": \#(ok), "drained": [], "errors": \#(errors)}"#
    let now = try Date(finished, strategy: .iso8601).addingTimeInterval(after)
    return DrainHealth(.contents(Data(json.utf8)), now: now)
  }

  func testAGoodRecentPassSaysNothing() throws {
    XCTAssertEqual(try health(ok: true, after: 3 * 3600),
                   DrainHealth(lastRun: try Date(finished, strategy: .iso8601)))
  }

  func testAFailingPassShowsWhatAndMessage() throws {
    let errors = #"[{"id": "", "what": "run the drain", "message": "no token"}]"#
    XCTAssertEqual(try health(ok: false, errors: errors, after: 60).warnings,
                   ["Drain failed to run the drain: no token"])
    XCTAssertEqual(try health(ok: false, after: 60).warnings, ["The last drain failed."])
  }

  func testAPassOverThreeHoursOldIsStale() throws {
    let warnings = try health(ok: true, after: 3 * 3600 + 1).warnings
    XCTAssertEqual(warnings.count, 1)
    XCTAssertTrue(warnings[0].contains("over 3 hours"))
    XCTAssertEqual(try health(ok: false, after: 4 * 3600).warnings.count, 2)
  }

  func testNoStatusFileIsNotAFailure() {
    let health = DrainHealth(.absent, now: Date())
    XCTAssertEqual(health.warnings, [])
    XCTAssertEqual(health.note, "No drain status")
  }

  func testAFileThatCannotBeReadIsReported() {
    for file in [DrainStatusFile.unreadable, .contents(Data("{".utf8))] {
      XCTAssertEqual(DrainHealth(file, now: Date()).warnings, ["The drain status file could not be read."])
    }
  }
}
