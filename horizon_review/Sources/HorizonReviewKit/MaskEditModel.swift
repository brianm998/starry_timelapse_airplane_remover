// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A rectangle of whole pixels, `x1` and `y1` not included.
public struct PixelRect: Equatable, Sendable {
  public var x0, y0, x1, y1: Int

  public init(x0: Int, y0: Int, x1: Int, y1: Int) {
    (self.x0, self.y0, self.x1, self.y1) = (x0, y0, x1, y1)
  }

  public var isEmpty: Bool { x1 <= x0 || y1 <= y0 }

  public func union(_ other: PixelRect) -> PixelRect {
    PixelRect(x0: min(x0, other.x0), y0: min(y0, other.y0), x1: max(x1, other.x1), y1: max(y1, other.y1))
  }
}

/// A mask being corrected: one byte per pixel (1 sky, 0 ground), rows from the top, and an undo stack of the
/// tiles each step changed. Painting touches only the tiles under the brush, whatever came before. All points
/// are in image pixels; a pixel is painted when its centre is covered.
public final class MaskEditModel {
  public static let tileSize = 256
  public static let undoByteLimit = 512 << 20
  /// The smallest radius that always covers at least the centre of the pixel under the pointer.
  static let minimumRadius: CGFloat = 0.75

  private struct TileChange {
    let tile: Int
    let before: [UInt8]
    let after: [UInt8]
  }

  private struct Step {
    var changes: [TileChange]
    var bytes: Int { changes.reduce(0) { $0 + $1.before.count + $1.after.count } }
  }

  public let width: Int
  public let height: Int
  public private(set) var pixels: [UInt8]
  /// The mask as it was opened.
  public let submitted: [UInt8]
  /// The tiles the last painting call examined.
  public private(set) var lastTilesTouched = 0
  /// What the undo and redo steps hold.
  public private(set) var undoBytes = 0

  private let byteLimit: Int
  private var undoSteps: [Step] = []
  private var redoSteps: [Step] = []
  /// The tiles the running stroke has changed, as they were before it.
  private var pending: [Int: [UInt8]] = [:]
  private var touched: Set<Int> = []
  /// The tiles that differ from `submitted`.
  private var modified: Set<Int> = []

  public init(_ mask: MaskImage, byteLimit: Int = MaskEditModel.undoByteLimit) {
    width = mask.width
    height = mask.height
    submitted = mask.pixels.map { $0 == 0 ? 0 : 1 }
    pixels = submitted
    self.byteLimit = byteLimit
    // its own copy now, not at the first stroke
    pixels.withUnsafeMutableBufferPointer { _ in }
  }

  public var isModified: Bool { !modified.isEmpty }
  public var isStroking: Bool { !pending.isEmpty }
  public var canUndo: Bool { !undoSteps.isEmpty }
  public var canRedo: Bool { !redoSteps.isEmpty }
  public var hasHistory: Bool { canUndo || canRedo }

  public var mask: MaskImage { MaskImage(width: width, height: height, pixels: pixels) }

  // MARK: tiles

  var tilesAcross: Int { (width + Self.tileSize - 1) / Self.tileSize }
  var tilesDown: Int { (height + Self.tileSize - 1) / Self.tileSize }

  func rect(ofTile tile: Int) -> PixelRect {
    let x = tile % tilesAcross * Self.tileSize, y = tile / tilesAcross * Self.tileSize
    return PixelRect(x0: x, y0: y, x1: min(x + Self.tileSize, width), y1: min(y + Self.tileSize, height))
  }

  /// The tiles that hold any of `rect`.
  func tiles(in rect: PixelRect) -> [Int] {
    let x0 = max(rect.x0, 0), y0 = max(rect.y0, 0), x1 = min(rect.x1, width), y1 = min(rect.y1, height)
    guard x1 > x0, y1 > y0 else { return [] }
    let size = Self.tileSize
    return (y0 / size...(y1 - 1) / size).flatMap { row in
      (x0 / size...(x1 - 1) / size).map { row * tilesAcross + $0 }
    }
  }

  private func bytes(ofTile tile: Int, in buffer: [UInt8]) -> [UInt8] {
    let r = rect(ofTile: tile)
    var copy: [UInt8] = []
    copy.reserveCapacity((r.x1 - r.x0) * (r.y1 - r.y0))
    for y in r.y0..<r.y1 { copy.append(contentsOf: buffer[(y * width + r.x0)..<(y * width + r.x1)]) }
    return copy
  }

  private func write(_ bytes: [UInt8], toTile tile: Int) {
    let r = rect(ofTile: tile)
    let count = r.x1 - r.x0
    pixels.withUnsafeMutableBufferPointer { buffer in
      bytes.withUnsafeBufferPointer { source in
        for y in r.y0..<r.y1 {
          memcpy(buffer.baseAddress! + y * width + r.x0, source.baseAddress! + (y - r.y0) * count, count)
        }
      }
    }
  }

  private func noteModified(_ tile: Int) {
    let r = rect(ofTile: tile)
    let count = r.x1 - r.x0
    let same = pixels.withUnsafeBufferPointer { now in
      submitted.withUnsafeBufferPointer { then in
        (r.y0..<r.y1).allSatisfy { y in
          memcmp(now.baseAddress! + y * width + r.x0, then.baseAddress! + y * width + r.x0, count) == 0
        }
      }
    }
    if same { modified.remove(tile) } else { modified.insert(tile) }
  }

  /// Sets row `y` from `x0` up to `x1`, both inside the image, keeping each tile's bytes before its first change.
  private func fill(row y: Int, from x0: Int, to x1: Int, value: UInt8) {
    var x = x0
    while x < x1 {
      let tile = y / Self.tileSize * tilesAcross + x / Self.tileSize
      let end = min(x1, (x / Self.tileSize + 1) * Self.tileSize)
      let start = y * width + x, count = end - x
      touched.insert(tile)
      let changes = pixels.withUnsafeBufferPointer { memchr($0.baseAddress! + start, Int32(1 - value), count) != nil }
      if changes {
        if pending[tile] == nil { pending[tile] = bytes(ofTile: tile, in: pixels) }
        pixels.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress! + start, Int32(value), count) }
      }
      x = end
    }
  }

  // MARK: brush

  /// Starts a stroke: everything painted until `endStroke` is one undo step.
  public func beginStroke() {
    endStroke()
  }

  /// A round brush drawn from one point to the next, so that a fast drag leaves no gaps. Returns the rectangle
  /// it may have changed, nil when it misses the image.
  @discardableResult
  public func paint(from a: CGPoint, to b: CGPoint, radius: CGFloat, sky: Bool) -> PixelRect? {
    touched = []
    defer { lastTilesTouched = touched.count }
    let r = Double(max(radius, Self.minimumRadius))
    let ax = Double(a.x), ay = Double(a.y), bx = Double(b.x), by = Double(b.y)
    guard r.isFinite, [ax, ay, bx, by].allSatisfy(\.isFinite),
          let y0 = Self.index(min(ay, by) - r - 0.5, rounding: .up, limit: height),
          let y1 = Self.index(max(ay, by) + r - 0.5, rounding: .down, limit: height, adding: 1),
          let x0 = Self.index(min(ax, bx) - r - 0.5, rounding: .up, limit: width),
          let x1 = Self.index(max(ax, bx) + r - 0.5, rounding: .down, limit: width, adding: 1),
          x1 > x0, y1 > y0
    else { return nil }

    let dx = bx - ax, dy = by - ay
    let length = (dx * dx + dy * dy).squareRoot()
    for y in y0..<y1 {
      let py = Double(y) + 0.5
      // the shape is convex, so a row of it is one span: the two round ends and the straight part between
      var low = Double.infinity, high = -Double.infinity
      for (cx, cy) in [(ax, ay), (bx, by)] where abs(py - cy) <= r {
        let half = (r * r - (py - cy) * (py - cy)).squareRoot()
        low = min(low, cx - half)
        high = max(high, cx + half)
      }
      if length > 0, let body = Self.body(y: py - ay, ux: dx / length, uy: dy / length, length: length, radius: r) {
        low = min(low, ax + body.lowerBound)
        high = max(high, ax + body.upperBound)
      }
      guard low <= high,
            let from = Self.index(low - 0.5, rounding: .up, limit: width),
            let to = Self.index(high - 0.5, rounding: .down, limit: width, adding: 1),
            to > from
      else { continue }
      fill(row: y, from: from, to: to, value: sky ? 1 : 0)
    }
    return PixelRect(x0: x0, y0: y0, x1: x1, y1: y1)
  }

  /// The x offsets from the segment's start at which the row `y` above it lies beside the segment.
  private static func body(y: Double, ux: Double, uy: Double, length: Double, radius: Double) -> ClosedRange<Double>? {
    var low = -Double.infinity, high = Double.infinity
    // along the segment 0...length, across it -radius...radius; each is k * x + m
    for (k, m, from, to) in [(ux, y * uy, 0, length), (-uy, y * ux, -radius, radius)] {
      if abs(k) < 1e-12 {
        if m < from || m > to { return nil }
      } else {
        let first = (from - m) / k, second = (to - m) / k
        low = max(low, min(first, second))
        high = min(high, max(first, second))
      }
    }
    return low <= high ? low...high : nil
  }

  /// `value` rounded to a pixel index, kept in 0...`limit`; safe for any finite value.
  private static func index(_ value: Double, rounding: FloatingPointRoundingRule, limit: Int,
                            adding: Int = 0) -> Int?
  {
    guard value.isFinite else { return nil }
    let rounded = value.rounded(rounding) + Double(adding)
    return Int(min(max(rounded, 0), Double(limit)))
  }

  /// Ends the running stroke as one undo step; false when it changed nothing.
  @discardableResult
  public func endStroke() -> Bool {
    guard !pending.isEmpty else { return false }
    let changes = pending.compactMap { tile, before -> TileChange? in
      let after = bytes(ofTile: tile, in: pixels)
      return after == before ? nil : TileChange(tile: tile, before: before, after: after)
    }
    pending = [:]
    guard !changes.isEmpty else { return false }
    for change in changes { noteModified(change.tile) }
    push(Step(changes: changes))
    return true
  }

  // MARK: line

  /// The horizon drawn freehand: every column the line crosses becomes sky above it and ground below, the last
  /// pass winning. The other columns stay. One undo step.
  @discardableResult
  public func drawLine(_ points: [CGPoint]) -> PixelRect? {
    endStroke()
    touched = []
    defer { lastTilesTouched = touched.count }
    // the number of sky rows of each crossed column
    var sky = [Int?](repeating: nil, count: width)
    for (a, b) in zip(points, points.dropFirst()) {
      let ax = Double(a.x), ay = Double(a.y), bx = Double(b.x), by = Double(b.y)
      guard [ax, ay, bx, by].allSatisfy(\.isFinite),
            let from = Self.index(min(ax, bx) - 0.5, rounding: .up, limit: width),
            let to = Self.index(max(ax, bx) - 0.5, rounding: .down, limit: width, adding: 1),
            to > from
      else { continue }
      for x in from..<to {
        // a segment straight up or down ends where the pointer went last
        let t = ax == bx ? 1 : (Double(x) + 0.5 - ax) / (bx - ax)
        sky[x] = Self.index(ay + t * (by - ay) - 0.5, rounding: .up, limit: height)
      }
    }
    guard let first = sky.firstIndex(where: { $0 != nil }), let last = sky.lastIndex(where: { $0 != nil })
    else { return nil }

    for y in 0..<height {
      var x = first
      while x <= last {
        guard let rows = sky[x] else {
          x += 1
          continue
        }
        let above = y < rows
        var end = x + 1
        while end <= last, let next = sky[end], (y < next) == above { end += 1 }
        fill(row: y, from: x, to: end, value: above ? 1 : 0)
        x = end
      }
    }
    endStroke()
    return PixelRect(x0: first, y0: 0, x1: last + 1, y1: height)
  }

  // MARK: undo

  /// Back to the mask as it was opened, itself one undo step.
  @discardableResult
  public func revert() -> PixelRect? {
    endStroke()
    let changes = modified.map { tile in
      TileChange(tile: tile, before: bytes(ofTile: tile, in: pixels), after: bytes(ofTile: tile, in: submitted))
    }
    guard !changes.isEmpty else { return nil }
    let rect = apply(changes, \.after)
    push(Step(changes: changes))
    return rect
  }

  @discardableResult
  public func undo() -> PixelRect? {
    endStroke()
    guard let step = undoSteps.popLast() else { return nil }
    redoSteps.append(step)
    return apply(step.changes, \.before)
  }

  @discardableResult
  public func redo() -> PixelRect? {
    endStroke()
    guard let step = redoSteps.popLast() else { return nil }
    undoSteps.append(step)
    return apply(step.changes, \.after)
  }

  private func apply(_ changes: [TileChange], _ side: KeyPath<TileChange, [UInt8]>) -> PixelRect? {
    var changed: PixelRect?
    for change in changes {
      write(change[keyPath: side], toTile: change.tile)
      noteModified(change.tile)
      let r = rect(ofTile: change.tile)
      changed = changed?.union(r) ?? r
    }
    return changed
  }

  /// A new step ends what could be redone. The oldest go when the limit is passed; the newest always stays.
  private func push(_ step: Step) {
    undoBytes -= redoSteps.reduce(0) { $0 + $1.bytes }
    redoSteps = []
    undoSteps.append(step)
    undoBytes += step.bytes
    while undoBytes > byteLimit && undoSteps.count > 1 {
      undoBytes -= undoSteps.removeFirst().bytes
    }
  }
}
