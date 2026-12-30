// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class SettingsTests: XCTestCase {
  private var suite = ""
  private var defaults = UserDefaults.standard

  override func setUp() async throws {
    suite = "horizon-review-tests-\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
  }

  private func settings(environment: [String: String] = [:],
                        loginItem: FakeLoginItem = FakeLoginItem()) -> AppSettings
  {
    AppSettings(defaults: defaults, environment: environment, homeDirectory: "/Users/someone",
                loginItem: loginItem)
  }

  func testDefaults() {
    let fresh = settings()
    XCTAssertEqual(fresh.corpusFolder, "/mammoth/star_horizon_test_data")
    XCTAssertEqual(fresh.checkoutFolder, "/Users/someone/git/nighttime_timelapse_airplane_remover")
    XCTAssertEqual(settings(environment: ["STAR_HORIZON_CORPUS": "/elsewhere"]).corpusFolder, "/elsewhere")
    XCTAssertEqual(settings(environment: ["STAR_HORIZON_CORPUS": ""]).corpusFolder,
                   "/mammoth/star_horizon_test_data")
  }

  func testOverridesAreStoredAndClearingThemGoesBackToTheDefaults() {
    let first = settings()
    first.corpusOverride = "/corpus"
    first.checkoutOverride = "~/star"

    let second = settings(environment: ["STAR_HORIZON_CORPUS": "/elsewhere"])
    XCTAssertEqual(second.corpusFolder, "/corpus")
    XCTAssertEqual(second.checkoutFolder, "/Users/someone/star")

    second.corpusOverride = ""
    second.checkoutOverride = "  "
    XCTAssertEqual(second.corpusFolder, "/elsewhere")
    XCTAssertEqual(second.checkoutFolder, "/Users/someone/git/nighttime_timelapse_airplane_remover")
    XCTAssertEqual(settings().corpusFolder, "/mammoth/star_horizon_test_data")
  }

  func testACheckoutWithoutReviewPyIsReported() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder.appending(path: "horizon_corpus"),
                                            withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = settings()
    model.checkoutOverride = folder.path(percentEncoded: false)

    await model.checkCheckout()
    XCTAssertEqual(model.checkoutStatus, .missingReviewScript)
    XCTAssertTrue(try XCTUnwrap(model.checkoutStatus.message).contains("horizon_corpus/review.py"))

    try Data().write(to: folder.appending(path: "horizon_corpus/review.py"))
    await model.checkCheckout()
    XCTAssertEqual(model.checkoutStatus, .ok)
    XCTAssertNil(model.checkoutStatus.message)
  }

  func testOpenAtLogin() {
    let item = FakeLoginItem()
    let model = settings(loginItem: item)
    XCTAssertFalse(model.opensAtLogin)

    model.setOpensAtLogin(true)
    XCTAssertTrue(model.opensAtLogin)
    XCTAssertEqual(item.status, .enabled)

    item.failure = FakeLoginItem.Failure()
    model.setOpensAtLogin(false)
    XCTAssertTrue(model.opensAtLogin, "the toggle follows the system when a change fails")
    XCTAssertNotNil(model.loginItemError)

    item.failure = nil
    model.setOpensAtLogin(false)
    XCTAssertFalse(model.opensAtLogin)
    XCTAssertNil(model.loginItemError)
  }
}

@MainActor
final class FakeLoginItem: LoginItem {
  struct Failure: Error {}
  var status = LoginItemStatus.disabled
  var failure: Failure?

  func setEnabled(_ enabled: Bool) throws {
    if let failure { throw failure }
    status = enabled ? .enabled : .disabled
  }
}
