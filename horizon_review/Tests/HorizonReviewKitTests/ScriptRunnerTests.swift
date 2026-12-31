// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class ScriptRunnerTests: XCTestCase {
  private var suite = ""
  private var folder = URL(filePath: "/")
  private var path: String { folder.path(percentEncoded: false) }

  override func setUp() async throws {
    suite = "horizon-review-runner-\(UUID().uuidString)"
    folder = FileManager.default.temporaryDirectory.appending(path: suite + " with space")
    try FileManager.default.createDirectory(at: folder.appending(path: "horizon_corpus"),
                                            withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: folder)
  }

  private func script(_ text: String) throws {
    try Data(text.utf8).write(to: folder.appending(path: "horizon_corpus/drain.py"))
  }

  private func controller(_ reader: FakeReader) throws -> AppController {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let settings = AppSettings(defaults: defaults, environment: [:], homeDirectory: path,
                               loginItem: FakeLoginItem())
    settings.checkoutOverride = path
    settings.corpusOverride = path + "/the corpus"
    let notifier = FakeNotifier()
    return AppController(model: AppModel(), settings: settings,
                         monitor: IncomingMonitor(reader: reader, notifier: notifier,
                                                  store: DefaultsAnnouncedStore(defaults: defaults)),
                         notifier: notifier, runner: ScriptRunner(), decisionDefaults: defaults)
  }

  func testCheckGitHubNowPassesTheArgumentsAndEnvironmentAndRescans() async throws {
    try script("""
      import json, os, sys
      with open(os.path.join(os.path.dirname(sys.argv[0]), "seen.json"), "w") as f:
          json.dump([sys.argv, os.environ["STAR_HORIZON_CORPUS"], os.environ["STAR_HORIZON_NOTIFY"]], f)
      """)
    let reader = FakeReader()
    reader.set(ids: ["a"])
    let controller = try controller(reader)

    await controller.checkGitHubNow()

    let data = try Data(contentsOf: folder.appending(path: "horizon_corpus/seen.json"))
    let seen = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [Any])
    XCTAssertEqual(seen[0] as? [String], [controller.settings.checkoutFolder + "/horizon_corpus/drain.py"])
    XCTAssertEqual(seen[1] as? String, path + "/the corpus")
    XCTAssertEqual(seen[2] as? String, "0")
    XCTAssertEqual(reader.reads, 1)
    XCTAssertEqual(controller.model.waitingIDs, ["a"])
    XCTAssertFalse(controller.model.isCheckingGitHub)
    XCTAssertNil(controller.model.checkMessage)
  }

  func testAFailureAndABusyDrainAreSaid() async throws {
    let reader = FakeReader()
    reader.set(ids: [])
    let controller = try controller(reader)
    try script("print('another drain is running')")
    await controller.checkGitHubNow()
    XCTAssertEqual(controller.model.checkMessage, "Another drain is already running.")
    try script("import sys\nprint('drain failed: no token')\nsys.exit(1)")
    await controller.checkGitHubNow()
    XCTAssertEqual(controller.model.checkMessage, "The drain exited 1: drain failed: no token")
    XCTAssertEqual(reader.reads, 2)
  }

  func testInputReachesTheProgramAndOneThatIgnoresItDoesNoHarm() async throws {
    try script("import sys\nsys.stdout.write(sys.stdin.read())")
    let script = path + "/horizon_corpus/drain.py"
    let echoed = try await ScriptRunner().run("/usr/bin/python3", arguments: [script], environment: [:],
                                              input: Data("the request".utf8))
    XCTAssertEqual(echoed.output, "the request")
    let ignored = try await ScriptRunner().run("/usr/bin/true", arguments: [], environment: [:],
                                               input: Data(repeating: 0, count: 1_000_000))
    XCTAssertEqual(ignored.status, 0)
  }

  func testAMegabyteOnEachPipeDoesNotHang() async throws {
    try script("""
      import sys
      sys.stderr.write("e" * 1_000_000)
      sys.stdout.write("o" * 1_000_000)
      """)
    let result = try await ScriptRunner().run("/usr/bin/python3",
                                              arguments: [path + "/horizon_corpus/drain.py"], environment: [:])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.output.count, 1_000_000)
    XCTAssertEqual(result.errorOutput.count, 1_000_000)
  }
}
