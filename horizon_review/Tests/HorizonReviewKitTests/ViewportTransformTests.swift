// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import HorizonReviewKit

final class ViewportTransformTests: XCTestCase {
  private let image = CGSize(width: 6000, height: 4000)
  private let view = CGSize(width: 900, height: 500)

  private func assertInverse(_ t: ViewportTransform, file: StaticString = #filePath, line: UInt = #line) {
    for point in [CGPoint.zero, CGPoint(x: 17.5, y: 3), CGPoint(x: 6000, y: 4000), CGPoint(x: -40, y: 9000)] {
      let back = t.imagePoint(fromView: t.viewPoint(fromImage: point))
      XCTAssertEqual(back.x, point.x, accuracy: 1e-6, file: file, line: line)
      XCTAssertEqual(back.y, point.y, accuracy: 1e-6, file: file, line: line)
      let forth = t.viewPoint(fromImage: t.imagePoint(fromView: point))
      XCTAssertEqual(forth.x, point.x, accuracy: 1e-6, file: file, line: line)
      XCTAssertEqual(forth.y, point.y, accuracy: 1e-6, file: file, line: line)
    }
  }

  /// Each axis is centred when the image is smaller than the view, and covers it otherwise.
  private func assertNotLost(_ t: ViewportTransform, file: StaticString = #filePath, line: UInt = #line) {
    let r = t.imageRect
    for (low, high, extent) in [(r.minX, r.maxX, t.viewSize.width), (r.minY, r.maxY, t.viewSize.height)] {
      if high - low <= extent + 1e-6 {
        XCTAssertEqual(low, extent - high, accuracy: 1e-6, file: file, line: line)
      } else {
        XCTAssertLessThanOrEqual(low, 1e-6, file: file, line: line)
        XCTAssertGreaterThanOrEqual(high, extent - 1e-6, file: file, line: line)
      }
    }
  }

  func testFitShowsTheWholeImageCentred() {
    let t = ViewportTransform(imageSize: image, viewSize: view)
    XCTAssertEqual(t.scale, 0.125)
    XCTAssertEqual(t.imageRect, CGRect(x: 75, y: 0, width: 750, height: 500))
    assertInverse(t)
  }

  func testInverseAndNotLostAtAnyZoomAndOffset() {
    var t = ViewportTransform(imageSize: image, viewSize: view)
    for scale in [0.01, 0.125, 0.3, 1, 7.3, 32, 1000] {
      t.zoom(to: scale, anchor: CGPoint(x: 10, y: 480))
      assertInverse(t)
      assertNotLost(t)
      for delta in [CGSize(width: 1e7, height: 1e7), CGSize(width: -1e7, height: -1e7),
                    CGSize(width: 13, height: -700)]
      {
        t.pan(by: delta)
        assertInverse(t)
        assertNotLost(t)
      }
    }
    XCTAssertEqual(t.scale, ViewportTransform.maxScale)
    t.zoom(to: 0)
    XCTAssertEqual(t.scale, t.fitScale)
  }

  func testZoomKeepsThePixelUnderTheAnchor() {
    var t = ViewportTransform(imageSize: image, viewSize: view)
    t.zoom(to: 1)
    let anchor = CGPoint(x: 300, y: 200)
    let pixel = t.imagePoint(fromView: anchor)
    t.zoom(by: 3, anchor: anchor)
    XCTAssertEqual(t.viewPoint(fromImage: pixel).x, anchor.x, accuracy: 1e-6)
    XCTAssertEqual(t.viewPoint(fromImage: pixel).y, anchor.y, accuracy: 1e-6)
  }

  func testResizeRefitsOrKeepsTheCentre() {
    var t = ViewportTransform(imageSize: image)
    t.resize(viewSize: view)
    XCTAssertEqual(t.scale, 0.125)
    t.resize(viewSize: CGSize(width: 600, height: 400))
    XCTAssertEqual(t.scale, 0.1)

    t.zoom(to: 1)
    let centre = t.imagePoint(fromView: CGPoint(x: 300, y: 200))
    t.resize(viewSize: view)
    XCTAssertEqual(t.scale, 1)
    XCTAssertEqual(t.imagePoint(fromView: CGPoint(x: 450, y: 250)).x, centre.x, accuracy: 1e-6)
    assertNotLost(t)
  }
}
