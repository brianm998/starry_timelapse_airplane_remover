// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// Where an image lies in a view. View points and image pixels both have their origin at the top left.
/// Along each axis an image smaller than the view is centred, and a larger one always covers the view,
/// so it can never be panned out of sight.
public struct ViewportTransform: Equatable, Sendable {
  /// Points per image pixel at the most, unless fitting needs more.
  public static let maxScale: CGFloat = 32

  public private(set) var imageSize: CGSize
  public private(set) var viewSize: CGSize
  /// View points per image pixel.
  public private(set) var scale: CGFloat = 1
  /// The view position of the image's top left corner.
  public private(set) var origin: CGPoint = .zero
  /// The image follows the view's size, until it is zoomed.
  public private(set) var isFit = true

  public init(imageSize: CGSize = .zero, viewSize: CGSize = .zero) {
    self.imageSize = imageSize
    self.viewSize = viewSize
    fit()
  }

  private var isEmpty: Bool {
    imageSize.width <= 0 || imageSize.height <= 0 || viewSize.width <= 0 || viewSize.height <= 0
  }

  /// The whole image, as large as the view allows.
  public var fitScale: CGFloat {
    isEmpty ? 1 : min(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
  }

  /// The image's rectangle in the view.
  public var imageRect: CGRect {
    CGRect(x: origin.x, y: origin.y, width: imageSize.width * scale, height: imageSize.height * scale)
  }

  public func viewPoint(fromImage point: CGPoint) -> CGPoint {
    CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
  }

  public func imagePoint(fromView point: CGPoint) -> CGPoint {
    CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
  }

  public mutating func fit() {
    isFit = true
    scale = fitScale
    origin = .zero
    clamp()
  }

  /// Zooms to `newScale` points per pixel, keeping the image pixel under `anchor` (the view's centre when
  /// nil) where it is, as far as the clamping allows. `actualSize` is the scale of 100%, which zooming
  /// out can always reach.
  public mutating func zoom(to newScale: CGFloat, anchor: CGPoint? = nil, actualSize: CGFloat = 1) {
    guard !isEmpty, newScale.isFinite else { return }
    let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
    let pinned = imagePoint(fromView: anchor)
    scale = min(max(newScale, min(fitScale, actualSize)), max(fitScale, Self.maxScale))
    isFit = false
    origin = CGPoint(x: anchor.x - pinned.x * scale, y: anchor.y - pinned.y * scale)
    clamp()
  }

  public mutating func zoom(by factor: CGFloat, anchor: CGPoint? = nil, actualSize: CGFloat = 1) {
    zoom(to: scale * factor, anchor: anchor, actualSize: actualSize)
  }

  /// Moves the image by this many view points.
  public mutating func pan(by delta: CGSize) {
    origin.x += delta.width
    origin.y += delta.height
    clamp()
  }

  /// A fitted image stays fitted; a zoomed one keeps its scale and the pixel at the view's centre.
  public mutating func resize(viewSize size: CGSize) {
    guard size != viewSize else { return }
    let centre = imagePoint(fromView: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
    let wasEmpty = isEmpty
    viewSize = size
    if isFit || wasEmpty {
      fit()
    } else {
      origin = CGPoint(x: size.width / 2 - centre.x * scale, y: size.height / 2 - centre.y * scale)
      clamp()
    }
  }

  /// Another image: zoom and position stay for one of the same size, else it is fitted.
  public mutating func show(imageSize size: CGSize) {
    guard size != imageSize else { return }
    imageSize = size
    fit()
  }

  private mutating func clamp() {
    func clamped(_ origin: CGFloat, image: CGFloat, view: CGFloat) -> CGFloat {
      image <= view ? (view - image) / 2 : min(0, max(view - image, origin))
    }
    origin.x = clamped(origin.x, image: imageSize.width * scale, view: viewSize.width)
    origin.y = clamped(origin.y, image: imageSize.height * scale, view: viewSize.height)
  }
}
