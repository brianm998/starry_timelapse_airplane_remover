// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// An edited mask made ready to draw, a tile at a time, so that a stroke redoes only the tiles it changed.
/// Paths are in the mask's own pixels.
final class EditLayer {
  let model: MaskEditModel
  private var edges: [Int: CGPath] = [:]
  private var submittedEdges: [Int: CGPath] = [:]
  private var grays: [Int: CGImage] = [:]

  init(_ model: MaskEditModel) {
    self.model = model
  }

  /// Forgets what the pixels in `rect` were drawn with.
  func invalidate(_ rect: PixelRect) {
    // the boundary at a changed pixel's right or bottom side belongs to the next pixel's tile
    var wider = rect
    wider.x1 += 1
    wider.y1 += 1
    for tile in model.tiles(in: wider) { edges[tile] = nil }
    for tile in model.tiles(in: rect) { grays[tile] = nil }
  }

  func edge(tile: Int) -> CGPath {
    if let path = edges[tile] { return path }
    let path = Self.boundary(model.pixels, width: model.width, rect: model.rect(ofTile: tile))
    edges[tile] = path
    return path
  }

  func submittedEdge(tile: Int) -> CGPath {
    if let path = submittedEdges[tile] { return path }
    let path = Self.boundary(model.submitted, width: model.width, rect: model.rect(ofTile: tile))
    submittedEdges[tile] = path
    return path
  }

  /// The tile's sky as a grey image, white where sky.
  func gray(tile: Int) -> CGImage? {
    if let image = grays[tile] { return image }
    let r = model.rect(ofTile: tile)
    var bytes = Data(capacity: (r.x1 - r.x0) * (r.y1 - r.y0))
    for y in r.y0..<r.y1 {
      bytes.append(contentsOf: model.pixels[(y * model.width + r.x0)..<(y * model.width + r.x1)].map { $0 == 0 ? 0 : 255 })
    }
    guard let provider = CGDataProvider(data: bytes as CFData),
          let image = CGImage(width: r.x1 - r.x0, height: r.y1 - r.y0, bitsPerComponent: 8, bitsPerPixel: 8,
                              bytesPerRow: r.x1 - r.x0, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return nil }
    grays[tile] = image
    return image
  }

  /// The sky/ground boundaries on the top and left sides of the pixels in `rect`.
  static func boundary(_ pixels: [UInt8], width: Int, rect r: PixelRect) -> CGPath {
    let path = CGMutablePath()
    pixels.withUnsafeBufferPointer { p in
      func runs(_ range: Range<Int>, _ differs: (Int) -> Bool, _ segment: (Int, Int) -> Void) {
        var start: Int?
        for i in range {
          if differs(i) {
            if start == nil { start = i }
          } else if let from = start {
            segment(from, i)
            start = nil
          }
        }
        if let from = start { segment(from, range.upperBound) }
      }
      for y in max(r.y0, 1)..<max(r.y1, 1) {
        runs(r.x0..<r.x1, { p[(y - 1) * width + $0] != p[y * width + $0] }) { from, to in
          path.move(to: CGPoint(x: from, y: y))
          path.addLine(to: CGPoint(x: to, y: y))
        }
      }
      for x in max(r.x0, 1)..<max(r.x1, 1) {
        runs(r.y0..<r.y1, { p[$0 * width + x - 1] != p[$0 * width + x] }) { from, to in
          path.move(to: CGPoint(x: x, y: from))
          path.addLine(to: CGPoint(x: x, y: to))
        }
      }
    }
    return path
  }
}
