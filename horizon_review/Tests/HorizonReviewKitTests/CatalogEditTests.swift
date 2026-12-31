// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import HorizonReviewKit

/// Stands in for review.py's `corpus`, `list` and `catalog-set`. `hold()` makes the next save wait for `release()`.
final class FakeCatalogScript: ScriptRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var listing = CorpusFixtures.listing([])
  private var refusal: String?
  private var held = false
  private var waiting: CheckedContinuation<Void, Never>?
  private var sent: [[String: Any]] = []
  private var calls: [[String]] = []

  var requests: [NSDictionary] { lock.withLock { sent.map { $0 as NSDictionary } } }
  /// The command of every run.
  var commands: [String] { lock.withLock { calls.map { $0[1] } } }
  var saveArguments: [String] { lock.withLock { calls.last { $0[1] == "catalog-set" } ?? [] } }

  func list(_ output: String) { lock.withLock { listing = output } }
  func list(_ entries: [[String: Any]]) { list(CorpusFixtures.listing(entries)) }
  func refuse(_ reason: String?) { lock.withLock { refusal = reason } }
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
           input: Data?) async throws -> ScriptResult
  {
    guard let input else {
      return lock.withLock {
        calls.append(arguments)
        return ScriptResult(status: 0, output: listing, errorOutput: "")
      }
    }
    let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: input) as? [String: Any])
    let reason = lock.withLock {
      calls.append(arguments)
      sent.append(request)
      return refusal
    }
    await withCheckedContinuation { continuation in
      let now = lock.withLock {
        if held { waiting = continuation }
        return !held
      }
      if now { continuation.resume() }
    }
    let answer: [String: Any] = ["ok": reason == nil, "message": reason ?? "Saved.", "output": ""]
    return ScriptResult(status: reason == nil ? 0 : 1,
                        output: String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self),
                        errorOutput: "")
  }
}

@MainActor
final class CatalogEditTests: XCTestCase {
  private let script = FakeCatalogScript()

  private func corpus(_ entries: [[String: Any]]) async throws -> (CorpusBrowser, CatalogEditor) {
    script.list(entries)
    let edits = CatalogEditor(runner: script, folders: { ("/nas", "/star") })
    let cache = try ImageFixtures.folder(self).appending(path: "listing.json")
    let store = CorpusStore(runner: script, folders: { ("/nas", "/star") }, cacheFile: cache, edits: edits)
    await store.refresh()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "horizon-review-edit-\(UUID().uuidString)"))
    return (CorpusBrowser(store: store, images: FrameImageLoader(), defaults: defaults), edits)
  }

  private func cameraCounts(_ browser: CorpusBrowser) -> [String: Int] {
    let values = browser.filter.facets(browser.store.samples)[.camera] ?? []
    return Dictionary(uniqueKeysWithValues: values.map { ($0.value, $0.count) })
  }

  private func commit(_ change: CatalogChange, _ edits: CatalogEditor, _ browser: CorpusBrowser, _ index: Int = 0) {
    let sample = browser.store.samples[index]
    edits.commit(change, to: sample.sampleID, current: sample.catalog)
  }

  func testAnEditSendsTheRequestOnceAndUpdatesTheFacets() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a"), CorpusFixtures.entry("b")])
    let before = browser.store.samples[0].catalog
    commit(.typedCamera(" Sony FX3 "), edits, browser)
    XCTAssertEqual(cameraCounts(browser), ["Sony FX3": 1, "Sony a9": 1], "shown at once")
    // Return, then focus lost, from a view that has not caught up
    edits.commit(.typedCamera("Sony FX3"), to: "a", current: before)
    await edits.settle()
    commit(.typedCamera("Sony FX3"), edits, browser)
    await edits.settle()
    XCTAssertEqual(script.requests, [["id": "a", "camera": "Sony FX3", "notes": ""]])
    XCTAssertEqual(script.saveArguments, ["/star/horizon_corpus/review.py", "catalog-set", "--json"])
    XCTAssertEqual(script.commands, ["corpus", "catalog-set"], "no reload")
    XCTAssertEqual(browser.store.samples[0].cameraSource, "owner")
    XCTAssertEqual(CorpusFilter(search: "fx3").results(browser.store.samples).map(\.sampleID), ["a"])
    XCTAssertNil(edits.failure("a"))
  }

  func testAnEmptiedCameraIsSentAsUnknown() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a", ["camera_source": "name"])])
    commit(.typedCamera("  "), edits, browser)
    await edits.settle()
    XCTAssertEqual(script.requests, [["id": "a", "camera": NSNull(), "notes": ""]])
    XCTAssertNil(browser.store.samples[0].camera)
    XCTAssertEqual(browser.store.samples[0].cameraSource, "owner")
  }

  func testConfirmingACameraFromTheShootName() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a", ["camera_source": "name"])])
    XCTAssertTrue(browser.store.samples[0].catalog.isFromShootName)
    commit(.confirmCamera, edits, browser)
    XCTAssertFalse(browser.store.samples[0].catalog.isFromShootName)
    commit(.confirmCamera, edits, browser)
    await edits.settle()
    XCTAssertEqual(script.requests, [["id": "a", "camera": "Sony a9", "notes": "", "confirm_camera": true]])
  }

  func testAFailedSaveRestoresTheOldValueAndSaysWhy() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a", ["owner_notes": "old"])])
    script.refuse("the camera holds control characters")
    script.hold()
    commit(.typedCamera("Sony FX3"), edits, browser)
    XCTAssertEqual(browser.store.samples[0].camera, "Sony FX3")
    XCTAssertTrue(edits.isSaving("a"))
    script.release()
    await edits.settle()
    XCTAssertEqual(browser.store.samples[0].camera, "Sony a9")
    XCTAssertEqual(cameraCounts(browser), ["Sony a9": 1])
    XCTAssertEqual(edits.failure("a"), "The camera was not saved: the camera holds control characters")
    XCTAssertFalse(edits.isSaving("a"))

    script.refuse("no room")
    commit(.typedNotes("new"), edits, browser)
    XCTAssertNil(edits.failure("a"))
    await edits.settle()
    XCTAssertEqual(browser.store.samples[0].ownerNotes, "old")
    XCTAssertEqual(edits.failure("a"), "The notes were not saved: no room")
  }

  func testOneSaveAtATimeAndAFailedValueIsNotSentWithTheNext() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a")])
    script.refuse("no")
    script.hold()
    commit(.typedCamera("Sony FX3"), edits, browser)
    commit(.typedNotes("tripod\tmoved"), edits, browser)
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(script.requests.count, 1)
    XCTAssertEqual(browser.store.samples[0].camera, "Sony FX3")
    XCTAssertEqual(browser.store.samples[0].ownerNotes, "tripod moved")
    // the second answer is a success
    let held = Task { await edits.settle() }
    try await eventually { !script.requests.isEmpty }
    script.release()
    script.refuse(nil)
    await held.value
    XCTAssertEqual(script.requests.last, ["id": "a", "camera": "Sony a9", "notes": "tripod moved"])
    XCTAssertEqual(browser.store.samples[0].camera, "Sony a9")
    XCTAssertEqual(browser.store.samples[0].ownerNotes, "tripod moved")
  }

  func testAListingThatComesDuringASaveDoesNotUndoIt() async throws {
    let (browser, edits) = try await corpus([CorpusFixtures.entry("a")])
    script.hold()
    commit(.typedCamera("Sony FX3"), edits, browser)
    await browser.store.refresh()
    XCTAssertEqual(browser.store.samples[0].camera, "Sony FX3")
    script.release()
    await edits.settle()
    XCTAssertEqual(browser.store.samples[0].camera, "Sony FX3")
  }

  func testASubmissionIsEditedTheSameWay() async throws {
    var entry = SubmissionFixtures.entry("a")
    entry["camera"] = "Sony a9"
    entry["camera_source"] = "name"
    entry["owner_notes"] = "mine"
    script.list(try SubmissionFixtures.answer([entry]))
    let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "horizon-review-\(UUID().uuidString)")),
                               environment: [:], homeDirectory: "/Users/someone", loginItem: FakeLoginItem())
    let edits = CatalogEditor(runner: script, folders: { (settings.corpusFolder, settings.checkoutFolder) })
    let store = SubmissionStore(model: AppModel(), settings: settings, runner: script, edits: edits)
    await store.refresh()
    let submission = try XCTUnwrap(store.submissions.first)
    XCTAssertTrue(submission.catalog.isFromShootName)
    var form = store.form(for: submission)
    form.tags.insert("moon")
    store.keep(form, for: submission)
    edits.commit(.typedNotes("theirs"), to: "a", current: submission.catalog)
    await edits.settle()
    XCTAssertEqual(script.requests, [["id": "a", "camera": "Sony a9", "notes": "theirs"]])
    XCTAssertEqual(store.submissions.first?.ownerNotes, "theirs")
    XCTAssertEqual(store.submissions.first?.cameraSource, "name")
    let saved = try XCTUnwrap(store.submissions.first)
    XCTAssertEqual(store.form(for: saved), form, "a saved note keeps the undecided choices")
  }

  func testOnlyWhatWasTypedIsTakenFromAField() {
    var field = DraftField("a")
    XCTAssertNil(field.take())
    field.follow("b")
    XCTAssertEqual(field.text, "b")
    XCTAssertNil(field.take())
    field.text = "typed"
    field.follow("c")
    XCTAssertEqual(field.text, "typed")
    XCTAssertEqual(field.take(), "typed")
    XCTAssertNil(field.take())
    field.follow("c")
    XCTAssertEqual(field.text, "c", "a refused value is taken back")
  }

  func testTheScriptGetsItsInput() async throws {
    let result = try await ScriptRunner().run("/bin/cat", arguments: [], environment: [:], input: Data("hi".utf8))
    XCTAssertEqual(result.output, "hi")
    // one that never reads it does not take the app down
    let ignored = try await ScriptRunner().run("/usr/bin/true", arguments: [], environment: [:],
                                               input: Data(repeating: 1, count: 1 << 20))
    XCTAssertEqual(ignored.status, 0)
  }
}
