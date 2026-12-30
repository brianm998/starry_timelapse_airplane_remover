// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A brightening of a frame: one gain and offset for all three channels, so colour does not shift.
/// Values are in 0...1. Only ever for frames: a mask must never be stretched.
public struct Levels: Equatable, Sendable {
  public var gain: Double
  public var offset: Double

  public init(gain: Double = 1, offset: Double = 0) {
    self.gain = gain
    self.offset = offset
  }

  public static let off = Levels()

  static let lowFraction = 0.005
  static let highFraction = 0.995
  static let measuredLongEdge = 512

  /// Maps the 0.5 and 99.5 percentiles of luminance to black and white, measured on a downsampled
  /// copy. A flat frame (black included) is left as it is.
  public static func auto(for image: CGImage) -> Levels {
    let scale = min(1, Double(measuredLongEdge) / Double(max(image.width, image.height)))
    guard let samples = Samples(image,
                                width: max(1, Int((Double(image.width) * scale).rounded())),
                                height: max(1, Int((Double(image.height) * scale).rounded())))
    else { return .off }
    let values = samples.values
    var luminance = stride(from: 0, to: values.count, by: 4).map {
      (0.2126 * Double(values[$0]) + 0.7152 * Double(values[$0 + 1]) + 0.0722 * Double(values[$0 + 2])) / 65535
    }
    luminance.sort()
    let low = luminance[Int((Double(luminance.count - 1) * lowFraction).rounded())]
    let high = luminance[Int((Double(luminance.count - 1) * highFraction).rounded())]
    guard high - low > 1 / 65535 else { return .off }
    return Levels(gain: 1 / (high - low), offset: -low / (high - low))
  }

  /// These levels followed by a manual exposure, in stops.
  public func exposed(by stops: Double) -> Levels {
    let factor = pow(2, stops)
    return Levels(gain: gain * factor, offset: offset * factor)
  }

  public func value(_ input: Double) -> Double {
    min(1, max(0, input * gain + offset))
  }

  /// An 8-bit copy with the levels applied; the image itself when there is nothing to do. A pixel with
  /// a channel pushed past white is dimmed as a whole, so that it keeps its colour.
  /// Takes a while on a full-size frame: call off the main thread.
  public func apply(to image: CGImage) -> CGImage? {
    if self == .off { return image }
    guard let samples = Samples(image) else { return nil }
    // not limited at white yet: that is per pixel
    let table = (0...65535).map { Float(max(0, Double($0) / 65535 * gain + offset)) }
    var bytes = [UInt8](repeating: 255, count: samples.values.count)
    samples.values.withUnsafeBufferPointer { input in
      bytes.withUnsafeMutableBufferPointer { output in
        for pixel in stride(from: 0, to: input.count, by: 4) {
          let red = table[Int(input[pixel])]
          let green = table[Int(input[pixel + 1])]
          let blue = table[Int(input[pixel + 2])]
          let scale = 255 / max(1, red, green, blue)
          output[pixel] = UInt8((red * scale).rounded())
          output[pixel + 1] = UInt8((green * scale).rounded())
          output[pixel + 2] = UInt8((blue * scale).rounded())
        }
      }
    }
    return makeImage(rgba: bytes, width: samples.width, height: samples.height, alpha: .noneSkipLast,
                     colorSpace: samples.colorSpace)
  }
}
