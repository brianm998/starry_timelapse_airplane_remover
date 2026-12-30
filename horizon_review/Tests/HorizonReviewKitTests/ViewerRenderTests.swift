// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

/// The canvas drawn into a bitmap, and the whole viewer in a window that is never ordered in.
@MainActor
final class ViewerRenderTests: XCTestCase {
  private let red = ViewerColor(red: 1, green: 0, blue: 0)
  private let green = ViewerColor(red: 0, green: 1, blue: 0)

  /// An 8×8 black frame whose top half is sky, at 10 points per pixel.
  private func render(_ mode: OverlayMode, band: Bool = false, first: Bool = false) throws -> (Int, Int) -> [Int] {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var black = [UInt8](repeating: 0, count: 8 * 8 * 4)
    for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
    let picture = try XCTUnwrap(makeImage(rgba: black, width: 8, height: 8, alpha: .noneSkipLast, colorSpace: space))
    func layer(_ sky: (Int, Int) -> Bool) throws -> MaskLayer {
      let pixels: [UInt8] = (0..<64).map { sky($0 % 8, $0 / 8) ? 1 : 0 }
      return try XCTUnwrap(MaskLayer(MaskImage(width: 8, height: 8, pixels: pixels)))
    }
    let scene = CanvasScene(picture: picture,
                            transform: ViewportTransform(imageSize: CGSize(width: 8, height: 8),
                                                         viewSize: CGSize(width: 80, height: 80)),
                            mode: mode, color: red, opacity: 1,
                            mask: try layer { _, y in y < 4 },
                            firstMask: first ? try layer { _, y in y < 6 } : nil, firstMaskColor: green,
                            band: band ? try layer { x, y in y == 7 && x < 2 } : nil, bandColor: green)

    let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 320,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 80)
    context.scaleBy(x: 1, y: -1)
    scene.draw(in: context)
    let image = try XCTUnwrap(context.makeImage())
    let data = try XCTUnwrap(image.dataProvider?.data) as Data
    // rows from the top
    return { x, y in (0..<3).map { Int(data[(y * image.bytesPerRow) + x * 4 + $0]) } }
  }

  private let black = [0, 0, 0]
  private let solidRed = [255, 0, 0]

  func testOff() throws {
    let pixel = try render(.off)
    for y in [5, 39, 40, 75] { XCTAssertEqual(pixel(40, y), black) }
  }

  func testTintColoursTheSkyOnly() throws {
    let pixel = try render(.tint)
    XCTAssertEqual(pixel(40, 5), solidRed)
    XCTAssertEqual(pixel(40, 38), solidRed)
    XCTAssertEqual(pixel(40, 42), black)
    XCTAssertEqual(pixel(40, 75), black)
  }

  func testOutlineIsAThinLineOnTheHorizon() throws {
    let pixel = try render(.outline)
    XCTAssertEqual(pixel(40, 39)[0], 255, accuracy: 70)
    XCTAssertEqual(pixel(40, 40)[0], 255, accuracy: 70)
    // constant on screen: nothing three points away, though an image pixel is ten
    for y in [5, 36, 43, 75] { XCTAssertEqual(pixel(40, y), black, "row \(y)") }
  }

  func testFirstMaskAndBandHaveTheirOwnColour() throws {
    let pixel = try render(.off, band: true, first: true)
    XCTAssertGreaterThan(pixel(40, 60)[1], 180, "the first mask's edge, at three quarters down")
    XCTAssertGreaterThan(pixel(5, 75)[1], 60, "the band, at the bottom left")
    XCTAssertEqual(pixel(40, 75), black)
  }

  private func host(_ view: some View, name: String, until ready: () -> Bool) async throws -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view.frame(width: 800, height: 600).environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    for _ in 0..<200 where !ready() {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(ready(), "\(name) never became ready")
    try await Task.sleep(for: .milliseconds(200))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
    return bitmap
  }

  func testViewerShowsAFrameFromDisk() async throws {
    let root = try ImageFixtures.folder(self)
    let frame = try ImageFixtures.image(width: 300, height: 200, bits: 16, channels: 3) { _, y in
      [20000, 30000, y < 100 ? 60000 : 10000]
    }
    let mask = try ImageFixtures.image(width: 300, height: 200, bits: 8, channels: 1) { _, y in [y < 100 ? 255 : 0] }
    try ImageFixtures.write(frame, to: root.appending(path: "frames/a.tif"), type: .tiff)
    try ImageFixtures.write(mask, to: root.appending(path: "masks/a.tif"), type: .tiff)
    let items = [ViewerItem(id: "a", name: "a.tif", frame: FolderFile(folder: root, path: "frames/a.tif"),
                            mask: FolderFile(folder: root, path: "masks/a.tif"))]
    let loader = FrameImageLoader(thumbnailFolder: root.appending(path: "thumbnails"))
    let model = ViewerModel(source: loader)
    var selection: String?
    let view = HorizonViewer(items: items, selection: Binding(get: { selection }, set: { selection = $0 }),
                             source: loader, model: model)
    _ = try await host(view, name: "viewer") {
      model.picture != nil && model.canvasScene.mask != nil && model.transform.viewSize.width > 0
    }
    XCTAssertEqual(selection, "a")
    XCTAssertTrue(model.transform.isFit)
    await model.idle()
  }

  func testViewerSaysWhyAFrameIsNotShown() async throws {
    let root = try ImageFixtures.folder(self)
    try Data("not an image".utf8).write(to: root.appending(path: "bad.tif"))
    let loader = FrameImageLoader(thumbnailFolder: root.appending(path: "thumbnails"))
    let model = ViewerModel(source: loader)
    let items = [ViewerItem(id: "bad", name: "bad.tif", frame: FolderFile(folder: root, path: "bad.tif"), mask: nil)]
    let view = HorizonViewer(items: items, selection: .constant("bad"), source: loader, model: model)
    _ = try await host(view, name: "viewer-bad") { model.failure != nil }
    XCTAssertEqual(model.failure, "bad.tif is not an image that can be decoded.")
  }
}
