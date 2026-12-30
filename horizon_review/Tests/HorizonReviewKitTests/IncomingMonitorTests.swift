// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class IncomingMonitorTests: XCTestCase {
  private var suite = ""
  private var folder = URL(filePath: "/")

  override func setUpWithError() throws {
    suite = "horizon-review-monitor-\(UUID().uuidString)"
    folder = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  private func monitor(_ reader: any CorpusReading, _ notifier: FakeNotifier,
                       timeout: TimeInterval = 10) throws -> IncomingMonitor
  {
    IncomingMonitor(reader: reader, notifier: notifier,
                    store: DefaultsAnnouncedStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))),
                    timeout: timeout)
  }

  func testANewIDIsAnnouncedOnceAlsoAcrossARestartAndNothingOnTheFirstRun() async throws {
    let reader = FakeReader(), notifier = FakeNotifier()
    reader.set(ids: ["old"])
    let first = try monitor(reader, notifier)
    _ = await first.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted, [])

    reader.set(ids: ["new", "old"])
    _ = await first.scan(corpus: "/c")
    _ = await first.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.map(\.submissionID), ["new"])

    let restarted = try monitor(reader, notifier)
    _ = await restarted.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.count, 1)

    // Gone from incoming/, then back: a new arrival.
    reader.set(ids: ["old"])
    _ = await restarted.scan(corpus: "/c")
    reader.set(ids: ["new", "old"])
    _ = await restarted.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.map(\.submissionID), ["new", "new"])

    // Still in incoming/ but not counted for a moment: not forgotten.
    reader.set(CorpusScan(waiting: [], present: ["new", "old"]))
    _ = await restarted.scan(corpus: "/c")
    reader.set(ids: ["new", "old"])
    _ = await restarted.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.count, 2)
  }

  func testMoreThanThreeNewOnesGiveOneSummary() async throws {
    let reader = FakeReader(), notifier = FakeNotifier()
    reader.set(ids: [])
    let monitor = try monitor(reader, notifier)
    _ = await monitor.scan(corpus: "/c")
    reader.set(ids: ["a", "b", "c"])
    _ = await monitor.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.count, 3)
    reader.set(ids: ["a", "b", "c", "d", "e", "f", "g"])
    _ = await monitor.scan(corpus: "/c")
    XCTAssertEqual(notifier.posted.count, 4)
    XCTAssertEqual(notifier.posted.last, .summary(count: 4))
  }

  func testTheTextIsTheKindAndFrameCountOnly() {
    let one = Announcement.new(IncomingSubmission(id: "a", kind: .stationary, frameCount: 1))
    XCTAssertEqual(one.body, "Stationary sequence, 1 frame")
    XCTAssertEqual(Announcement.new(IncomingSubmission(id: "a", kind: nil, frameCount: nil)).body, "Unknown kind")
  }

  private func write(_ text: String, _ path: String) throws {
    let file = folder.appending(path: path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
  }

  func testWhatCounts() throws {
    let good = #"{"sequence": {"kind": "moving", "name": "secret"}, "frames": [{}, {}]}"#
    for name in ["0123456789abcdef", "p0-draft", ".aaaa.partial", ".hidden", "-dash", "has space",
                 "stationary-done", "moving-done", "uploaded"]
    {
      try write(good, "incoming/\(name)/submission.json")
    }
    try write(#"{"sequence": {"kind": "<b>"}}"#, "incoming/odd/submission.json")
    try write(good, "incoming/no-json/other.json")
    try write("x", "incoming/rejected.log")
    try write("x", "incoming/page.html")
    try write(good, "elsewhere/linked/submission.json")
    let path = folder.path(percentEncoded: false)
    try FileManager.default.createSymbolicLink(atPath: path + "/incoming/link",
                                               withDestinationPath: path + "/elsewhere/linked")
    for done in ["stationary/stationary-done", "moving/moving-done", "moving/upload-uploaded"] {
      try write("{}", "corpus/\(done)/submission.json")
    }

    let scan = try FileSystemCorpusReader().scan(corpus: path)
    XCTAssertEqual(scan.waiting, [
      IncomingSubmission(id: "0123456789abcdef", kind: .moving, frameCount: 2),
      IncomingSubmission(id: "odd", kind: nil, frameCount: nil),
      IncomingSubmission(id: "p0-draft", kind: .moving, frameCount: 2),
    ])
    XCTAssertTrue(scan.present.contains("stationary-done"))
    XCTAssertEqual(scan.drainStatus, .absent)

    try write("{}", "reports/drain-status.json")
    XCTAssertEqual(try FileSystemCorpusReader().scan(corpus: path).drainStatus, .contents(Data("{}".utf8)))
  }

  func testAMissingCorpusIsUnreachableNotEmpty() async throws {
    let notifier = FakeNotifier()
    let monitor = try monitor(FileSystemCorpusReader(), notifier)
    let outcome = await monitor.scan(corpus: folder.path(percentEncoded: false) + "/away")
    XCTAssertEqual(outcome, .unreachable)
    XCTAssertNil(UserDefaults(suiteName: suite)?.stringArray(forKey: DefaultsAnnouncedStore.key))
  }

  @MainActor
  func testABlockedReadGivesUnreachableKeepsTheListAndStartsNoSecondScan() async throws {
    let reader = FakeReader(), notifier = FakeNotifier()
    reader.set(ids: ["a", "b"])
    let monitor = try monitor(reader, notifier, timeout: 0.2)
    let model = AppModel()
    model.apply(await monitor.scan(corpus: "/c"), now: Date())
    XCTAssertEqual(model.waitingCount, 2)

    reader.block()
    model.apply(await monitor.scan(corpus: "/c"), now: Date())
    model.apply(await monitor.scan(corpus: "/c"), now: Date())
    XCTAssertEqual(reader.reads, 2)
    XCTAssertTrue(model.corpusUnreachable)
    XCTAssertEqual(model.waitingIDs, ["a", "b"])
    XCTAssertEqual(model.warnings, ["Corpus unreachable"])

    reader.release()
    var outcome = ScanOutcome.unreachable
    for _ in 0 ..< 100 where outcome == .unreachable {
      try await Task.sleep(for: .milliseconds(20))
      outcome = await monitor.scan(corpus: "/c")
    }
    model.apply(outcome, now: Date())
    XCTAssertEqual(reader.reads, 3)
    XCTAssertFalse(model.corpusUnreachable)

    reader.set(nil)
    model.apply(await monitor.scan(corpus: "/c"), now: Date())
    XCTAssertTrue(model.corpusUnreachable)
    XCTAssertEqual(model.waitingCount, 2)
  }

  func testScansAskedForTogetherNeverReadAtOnce() async throws {
    let reader = FakeReader(), notifier = FakeNotifier()
    reader.set(ids: ["a"])
    let monitor = try monitor(reader, notifier)
    let outcomes = await withTaskGroup(of: ScanOutcome.self) { group in
      for _ in 0 ..< 8 { group.addTask { await monitor.scan(corpus: "/c") } }
      return await group.reduce(into: []) { $0.append($1) }
    }
    XCTAssertFalse(outcomes.contains(.unreachable))
  }

  @MainActor
  func testAClickOpensTheWindowOnTheSubmission() {
    let model = AppModel()
    model.selectedSection = .corpus
    model.open(submission: "abc")
    XCTAssertEqual(model.selectedSection, .incoming)
    XCTAssertEqual(model.selectedSubmission, "abc")
    XCTAssertTrue(model.windowRequested)
  }
}
