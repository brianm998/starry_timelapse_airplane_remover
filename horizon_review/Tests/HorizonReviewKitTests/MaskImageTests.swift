// SPDX-License-Identifier: GPL-3.0-or-later

import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

final class MaskImageTests: XCTestCase {
  private func load(bits: Int, channels: Int = 1, width: Int, height: Int, type: UTType = .tiff,
                    value: (Int, Int) -> Int) async throws -> MaskImage
  {
    let folder = try ImageFixtures.folder(self)
    let image = try ImageFixtures.image(width: width, height: height, bits: bits, channels: channels) {
      Array(repeating: value($0, $1), count: channels)
    }
    try ImageFixtures.write(image, to: folder.appending(path: "masks/m"), type: type)
    let loader = FrameImageLoader(thumbnailFolder: folder.appending(path: "thumbnails"))
    return try await loader.mask(FolderFile(folder: folder, path: "masks/m"))
  }

  func testUniformSixteenBitSkyStaysSky() async throws {
    let mask = try await load(bits: 16, width: 16, height: 8) { _, _ in 65535 }
    XCTAssertEqual(mask.pixels, Array(repeating: 1, count: 128))
    // dim all over: a stretch would have made some of it sky
    let ground = try await load(bits: 16, width: 16, height: 8) { x, _ in x * 100 }
    XCTAssertEqual(ground.pixels, Array(repeating: 0, count: 128))
  }

  func testHalfRangeIsSky() async throws {
    let deep = [0, 255, 32767, 32768, 65535]
    for channels in [1, 3] {
      let mask = try await load(bits: 16, channels: channels, width: 5, height: 1) { x, _ in deep[x] }
      XCTAssertEqual(mask.pixels, [0, 0, 0, 1, 1], "\(channels) channels")
    }
    let shallow = [0, 1, 127, 128, 255]
    for type in [UTType.tiff, .png] {
      let mask = try await load(bits: 8, width: 5, height: 1, type: type) { x, _ in shallow[x] }
      XCTAssertEqual(mask.pixels, [0, 0, 0, 1, 1], type.identifier)
    }
  }

  func testEdgeHasBothTransitionsOfAColumn() async throws {
    // sky, then ground, then sky again below: rows 0-2 and 6-7 are sky
    let mask = try await load(bits: 8, width: 4, height: 8) { _, y in y < 3 || y >= 6 ? 255 : 0 }
    XCTAssertEqual(segments(mask.edgePath(in: CGSize(width: 40, height: 80))), [
      [CGPoint(x: 0, y: 30), CGPoint(x: 40, y: 30)],
      [CGPoint(x: 0, y: 60), CGPoint(x: 40, y: 60)],
    ])
  }

  func testEdgeHasVerticalBoundariesAndNoneForAUniformMask() {
    let split = MaskImage(width: 2, height: 2, pixels: [1, 0, 1, 0])
    XCTAssertEqual(segments(split.edgePath(in: CGSize(width: 2, height: 2))),
                   [[CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 2)]])
    let sky = MaskImage(width: 2, height: 2, pixels: [1, 1, 1, 1])
    XCTAssertTrue(sky.edgePath(in: CGSize(width: 2, height: 2)).isEmpty)
  }

  func testAnotherSizeIsScaledAndFlagged() {
    let mask = MaskImage(width: 2, height: 2, pixels: [1, 1, 0, 0])
    XCTAssertFalse(mask.fitted(toWidth: 2, height: 2).wasScaled)
    let scaled = mask.fitted(toWidth: 4, height: 4)
    XCTAssertTrue(scaled.wasScaled)
    XCTAssertEqual(scaled.pixels, Array(repeating: 1, count: 8) + Array(repeating: 0, count: 8))
  }

  func testTintCoversOnlyTheSky() throws {
    let mask = MaskImage(width: 1, height: 2, pixels: [1, 0])
    let tint = try XCTUnwrap(mask.tintImage(red: 0, green: 1, blue: 0, alpha: 0.5))
    let data = try XCTUnwrap(tint.dataProvider?.data) as Data
    XCTAssertEqual([UInt8](data), [0, 128, 0, 128, 0, 0, 0, 0])
  }

  private func segments(_ path: CGPath) -> [[CGPoint]] {
    var segments: [[CGPoint]] = []
    var start = CGPoint.zero
    path.applyWithBlock { element in
      switch element.pointee.type {
      case .moveToPoint: start = element.pointee.points[0]
      case .addLineToPoint: segments.append([start, element.pointee.points[0]])
      default: XCTFail("unexpected element")
      }
    }
    return segments
  }
}
