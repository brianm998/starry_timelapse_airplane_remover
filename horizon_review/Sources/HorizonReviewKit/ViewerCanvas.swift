// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Everything the canvas draws.
struct CanvasScene {
  /// Screen-constant widths, in view points.
  static let outlineWidth: CGFloat = 1.5
  static let bandAlpha = 0.35
  static let dashLength: CGFloat = 4

  var picture: CGImage?
  var transform: ViewportTransform
  var mode: OverlayMode
  var color: ViewerColor
  var opacity: Double
  var mask: MaskLayer?
  var firstMask: MaskLayer?
  var firstMaskColor: ViewerColor
  var band: MaskLayer?
  var bandColor: ViewerColor
  /// The mask being edited, drawn in place of `mask`.
  var edit: EditLayer?

  /// Draws into a context whose origin is at the top left, in view points. Only `dirty` of an edited mask is
  /// drawn, all of it when nil.
  func draw(in context: CGContext, dirty: CGRect? = nil) {
    guard let picture else { return }
    let rect = transform.imageRect
    context.saveGState()
    defer { context.restoreGState() }

    // magnified pixels stay sharp
    context.interpolationQuality = rect.width > CGFloat(picture.width) ? .none : .high
    upright(context, rect) { context.draw(picture, in: $0) }
    context.interpolationQuality = .none

    if let band { fill(band, bandColor.cgColor(alpha: Self.bandAlpha), in: context, rect) }
    if let edit {
      draw(edit, in: context, rect, dirty: dirty ?? rect)
    } else if let mask {
      switch mode {
      case .off: break
      case .outline: stroke(mask, color.cgColor(alpha: opacity), in: context, rect)
      case .tint: fill(mask, color.cgColor(alpha: opacity), in: context, rect)
      }
    }
    if let firstMask { stroke(firstMask, firstMaskColor.cgColor(), in: context, rect) }
  }

  private func draw(_ layer: EditLayer, in context: CGContext, _ rect: CGRect, dirty: CGRect) {
    guard mode != .off else { return }
    let model = layer.model
    let sx = rect.width / CGFloat(model.width), sy = rect.height / CGFloat(model.height)
    // a line reaches past its pixels by half its width
    let area = dirty.insetBy(dx: -Self.outlineWidth * 2, dy: -Self.outlineWidth * 2).intersection(rect)
    guard !area.isNull, sx > 0, sy > 0 else { return }
    let tiles = model.tiles(in: PixelRect(x0: Int((area.minX - rect.minX) / sx) - 1,
                                          y0: Int((area.minY - rect.minY) / sy) - 1,
                                          x1: Int(((area.maxX - rect.minX) / sx).rounded(.up)) + 1,
                                          y1: Int(((area.maxY - rect.minY) / sy).rounded(.up)) + 1))
    let toView = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: sx, y: sy)

    if mode == .tint {
      for tile in tiles {
        let r = model.rect(ofTile: tile)
        guard let gray = layer.gray(tile: tile) else { continue }
        upright(context, CGRect(x: r.x0, y: r.y0, width: r.x1 - r.x0, height: r.y1 - r.y0).applying(toView)) { local in
          context.clip(to: local, mask: gray)
          context.setFillColor(color.cgColor(alpha: opacity))
          context.fill(local)
        }
      }
    }

    func path(_ edge: (Int) -> CGPath) -> CGPath {
      let path = CGMutablePath()
      for tile in tiles { path.addPath(edge(tile), transform: toView) }
      return path
    }
    context.setLineCap(.square)
    if mode == .outline {
      context.addPath(path { layer.edge(tile: $0) })
      context.setStrokeColor(color.cgColor(alpha: opacity))
      context.setLineWidth(Self.outlineWidth)
      context.strokePath()
    }
    // The submitted edge, dashed: cut out by diagonal stripes in view points, since a jagged horizon is too many
    // short segments for a line dash to show.
    context.saveGState()
    context.addPath(Self.stripes(over: area))
    context.clip()
    context.addPath(path { layer.submittedEdge(tile: $0) })
    context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.setLineWidth(1)
    context.strokePath()
    context.restoreGState()
  }

  /// Every other diagonal band across `area`, placed by the view's origin so that partial redraws agree.
  private static func stripes(over area: CGRect) -> CGPath {
    let path = CGMutablePath()
    let period = dashLength * 2
    var sum = ((area.minX + area.minY) / period).rounded(.down) * period
    while sum < area.maxX + area.maxY {
      path.addLines(between: [CGPoint(x: sum - area.minY, y: area.minY),
                              CGPoint(x: sum + dashLength - area.minY, y: area.minY),
                              CGPoint(x: sum + dashLength - area.maxY, y: area.maxY),
                              CGPoint(x: sum - area.maxY, y: area.maxY)])
      path.closeSubpath()
      sum += period
    }
    return path
  }

  /// `body` draws into the rectangle's own, bottom-up coordinates, so that images are not upside down.
  private func upright(_ context: CGContext, _ rect: CGRect, _ body: (CGRect) -> Void) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    body(CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
  }

  private func fill(_ layer: MaskLayer, _ color: CGColor, in context: CGContext, _ rect: CGRect) {
    upright(context, rect) { local in
      context.clip(to: local, mask: layer.gray)
      context.setFillColor(color)
      context.fill(local)
    }
  }

  private func stroke(_ layer: MaskLayer, _ color: CGColor, in context: CGContext, _ rect: CGRect) {
    var toView = CGAffineTransform(translationX: rect.minX, y: rect.minY)
      .scaledBy(x: rect.width / CGFloat(layer.width), y: rect.height / CGFloat(layer.height))
    guard let path = layer.edge.copy(using: &toView) else { return }
    context.addPath(path)
    context.setStrokeColor(color)
    context.setLineWidth(Self.outlineWidth)
    context.setLineCap(.square)
    context.strokePath()
  }
}

/// Zoom by pinch and by scroll with Command, pan by drag and scroll, and the viewer's keys. While editing, a drag
/// paints and panning is a drag with Space held, or a scroll.
final class ViewerCanvasView: NSView {
  var scene: CanvasScene? { didSet { needsDisplay = true } }
  weak var model: ViewerModel?
  /// Where the pointer is, for the brush ring; nil when it is not over the canvas.
  private(set) var pointer: CGPoint?
  private var spaceHeld = false
  private var optionHeld = false

  private var isEditing: Bool { model?.isEditing ?? false }

  override init(frame: NSRect) {
    super.init(frame: frame)
    clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not used") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.makeFirstResponder(self)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.setFill()
    bounds.fill()
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    scene?.draw(in: context, dirty: dirtyRect)
    if isEditing { drawTools(in: context) }
  }

  /// The line being drawn, and the brush's ring under the pointer.
  private func drawTools(in context: CGContext) {
    guard let model else { return }
    let line = model.linePoints.map { model.transform.viewPoint(fromImage: $0) }
    if line.count > 1 {
      context.addLines(between: line)
      context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
      context.setLineWidth(2)
      context.strokePath()
    }
    guard model.tool != .line, !spaceHeld, let ring = ringRect else { return }
    let sky = model.effectiveTool(option: optionHeld) == .sky
    for (color, width) in [(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6), 3.0),
                           (sky ? CGColor(srgbRed: 0.3, green: 0.8, blue: 1, alpha: 1)
                              : CGColor(srgbRed: 1, green: 0.65, blue: 0.1, alpha: 1), 1.5)]
    {
      context.setStrokeColor(color)
      context.setLineWidth(width)
      context.strokeEllipse(in: ring)
    }
  }

  private var ringRect: CGRect? {
    guard let pointer, let size = model?.brushSize else { return nil }
    return CGRect(x: pointer.x - size / 2, y: pointer.y - size / 2, width: size, height: size)
  }

  private func redrawRing() {
    if let ring = ringRect { setNeedsDisplay(ring.insetBy(dx: -3, dy: -3)) }
  }

  private func movePointer(to point: CGPoint?) {
    redrawRing()
    pointer = point
    redrawRing()
  }

  /// Draws again what an edit changed, given in image pixels.
  private func redraw(_ changed: PixelRect?) {
    guard let changed, let transform = model?.transform else { return }
    let from = transform.viewPoint(fromImage: CGPoint(x: changed.x0, y: changed.y0))
    let to = transform.viewPoint(fromImage: CGPoint(x: changed.x1, y: changed.y1))
    setNeedsDisplay(CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
      .insetBy(dx: -4, dy: -4))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(NSTrackingArea(rect: .zero,
                                   options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                             .inVisibleRect],
                                   owner: self))
  }

  override func mouseMoved(with event: NSEvent) {
    optionHeld = event.modifierFlags.contains(.option)
    if isEditing { movePointer(to: convert(event.locationInWindow, from: nil)) }
  }

  override func mouseExited(with event: NSEvent) {
    movePointer(to: nil)
  }

  override func flagsChanged(with event: NSEvent) {
    optionHeld = event.modifierFlags.contains(.option)
    redrawRing()
    super.flagsChanged(with: event)
  }

  override func keyUp(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " ", spaceHeld {
      spaceHeld = false
      redrawRing()
    } else {
      super.keyUp(with: event)
    }
  }

  override func resignFirstResponder() -> Bool {
    spaceHeld = false
    return super.resignFirstResponder()
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    press(at: point, option: event.modifierFlags.contains(.option))
  }

  override func mouseDragged(with event: NSEvent) {
    drag(to: convert(event.locationInWindow, from: nil), by: CGSize(width: event.deltaX, height: event.deltaY),
         option: event.modifierFlags.contains(.option))
  }

  override func mouseUp(with event: NSEvent) {
    release()
  }

  func press(at point: CGPoint, option: Bool) {
    guard isEditing, !spaceHeld else { return }
    optionHeld = option
    movePointer(to: point)
    redraw(model?.pointerDown(at: point, option: option))
  }

  func drag(to point: CGPoint, by delta: CGSize, option: Bool) {
    guard isEditing, !spaceHeld else {
      model?.pan(by: delta)
      return
    }
    optionHeld = option
    movePointer(to: point)
    let before = model?.linePoints.last
    redraw(model?.pointerDragged(to: point, option: option))
    if let before, let transform = model?.transform {
      let from = transform.viewPoint(fromImage: before)
      setNeedsDisplay(CGRect(x: min(from.x, point.x), y: min(from.y, point.y),
                             width: abs(from.x - point.x), height: abs(from.y - point.y)).insetBy(dx: -3, dy: -3))
    }
  }

  func release() {
    // the line's preview goes, whatever it changed
    let line = model?.linePoints.isEmpty == false
    redraw(model?.pointerUp())
    if line { needsDisplay = true }
  }

  override func magnify(with event: NSEvent) {
    model?.zoom(by: 1 + event.magnification, anchor: convert(event.locationInWindow, from: nil))
  }

  override func scrollWheel(with event: NSEvent) {
    // a wheel without precise deltas counts lines
    let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
    let delta = CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit)
    if event.modifierFlags.contains(.command) {
      model?.zoom(by: exp(delta.height * 0.005), anchor: convert(event.locationInWindow, from: nil))
    } else {
      model?.pan(by: delta)
    }
  }

  override func keyDown(with event: NSEvent) {
    if !handle(key: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags) {
      super.keyDown(with: event)
    }
  }

  /// Left and Right step, O cycles the overlay, 0 fits, 1 is 100%. While editing, [ and ] size the brush and Space
  /// held turns a drag into a pan.
  func handle(key: String, modifiers: NSEvent.ModifierFlags) -> Bool {
    guard let model, modifiers.isDisjoint(with: [.command, .control]) else { return false }
    if isEditing {
      // Option is held to swap the brushes, so it does not keep these from working
      switch key {
      case "[", "]":
        redrawRing()
        model.changeBrushSize(by: key == "[" ? -1 : 1)
        redrawRing()
        return true
      case " ":
        spaceHeld = true
        needsDisplay = true
        return true
      default: break
      }
    }
    guard !modifiers.contains(.option) else { return false }
    switch key {
    case String(UnicodeScalar(NSLeftArrowFunctionKey)!): model.step(-1)
    case String(UnicodeScalar(NSRightArrowFunctionKey)!): model.step(1)
    case "o", "O": model.cycleOverlay()
    case "0": model.fit()
    case "1": model.showActualSize()
    default: return false
    }
    return true
  }
}

struct ViewerCanvas: NSViewRepresentable {
  let model: ViewerModel
  let scene: CanvasScene

  func makeNSView(context: Context) -> ViewerCanvasView {
    ViewerCanvasView(frame: .zero)
  }

  func updateNSView(_ view: ViewerCanvasView, context: Context) {
    view.model = model
    view.scene = scene
  }
}
