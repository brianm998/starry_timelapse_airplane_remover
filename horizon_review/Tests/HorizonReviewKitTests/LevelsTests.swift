// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class LevelsTests: XCTestCase {
  func testADarkFrameIsBrightenedWithItsChannelRatiosKept() throws {
    for bits in [8, 16] {
      let unit = bits == 8 ? 1 : 257
      // black along the left, a dim colour elsewhere
      let dark = try ImageFixtures.image(width: 100, height: 100, bits: bits, channels: 3) { x, _ in
        x < 10 ? [0, 0, 0] : [40 * unit, 30 * unit, 20 * unit]
      }
      let levels = Levels.auto(for: dark)
      XCTAssertGreaterThan(levels.gain, 5)
      let bright = try XCTUnwrap(levels.apply(to: dark))
      let color = try ImageFixtures.rgb(bright, x: 50, y: 50).map { Double($0) / 65535 }
      XCTAssertGreaterThan(color[0], 0.9)
      XCTAssertEqual(color[1] / color[0], 0.75, accuracy: 0.01)
      XCTAssertEqual(color[2] / color[0], 0.5, accuracy: 0.01)
      XCTAssertEqual(try ImageFixtures.rgb(bright, x: 2, y: 50), [0, 0, 0])
    }
  }

  func testABlackOrFlatFrameIsLeftAsItIs() throws {
    for value in [0, 90] {
      let flat = try ImageFixtures.image(width: 20, height: 20, bits: 8, channels: 3) { _, _ in
        [value, value, value]
      }
      let levels = Levels.auto(for: flat)
      XCTAssertEqual(levels, .off)
      let shown = try XCTUnwrap(levels.exposed(by: 2).apply(to: flat))
      XCTAssertEqual(try ImageFixtures.rgb(shown, x: 3, y: 3), Array(repeating: min(255, value * 4) * 257, count: 3))
    }
  }

  func testExposureIsInStopsAndOffChangesNothing() throws {
    XCTAssertEqual(Levels.off.exposed(by: 1).value(0.2), 0.4, accuracy: 1e-9)
    XCTAssertEqual(Levels.off.exposed(by: -1).value(0.2), 0.1, accuracy: 1e-9)
    XCTAssertEqual(Levels(gain: 4, offset: -1).value(0.1), 0)
    XCTAssertEqual(Levels(gain: 4).value(0.5), 1)
    let image = try ImageFixtures.image(width: 2, height: 2, bits: 8, channels: 3) { _, _ in [1, 2, 3] }
    XCTAssertTrue(Levels.off.apply(to: image) === image)
  }
}
