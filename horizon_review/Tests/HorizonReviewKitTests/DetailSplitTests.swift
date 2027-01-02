// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import XCTest
@testable import HorizonReviewKit

@MainActor
final class DetailSplitTests: XCTestCase {
  private func defaults() -> UserDefaults {
    let suite = "horizon-review-\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
    return UserDefaults(suiteName: suite)!
  }

  func testDraggingMovesTheEdge() {
    let height = InfoHeight(store: defaults())
    XCTAssertEqual(height.shown(available: 800), 180)
    // down: less information, so a taller picture, by the same amount
    height.drag(from: 180, by: 50, available: 800)
    XCTAssertEqual(height.shown(available: 800), 130)
    // every move of one drag is measured from the height at mouse-down
    height.drag(from: 180, by: 60, available: 800)
    XCTAssertEqual(height.shown(available: 800), 120)
    height.drag(from: 120, by: -200, available: 800)
    XCTAssertEqual(height.shown(available: 800), 320)
  }

  func testHeightIsClamped() {
    func shown(_ wanted: Double, _ available: Double) -> Double {
      InfoHeight.infoHeight(wanted: wanted, available: available, topMinimum: 300)
    }
    XCTAssertEqual(shown(-20, 800), 0)
    XCTAssertEqual(shown(39, 800), 0)
    XCTAssertEqual(shown(40, 800), 40)
    XCTAssertEqual(shown(1000, 800), 500, "the viewer keeps its minimum")
    XCTAssertEqual(shown(180, 400), 100)
    XCTAssertEqual(shown(180, 330), 0, "too little left to be of use")
    XCTAssertEqual(shown(180, 200), 0, "the top wins")
  }

  func testTheWantedHeightIsKept() {
    let store = defaults()
    InfoHeight(store: store).drag(from: 180, by: -220, available: 900)
    // another view, as for the next submission or the next launch
    let later = InfoHeight(store: store)
    XCTAssertEqual(later.shown(available: 900), 400)
    XCTAssertEqual(later.shown(available: 500), 180)
    // a drag that cannot move anything in the small window keeps the wanted height
    later.drag(from: 180, by: -30, available: 500)
    XCTAssertEqual(store.double(forKey: InfoHeight.key), 400)
    XCTAssertEqual(later.shown(available: 900), 400)
  }

  func testReset() {
    let store = defaults()
    let height = InfoHeight(store: store)
    height.drag(from: 180, by: 180, available: 800)
    XCTAssertEqual(height.shown(available: 800), 0)
    height.reset()
    XCTAssertEqual(height.shown(available: 800), InfoHeight.standard)
    XCTAssertEqual(InfoHeight(store: store).shown(available: 800), 180)
  }
}
