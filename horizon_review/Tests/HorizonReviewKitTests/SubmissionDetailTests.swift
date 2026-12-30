// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class SubmissionDetailTests: XCTestCase {
  private let names = (0..<13).map { String(format: "f%02d.tif", $0) }

  private func entry(kind: String, frames: [[String: Any]], masks: [[String: Any]]) -> [String: Any] {
    var entry = SubmissionFixtures.entry("s")
    entry["kind"] = kind
    entry["frames"] = frames
    entry["masks"] = masks
    return entry
  }

  private func frame(_ name: String, _ role: String) -> [String: Any] {
    ["name": name, "file": "frames/\(name)", "role": role]
  }

  func testAMovingSubmissionGivesEveryFrameItsOwnMask() throws {
    let submission = try SubmissionFixtures.submission(entry(
      kind: "moving", frames: names.map { frame($0, "masked") },
      masks: names.map { ["applies_to": $0, "file": "masks/\($0)"] }))
    let items = submission.viewerItems
    XCTAssertEqual(items.map(\.name), names)
    XCTAssertEqual(items.map { $0.mask?.path }, names.map { "masks/\($0)" })
    XCTAssertEqual(items.map(\.frame.path), names.map { "frames/\($0)" })
    XCTAssertEqual(items[0].frame.folder.path, "/corpus/incoming/s")
    XCTAssertEqual(Set(items.map(\.id)).count, 13)
  }

  func testAStationarySubmissionShowsPaintedFramesFirstWithTheOneMask() throws {
    let frames = [frame("x1.tif", "extra"), frame("p.tif", "masked"), frame("x2.tif", "extra")]
    var stationary = entry(kind: "stationary", frames: frames,
                           masks: [["applies_to": "all", "file": "masks/horizon.tiff"]])
    stationary["interaction"] = [["frame": "p.tif", "band": NSNull(), "first_mask": "interaction/first.tif"],
                                 ["frame": "p.tif", "band": "interaction/band.tif", "first_mask": NSNull()]]
    let submission = try SubmissionFixtures.submission(stationary)
    let items = submission.viewerItems
    XCTAssertEqual(items.map(\.name), ["p.tif", "x1.tif", "x2.tif"])
    XCTAssertEqual(items.map { $0.mask?.path }, Array(repeating: "masks/horizon.tiff", count: 3))
    XCTAssertEqual(items[0].firstMask?.path, "interaction/first.tif")
    XCTAssertEqual(items[0].band?.path, "interaction/band.tif")
    XCTAssertNil(items[1].band)
    XCTAssertEqual(submission.paintedFrames.count, 1)
  }

  @MainActor
  func testTheRowSaysWhatAndWhen() throws {
    var entry = SubmissionFixtures.entry("s", created: "2026-12-20T10:00:00Z")
    entry["kind"] = "moving"
    entry["width"] = 8
    entry["height"] = 4
    let submission = try SubmissionFixtures.submission(entry)
    XCTAssertEqual(SubmissionRow.facts(submission), "moving · 8×4 · 0 painted frames")
    let now = try XCTUnwrap(submission.createdDate).addingTimeInterval(3 * 86_400 + 60)
    XCTAssertEqual(SubmissionRow.origin(submission, now: now), "my draft · 3 days ago")
  }
}
