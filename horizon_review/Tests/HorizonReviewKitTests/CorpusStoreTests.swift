// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class CorpusStoreTests: XCTestCase {
  private final class Folders {
    var corpus = "/nas/corpus"
  }

  private let review = FakeReview()
  private let folders = Folders()
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func store(_ cache: URL, later: TimeInterval = 0, timeout: Duration = .seconds(60)) -> CorpusStore {
    let now = start.addingTimeInterval(later)
    let folders = folders
    return CorpusStore(runner: review, folders: { (folders.corpus, "/star") }, cacheFile: cache,
                       timeout: timeout, now: { now })
  }

  private func cacheFile() throws -> URL {
    try ImageFixtures.folder(self).appending(path: "listing.json")
  }

  private func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(condition())
  }

  func testListsWithReviewScript() async throws {
    review.answer([CorpusFixtures.entry("a")])
    let store = store(try cacheFile())
    await store.loadIfNeeded()
    await store.loadIfNeeded()
    XCTAssertEqual(review.runs, [["/star/horizon_corpus/review.py", "corpus", "--json"]])
    XCTAssertEqual(store.samples.map(\.sampleID), ["a"])
    XCTAssertNil(store.ageNote)
    XCTAssertNil(store.failure)
  }

  func testUnreachableCorpusShowsTheCachedListWithItsAge() async throws {
    let cache = try cacheFile()
    review.answer([CorpusFixtures.entry("a")])
    await store(cache).refresh()

    review.fail("review failed: horizon corpus not found")
    let later = store(cache, later: 3 * 86400)
    await later.loadIfNeeded()
    XCTAssertEqual(later.samples.map(\.sampleID), ["a"])
    XCTAssertEqual(later.failure, "The corpus command exited 1: review failed: horizon corpus not found")
    XCTAssertEqual(later.ageNote, "Saved list from 3 days ago.")
  }

  func testWithoutACacheTheReasonShows() async throws {
    review.fail("review failed: horizon corpus not found")
    let store = store(try cacheFile())
    await store.loadIfNeeded()
    XCTAssertNil(store.listed)
    XCTAssertTrue(store.samples.isEmpty)
    XCTAssertEqual(store.failure, "The corpus command exited 1: review failed: horizon corpus not found")
    XCTAssertNil(store.ageNote)
  }

  func testAFailedRefreshKeepsTheList() async throws {
    let store = store(try cacheFile())
    review.answer([CorpusFixtures.entry("a")])
    await store.refresh()
    review.answer(output: "Traceback")
    await store.refresh()
    XCTAssertEqual(store.samples.map(\.sampleID), ["a"])
    XCTAssertNotNil(store.failure)
    XCTAssertEqual(store.ageNote, "Saved list from just now.")
  }

  func testTheCacheShowsAtOnceAndAHangIsSaidAndStartsNoSecondRun() async throws {
    let cache = try cacheFile()
    review.answer([CorpusFixtures.entry("a")])
    await store(cache).refresh()

    review.hold()
    let store = store(cache, timeout: .milliseconds(50))
    let load = Task { await store.loadIfNeeded() }
    try await wait { store.failure != nil }
    XCTAssertEqual(store.samples.map(\.sampleID), ["a"])
    XCTAssertTrue(store.isCached)
    await store.refresh()
    XCTAssertEqual(review.runs.count, 2)

    review.answer([CorpusFixtures.entry("b")])
    review.release()
    await load.value
    XCTAssertEqual(store.samples.map(\.sampleID), ["b"])
    XCTAssertNil(store.failure)
    XCTAssertNil(store.ageNote)
  }

  func testAnotherCorpusFolderDoesNotShowThisOnesCache() async throws {
    let cache = try cacheFile()
    review.answer([CorpusFixtures.entry("a")])
    let store = store(cache)
    await store.loadIfNeeded()
    folders.corpus = "/other"
    review.fail("away")
    await store.loadIfNeeded()
    XCTAssertTrue(store.samples.isEmpty)
    XCTAssertNil(store.listed)
  }
}
