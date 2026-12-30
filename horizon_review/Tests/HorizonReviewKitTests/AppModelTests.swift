// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

@MainActor
final class AppModelTests: XCTestCase {
  func testCountIsShownOnlyAboveZero() {
    let model = AppModel()
    XCTAssertNil(model.menuBarCountText)
    model.waitingCount = 3
    XCTAssertEqual(model.menuBarCountText, "3")
    model.waitingCount = 0
    XCTAssertNil(model.menuBarCountText)
    model.waitingCount = -1
    XCTAssertNil(model.menuBarCountText)
  }

  func testRegularWhileAWindowIsOpen() {
    let activation = FakeActivation()
    let policy = WindowPolicy(activation: activation)
    let main = NSObject(), settings = NSObject()

    policy.windowOpened(ObjectIdentifier(main))
    policy.windowOpened(ObjectIdentifier(main))
    policy.windowOpened(ObjectIdentifier(settings))
    XCTAssertEqual(activation.changes, [true])

    policy.windowClosed(ObjectIdentifier(main))
    XCTAssertEqual(activation.changes, [true])
    policy.windowClosed(ObjectIdentifier(settings))
    policy.windowClosed(ObjectIdentifier(settings))
    XCTAssertEqual(activation.changes, [true, false])

    policy.windowOpened(ObjectIdentifier(main))
    XCTAssertEqual(activation.changes, [true, false, true])
  }
}

@MainActor
private final class FakeActivation: ActivationControlling {
  var changes: [Bool] = []
  func setRegular(_ regular: Bool) { changes.append(regular) }
}
