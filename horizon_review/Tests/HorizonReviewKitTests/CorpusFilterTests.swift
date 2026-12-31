// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class CorpusFilterTests: XCTestCase {
  private let samples = CorpusFixtures.samples([
    CorpusFixtures.entry("a", ["tags": ["city", "snow"], "scene_group": "Zürich roof", "notes": "Tripod moved"]),
    CorpusFixtures.entry("b", ["tags": ["city"], "camera": NSNull(), "kind": "stationary",
                               "created": "2026-11-02T00:00:00Z"]),
    CorpusFixtures.entry("c", ["tags": ["snow"], "camera": "Sony a7R IIIA", "width": 6000, "height": 4000,
                               "in_manifest": false, "split": NSNull(), "created": NSNull()]),
    CorpusFixtures.entry("d", ["camera": "Sony a7R IIIA", "bit_depth": 8, "format": "jpeg",
                               "precision": "approximate", "split": "test", "owner_notes": "café lights"]),
  ])

  private func ids(_ filter: CorpusFilter) -> [String] {
    filter.results(samples).map(\.sampleID)
  }

  func testSearchNeedsEveryWordIgnoringCaseAndAccents() {
    XCTAssertEqual(ids(CorpusFilter(search: "zurich TRIPOD")), ["a"])
    XCTAssertEqual(ids(CorpusFilter(search: "CAFE a7r")), ["d"])
    XCTAssertEqual(ids(CorpusFilter(search: "snow")), ["a", "c"])
    XCTAssertEqual(ids(CorpusFilter(search: "snow tripod nothing")), [])
    XCTAssertEqual(ids(CorpusFilter(search: "  ")), ["a", "b", "c", "d"])
    XCTAssertFalse(CorpusFilter(search: "  ").isActive)
  }

  func testValuesOfAFacetAreAlternativesAndFacetsCombine() {
    XCTAssertEqual(ids(CorpusFilter(chosen: [.camera: ["Unknown"]])), ["b"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.camera: ["Unknown", "Sony a9"]])), ["a", "b"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.camera: ["Unknown", "Sony a9"], .kind: ["moving"]])), ["a"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.split: [CorpusSample.notLanded]])), ["c"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.bitDepth: ["8-bit"], .format: ["jpeg"],
                                             .precision: ["approximate"]])), ["d"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.resolution: ["6000 × 4000 (24 MP)"]])), ["c"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.sceneGroup: ["Zürich roof"]])), ["a"])
  }

  func testEveryChosenTagIsNeeded() {
    XCTAssertEqual(ids(CorpusFilter(chosen: [.tags: ["city"]])), ["a", "b"])
    XCTAssertEqual(ids(CorpusFilter(chosen: [.tags: ["city", "snow"]])), ["a"])
  }

  func testDateRangeIncludesItsEndsAndLeavesOutTheUndated() {
    XCTAssertEqual(ids(CorpusFilter(from: "2026-11-02")), ["b"])
    XCTAssertEqual(ids(CorpusFilter(to: "2026-10-17")), ["a", "d"])
    XCTAssertEqual(ids(CorpusFilter(from: "2026-10-17", to: "2026-11-02")), ["a", "b", "d"])
  }

  func testResolutionText() {
    XCTAssertEqual(samples[0].resolutionName, "7952 × 5304 (42 MP)")
  }

  func testFacetCountsMatchTheResultsTheyLeadTo() {
    let filters = [
      CorpusFilter(),
      CorpusFilter(search: "sony"),
      CorpusFilter(chosen: [.camera: ["Sony a9"], .tags: ["city"]]),
      CorpusFilter(chosen: [.kind: ["moving"], .split: ["train"]], to: "2026-10-31"),
      CorpusFilter(chosen: [.tags: ["snow"], .camera: ["Unknown", "Sony a7R IIIA"]]),
    ]
    for filter in filters {
      for (facet, values) in filter.facets(samples) {
        for value in values {
          var next = filter
          if facet == .tags {
            next.chosen[facet, default: []].insert(value.value)
          } else {
            next.chosen[facet] = [value.value]
          }
          XCTAssertEqual(value.count, next.results(samples).count, "\(filter) \(facet) \(value.value)")
        }
      }
    }
  }

  func testFacetValuesAreOrderedAndAChosenOneStays() {
    let facets = CorpusFilter(chosen: [.camera: ["Gone"]]).facets(samples)
    XCTAssertEqual(facets[.camera]?.map(\.value), ["Gone", "Sony a7R IIIA", "Sony a9", "Unknown"])
    XCTAssertEqual(facets[.camera]?.first?.count, 0)
    XCTAssertEqual(facets[.resolution]?.map(\.value), ["6000 × 4000 (24 MP)", "7952 × 5304 (42 MP)"])
  }

  func testDecodingToleratesWhatIsMissingOrWrong() throws {
    let listing = try CorpusListing(CorpusFixtures.listing([
      ["id": "bare"], ["kind": "moving"], ["id": "odd", "width": "wide", "tags": [1, "ok"], "frames": "none"],
    ]))
    XCTAssertEqual(listing.samples.map(\.sampleID), ["bare", "odd"])
    XCTAssertEqual(listing.samples[0].cameraName, "Unknown")
    XCTAssertEqual(listing.samples[0].splitName, CorpusSample.notLanded)
    XCTAssertEqual(listing.samples[1].tags, ["ok"])
    XCTAssertNil(listing.samples[1].width)
    XCTAssertNil(listing.samples[1].cover)
    XCTAssertThrowsError(try CorpusListing("{\"schema\": 2, \"samples\": []}"))
    XCTAssertThrowsError(try CorpusListing("nonsense"))
  }

  func testCoverAndViewerItemsPairFramesWithMasks() {
    let sample = CorpusFixtures.samples([CorpusFixtures.entry("m", [
      "frames": [["name": "a.tif", "file": "frames/a.tif"], ["name": "b.tif", "file": "frames/b.tif"]],
      "masks": [["file": "masks/b.tif", "applies_to": "b.tif"]],
      "interaction": [["frame": "b.tif", "band": "band/b.png", "first_mask": NSNull()]],
    ])])[0]
    XCTAssertEqual(sample.cover?.frame.path, "frames/b.tif")
    XCTAssertEqual(sample.cover?.mask?.path, "masks/b.tif")
    XCTAssertEqual(sample.viewerItems.map(\.mask?.path), [nil, "masks/b.tif"])
    XCTAssertEqual(sample.viewerItems[1].band?.path, "band/b.png")
  }

  @MainActor
  func testFilterAndLayoutAreRemembered() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "horizon-review-corpus-\(UUID().uuidString)"))
    let store = CorpusStore(runner: FakeReview(), folders: { ("/c", "/s") })
    let first = CorpusBrowser(store: store, images: FrameImageLoader(), defaults: defaults)
    first.filter = CorpusFilter(search: "x", chosen: [.tags: ["city"]], from: "2026-01-01")
    first.layout = .table
    let second = CorpusBrowser(store: store, images: FrameImageLoader(), defaults: defaults)
    XCTAssertEqual(second.filter, first.filter)
    XCTAssertEqual(second.layout, .table)
    second.clearFilters()
    XCTAssertFalse(second.filter.isActive)
  }
}
