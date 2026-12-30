// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A horizon mask as sky or ground per pixel, rows from the top. Sky is a stored value at or above half
/// of the stored range; the values are never stretched (docs/decisions/1396-horizon-corpus-ingest.md).
public struct MaskImage: Sendable, Equatable {
  public let width: Int
  public let height: Int
  /// 1 for sky, 0 for ground.
  public let pixels: [UInt8]
  /// The mask was not the frame's size and has been scaled to it.
  public let wasScaled: Bool

  public init(width: Int, height: Int, pixels: [UInt8], wasScaled: Bool = false) {
    precondition(pixels.count == width * height)
    self.width = width
    self.height = height
    self.pixels = pixels
    self.wasScaled = wasScaled
  }

  init?(_ image: CGImage) {
    guard let samples = Samples(image, keepGray: true) else { return nil }
    let channels = samples.channels
    // half of 65535, rounded up; an 8-bit v is drawn as v * 257, so 128 and up is sky
    let pixels = samples.values.withUnsafeBufferPointer { values in
      (0..<(samples.width * samples.height)).map { values[$0 * channels] >= 32768 ? UInt8(1) : 0 }
    }
    self.init(width: samples.width, height: samples.height, pixels: pixels)
  }

  public func isSky(x: Int, y: Int) -> Bool {
    pixels[y * width + x] != 0
  }

  /// This mask at the frame's size (nearest pixel), flagged when that changed it.
  public func fitted(toWidth frameWidth: Int, height frameHeight: Int) -> MaskImage {
    if frameWidth == width && frameHeight == height { return self }
    var scaled = [UInt8](repeating: 0, count: frameWidth * frameHeight)
    for y in 0..<frameHeight {
      let row = (y * height / frameHeight) * width
      for x in 0..<frameWidth {
        scaled[y * frameWidth + x] = pixels[row + x * width / frameWidth]
      }
    }
    return MaskImage(width: frameWidth, height: frameHeight, pixels: scaled, wasScaled: true)
  }

  /// Every sky/ground boundary, as lines between pixels in a `size` drawing with the origin at the top left.
  public func edgePath(in size: CGSize) -> CGPath {
    let path = CGMutablePath()
    let sx = size.width / CGFloat(width)
    let sy = size.height / CGFloat(height)

    // Each boundary line between two rows (or columns), with its runs of differing pixels as one segment.
    func trace(lines: Int, length: Int, differs: (Int, Int) -> Bool, point: (Int, Int) -> CGPoint) {
      for line in 1..<max(1, lines) {
        var start: Int?
        for i in 0...length {
          if i < length && differs(line, i) {
            if start == nil { start = i }
          } else if let from = start {
            path.move(to: point(line, from))
            path.addLine(to: point(line, i))
            start = nil
          }
        }
      }
    }

    pixels.withUnsafeBufferPointer { p in
      trace(lines: height, length: width,
            differs: { y, x in p[(y - 1) * width + x] != p[y * width + x] },
            point: { y, x in CGPoint(x: CGFloat(x) * sx, y: CGFloat(y) * sy) })
      trace(lines: width, length: height,
            differs: { x, y in p[y * width + x - 1] != p[y * width + x] },
            point: { x, y in CGPoint(x: CGFloat(x) * sx, y: CGFloat(y) * sy) })
    }
    return path
  }

  /// The sky in one colour, the ground clear. Components are 0...1.
  public func tintImage(red: Double, green: Double, blue: Double, alpha: Double) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    // premultiplied
    let color = [red * alpha, green * alpha, blue * alpha, alpha].map { UInt8((min(1, max(0, $0)) * 255).rounded()) }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<pixels.count where pixels[i] != 0 {
      for c in 0..<4 { bytes[i * 4 + c] = color[c] }
    }
    return makeImage(rgba: bytes, width: width, height: height, alpha: .premultipliedLast, colorSpace: space)
  }
}
