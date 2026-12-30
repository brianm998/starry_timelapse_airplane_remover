// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// An image drawn into 16-bit samples in its own colour space, so that stored values are not converted.
struct Samples {
  let width: Int
  let height: Int
  /// 1 (grey) or 4 (red, green, blue, unused).
  let channels: Int
  let values: [UInt16]
  let colorSpace: CGColorSpace

  /// Grey images stay one channel only when `keepGray`; otherwise they become RGB.
  init?(_ image: CGImage, width: Int? = nil, height: Int? = nil, keepGray: Bool = false) {
    let width = width ?? image.width
    let height = height ?? image.height
    let own = image.colorSpace
    let gray = keepGray && own?.model == .monochrome
    let space: CGColorSpace
    if let own, gray || own.model == .rgb, own.supportsOutput {
      space = own
    } else {
      guard let fallback = CGColorSpace(name: gray ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB)
      else { return nil }
      space = fallback
    }
    let channels = gray ? 1 : 4
    let alpha: CGImageAlphaInfo = gray ? .none : .noneSkipLast
    var values = [UInt16](repeating: 0, count: width * height * channels)
    let drawn = values.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 16, bytesPerRow: width * channels * 2, space: space,
                                    bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    self.width = width
    self.height = height
    self.channels = channels
    self.values = values
    colorSpace = space
  }
}

/// An 8-bit image that owns `bytes`, four to a pixel.
func makeImage(rgba bytes: [UInt8], width: Int, height: Int, alpha: CGImageAlphaInfo,
               colorSpace: CGColorSpace) -> CGImage?
{
  guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
  return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                 space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                 provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}
