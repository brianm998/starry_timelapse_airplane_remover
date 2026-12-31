// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import XCTest
@testable import HorizonReviewKit

final class MaskEditModelTests: XCTestCase {
  private func model(_ width: Int, _ height: Int, limit: Int = MaskEditModel.undoByteLimit,
                     sky: (Int, Int) -> Bool = { _, _ in false }) -> MaskEditModel
  {
    var pixels = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
      for x in 0..<width where sky(x, y) { pixels[y * width + x] = 1 }
    }
    return MaskEditModel(MaskImage(width: width, height: height, pixels: pixels), byteLimit: limit)
  }

  private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

  /// The pixels whose centre is within `radius` of the segment, found one by one.
  private func covered(_ a: CGPoint, _ b: CGPoint, _ radius: Double, width: Int, height: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: width * height)
    let dx = b.x - a.x, dy = b.y - a.y
    let squared = dx * dx + dy * dy
    for y in 0..<height {
      for x in 0..<width {
        let px = Double(x) + 0.5, py = Double(y) + 0.5
        let t = squared == 0 ? 0 : min(max(((px - a.x) * dx + (py - a.y) * dy) / squared, 0), 1)
        let ex = px - a.x - t * dx, ey = py - a.y - t * dy
        if ex * ex + ey * ey <= radius * radius + 1e-9 { out[y * width + x] = 1 }
      }
    }
    return out
  }

  func testBrushChangesExactlyTheCoveredPixels() {
    // inside, over each border, flat, upright, slanted, a single dab, and wholly outside
    let cases: [(CGPoint, CGPoint, Double)] = [
      (point(20, 20), point(20, 20), 5.3),
      (point(1, 1), point(1, 1), 6.2),
      (point(59.5, 39.7), point(70, 50), 7.1),
      (point(-10, 20.2), point(80, 20.2), 3.4),
      (point(30.3, -5), point(30.3, 60), 4.2),
      (point(5.1, 33.3), point(52.7, 4.9), 6.6),
      (point(10.2, 10.7), point(12.9, 31.1), 1.3),
      (point(200, 200), point(300, 210), 5),
    ]
    for (a, b, radius) in cases {
      let model = model(60, 40)
      model.paint(from: a, to: b, radius: radius, sky: true)
      XCTAssertEqual(model.pixels, covered(a, b, radius, width: 60, height: 40), "\(a) \(b) \(radius)")
    }
  }

  func testGroundBrushClearsAndTheSmallestBrushStillPaintsAPixel() {
    let model = model(10, 10) { _, _ in true }
    model.paint(from: point(4, 4), to: point(4, 4), radius: 0.01, sky: false)
    XCTAssertTrue(model.pixels.contains(0))
    XCTAssertEqual(model.pixels.filter { $0 == 0 }.count, 4, "the four centres around a corner")
  }

  func testAFastDragLeavesNoGaps() {
    let model = model(1000, 100)
    model.beginStroke()
    model.paint(from: point(10, 20), to: point(900, 80), radius: 2, sky: true)
    model.endStroke()
    for x in 10..<900 {
      XCTAssertTrue((0..<100).contains { model.pixels[$0 * 1000 + x] == 1 }, "column \(x)")
    }
  }

  func testLineMakesSkyAboveAndGroundBelowInTheColumnsItCrosses() {
    // a sky patch at the bottom and ground at the top, both to be overwritten where the line goes
    let model = model(20, 10) { _, y in y > 7 }
    model.drawLine([point(2, 3), point(8, 3), point(12, 6)])
    for x in 0..<20 {
      let rows: (Int) -> UInt8 = { y in
        switch x {
        case 2..<8: y < 3 ? 1 : 0
        case 8..<12: y < [3, 4, 5, 6][x - 8] ? 1 : 0
        default: y > 7 ? 1 : 0
        }
      }
      for y in 0..<10 { XCTAssertEqual(model.pixels[y * 20 + x], rows(y), "\(x),\(y)") }
    }
  }

  func testLineEitherWayTheLastPassWinsAndItIsClippedToTheImage() {
    let model = model(10, 10)
    model.drawLine([point(8, 4), point(2, 4)])
    XCTAssertEqual((0..<10).map { model.pixels[3 * 10 + $0] }, [0, 0, 1, 1, 1, 1, 1, 1, 0, 0])
    // back over columns 2...4 lower down, then off the image to the left and above it on the right
    model.drawLine([point(8, 2), point(2, 2), point(-50, 2), point(-50, 9), point(5, 9)])
    XCTAssertEqual((0..<10).map { model.pixels[8 * 10 + $0] }, [1, 1, 1, 1, 1, 0, 0, 0, 0, 0])
    XCTAssertEqual((0..<10).map { model.pixels[1 * 10 + $0] }, [1, 1, 1, 1, 1, 1, 1, 1, 0, 0])
    model.drawLine([point(8, -30), point(12, -30)])
    XCTAssertEqual((0..<10).map { model.pixels[$0 * 10 + 9] }, [UInt8](repeating: 0, count: 10))
    XCTAssertNil(model.drawLine([point(3, 3)]), "a click crosses nothing")
  }

  func testUndoAndRedoRestoreTheBytes() {
    let model = model(700, 600) { _, y in y < 300 }
    var states = [model.pixels]
    func step(_ change: () -> Void) {
      change()
      model.endStroke()
      states.append(model.pixels)
    }
    step { model.paint(from: point(100, 100), to: point(600, 500), radius: 40, sky: false) }
    step { model.drawLine([point(0, 50), point(700, 550)]) }
    step {
      model.paint(from: point(250, 250), to: point(270, 250), radius: 20, sky: true)
      model.paint(from: point(270, 250), to: point(520, 260), radius: 20, sky: true)
    }
    step { model.revert() }
    XCTAssertEqual(model.pixels, model.submitted)
    XCTAssertFalse(model.isModified)

    for wanted in states.dropLast().reversed() {
      XCTAssertNotNil(model.undo())
      XCTAssertEqual(model.pixels, wanted)
    }
    XCTAssertFalse(model.canUndo)
    XCTAssertNil(model.undo())
    for wanted in states.dropFirst() {
      XCTAssertNotNil(model.redo())
      XCTAssertEqual(model.pixels, wanted)
    }
    XCTAssertNil(model.redo())
    model.undo()
    XCTAssertTrue(model.isModified)
    model.paint(from: point(5, 5), to: point(5, 5), radius: 3, sky: false)
    model.endStroke()
    XCTAssertFalse(model.canRedo, "a new stroke ends what could be redone")
  }

  func testAStrokeThatChangesNothingIsNoStep() {
    let model = model(10, 10)
    model.paint(from: point(5, 5), to: point(5, 5), radius: 3, sky: false)
    XCTAssertFalse(model.endStroke())
    XCTAssertFalse(model.canUndo)
    XCTAssertNil(model.revert())
  }

  func testTheByteLimitDropsTheOldestSteps() {
    let tile = MaskEditModel.tileSize * MaskEditModel.tileSize
    // each stroke changes one tile, kept before and after: room for three
    let model = model(1024, 256, limit: 3 * 2 * tile)
    var states = [model.pixels]
    for i in 0..<4 {
      model.paint(from: point(Double(i * 256 + 100), 100), to: point(Double(i * 256 + 100), 100), radius: 10, sky: true)
      model.endStroke()
      states.append(model.pixels)
      XCTAssertLessThanOrEqual(model.undoBytes, 3 * 2 * tile)
    }
    for wanted in [states[3], states[2], states[1]] {
      model.undo()
      XCTAssertEqual(model.pixels, wanted)
    }
    XCTAssertFalse(model.canUndo, "the first step is gone")
    XCTAssertTrue(model.isModified)
    for wanted in states.dropFirst(2) {
      model.redo()
      XCTAssertEqual(model.pixels, wanted)
    }

    let tight = self.model(1024, 256, limit: 1)
    tight.paint(from: point(100, 100), to: point(100, 100), radius: 10, sky: true)
    tight.endStroke()
    XCTAssertTrue(tight.canUndo, "the newest step always stays")
  }

  func testADragEventCostsTheSameAtTheFirstAndTheFiveHundredthStroke() {
    let model = model(7952, 5304)
    func stroke(_ i: Int) -> Int {
      // the same shape each time, somewhere else and alternately sky and ground, so that it changes pixels
      let x = Double(256 * 2 + (i % 20) * 256 + 30), y = Double(256 * 3 + (i / 20 % 10) * 256 + 30)
      model.beginStroke()
      model.paint(from: point(x, y), to: point(x + 300, y + 40), radius: 25, sky: i % 2 == 0)
      let touched = model.lastTilesTouched
      model.endStroke()
      return touched
    }
    let first = stroke(0)
    XCTAssertGreaterThan(first, 0)
    XCTAssertLessThanOrEqual(first, 6)
    for i in 1..<499 { _ = stroke(i) }
    // the 500th is the first one's shape in the first one's place
    model.beginStroke()
    model.paint(from: point(542, 798), to: point(842, 838), radius: 25, sky: false)
    XCTAssertEqual(model.lastTilesTouched, first)
  }

  func testPaintingTheFirstTransitionKeepsTheSecond() {
    // sky, then a branch, then sky again, then ground: two transitions below the first
    let model = model(50, 100) { _, y in y < 20 || (40..<70).contains(y) }
    model.paint(from: point(0, 20), to: point(50, 20), radius: 4, sky: true)
    model.endStroke()
    for x in 0..<50 {
      for y in 0..<100 {
        let wanted = y < 24 || (40..<70).contains(y)
        XCTAssertEqual(model.pixels[y * 50 + x] == 1, wanted, "\(x),\(y)")
      }
    }
  }
}
