// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

/// Image files written at run time: `*.tif` is git-ignored.
enum ImageFixtures {
  static func folder(_ test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "horizon-review-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  /// `pixel` gives each pixel's components (1 for grey, 3 for RGB) in the depth's own range.
  static func image(width: Int, height: Int, bits: Int, channels: Int,
                    pixel: (Int, Int) -> [Int]) throws -> CGImage
  {
    let stored = channels == 1 ? 1 : 4
    var data = Data()
    for y in 0..<height {
      for x in 0..<width {
        let values = pixel(x, y)
        XCTAssertEqual(values.count, channels)
        for c in 0..<stored {
          let value = c < values.count ? values[c] : 0
          data.append(UInt8(value & 0xff))
          if bits == 16 { data.append(UInt8(value >> 8)) }
        }
      }
    }
    let space = try XCTUnwrap(CGColorSpace(name: channels == 1 ? CGColorSpace.genericGrayGamma2_2
                                                               : CGColorSpace.sRGB))
    var info = (channels == 1 ? CGImageAlphaInfo.none : .noneSkipLast).rawValue
    if bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
    return try XCTUnwrap(CGImage(
      width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * stored,
      bytesPerRow: width * stored * bits / 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
      provider: try XCTUnwrap(CGDataProvider(data: data as CFData)), decode: nil,
      shouldInterpolate: false, intent: .defaultIntent))
  }

  static func write(_ image: CGImage, to url: URL, type: UTType) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
      url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image,
                               [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }

  /// One pixel's red, green and blue, 0...65535.
  static func rgb(_ image: CGImage, x: Int, y: Int) throws -> [Int] {
    let samples = try XCTUnwrap(Samples(image))
    let start = (y * samples.width + x) * 4
    return samples.values[start..<start + 3].map(Int.init)
  }
}
