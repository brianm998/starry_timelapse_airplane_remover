// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import HorizonReviewKit

@MainActor
final class SampleNavigationTests: XCTestCase {
  private let review = FakeReview()

  private func browser() throws -> CorpusBrowser {
    let cache = try ImageFixtures.folder(self).appending(path: "listing.json")
    let store = CorpusStore(runner: review, folders: { ("/nas", "/star") }, cacheFile: cache)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "horizon-review-nav-\(UUID().uuidString)"))
    return CorpusBrowser(store: store, images: FrameImageLoader(), defaults: defaults)
  }

  private let entries = [
    CorpusFixtures.entry("a", ["scene_group": "night"]),
    CorpusFixtures.entry("b", ["scene_group": "night"]),
    CorpusFixtures.entry("c", ["scene_group": "other"]),
    CorpusFixtures.entry("d"),
    CorpusFixtures.entry("e"),
  ]

  func testSameSceneSelectsTheOtherSample() async throws {
    review.answer(entries)
    let browser = try browser()
    await browser.show(sample: "a")
    let a = try XCTUnwrap(browser.selectedSample)
    XCTAssertEqual(a.sampleID, "a")
    let others = browser.sameScene(as: a)
    XCTAssertEqual(others.map(\.sampleID), ["b"])
    browser.selection = others[0].id
    XCTAssertEqual(browser.selectedSample?.sampleID, "b")
    XCTAssertEqual(browser.sameScene(as: try XCTUnwrap(browser.selectedSample)).map(\.sampleID), ["a"])
    // no scene group is not a scene
    browser.selection = "d"
    XCTAssertEqual(browser.sameScene(as: try XCTUnwrap(browser.selectedSample)), [])
  }

  func testTheDuplicateLinkOpensTheSampleAndAMissingOneIsReported() async throws {
    review.answer(entries)
    let browser = try browser()
    await browser.show(sample: "c")
    XCTAssertEqual(browser.selectedSample?.sampleID, "c")
    XCTAssertNil(browser.missingSample)
    XCTAssertEqual(review.runs.count, 1)

    await browser.show(sample: "gone")
    XCTAssertNil(browser.selectedSample)
    XCTAssertEqual(browser.missingSample, "gone")
    XCTAssertEqual(review.runs.count, 2, "the list is asked for again before saying so")
    browser.selection = nil
    XCTAssertNil(browser.missingSample)
  }

  func testASampleAcceptedSinceTheListingIsFound() async throws {
    review.answer(entries)
    let browser = try browser()
    await browser.store.refresh()
    review.answer(entries + [CorpusFixtures.entry("new")])
    await browser.show(sample: "new")
    XCTAssertEqual(browser.selectedSample?.sampleID, "new")
    XCTAssertNil(browser.missingSample)
  }

  func testTheCamerasToSuggest() async throws {
    review.answer([CorpusFixtures.entry("a"), CorpusFixtures.entry("b", ["camera": "Sony FX3"]),
                   CorpusFixtures.entry("c", ["camera": NSNull()])])
    let browser = try browser()
    await browser.store.refresh()
    let cameras = browser.cameras(and: ["Olympus E-M1X", nil, "Sony a9"])
    XCTAssertEqual(cameras, ["Olympus E-M1X", "Sony a9", "Sony FX3"])
    XCTAssertEqual(CatalogFields.suggestions(cameras, typed: "so"), ["Sony a9", "Sony FX3"])
    XCTAssertEqual(CatalogFields.suggestions(cameras, typed: "Sony a9"), cameras)
  }
}
