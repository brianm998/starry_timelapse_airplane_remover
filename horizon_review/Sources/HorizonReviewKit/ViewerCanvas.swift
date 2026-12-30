// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Everything the canvas draws.
struct CanvasScene {
  /// Screen-constant widths, in view points.
  static let outlineWidth: CGFloat = 1.5
  static let bandAlpha = 0.35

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

  /// Draws into a context whose origin is at the top left, in view points.
  func draw(in context: CGContext) {
    guard let picture else { return }
    let rect = transform.imageRect
    context.saveGState()
    defer { context.restoreGState() }

    // magnified pixels stay sharp
    context.interpolationQuality = rect.width > CGFloat(picture.width) ? .none : .high
    upright(context, rect) { context.draw(picture, in: $0) }
    context.interpolationQuality = .none

    if let band { fill(band, bandColor.cgColor(alpha: Self.bandAlpha), in: context, rect) }
    if let mask {
      switch mode {
      case .off: break
      case .outline: stroke(mask, color.cgColor(alpha: opacity), in: context, rect)
      case .tint: fill(mask, color.cgColor(alpha: opacity), in: context, rect)
      }
    }
    if let firstMask { stroke(firstMask, firstMaskColor.cgColor(), in: context, rect) }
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

/// Zoom by pinch and by scroll with Command, pan by drag and scroll, and the viewer's keys.
final class ViewerCanvasView: NSView {
  var scene: CanvasScene? { didSet { needsDisplay = true } }
  weak var model: ViewerModel?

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
    if let context = NSGraphicsContext.current?.cgContext { scene?.draw(in: context) }
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
  }

  override func mouseDragged(with event: NSEvent) {
    model?.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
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

  /// Left and Right step, O cycles the overlay, 0 fits, 1 is 100%.
  func handle(key: String, modifiers: NSEvent.ModifierFlags) -> Bool {
    guard let model, modifiers.isDisjoint(with: [.command, .control, .option]) else { return false }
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
