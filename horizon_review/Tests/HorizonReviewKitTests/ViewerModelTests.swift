// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Synchronization
import XCTest
@testable import HorizonReviewKit

/// Frames named by `FolderFile.path`: `<name>-<width>x<height>`, the preview a tenth of it. A held file's
/// preview arrives only on `release`, cancelled or not.
final class FakeSource: ViewerImageSource {
  private struct State {
    var held: Set<String> = []
    var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    var failingFulls: Set<String> = []
    var fulls: [String] = []
    var previews: [String] = []
  }

  private let state = Mutex(State())

  var fulls: [String] { state.withLock { $0.fulls } }
  var previews: [String] { state.withLock { $0.previews } }

  func hold(_ path: String) { state.withLock { _ = $0.held.insert(path) } }

  func failFull(_ path: String, _ fails: Bool = true) {
    state.withLock {
      if fails { $0.failingFulls.insert(path) } else { $0.failingFulls.remove(path) }
    }
  }

  func isWaiting(_ path: String) -> Bool { state.withLock { $0.waiting[path] != nil } }

  func release(_ path: String) {
    let waiting = state.withLock {
      $0.held.remove(path)
      return $0.waiting.removeValue(forKey: path) ?? []
    }
    waiting.forEach { $0.resume() }
  }

  private func size(_ path: String) throws -> PixelSize {
    let parts = path.split(separator: "-").last?.split(separator: "x").compactMap { Int($0) } ?? []
    guard parts.count == 2 else { throw FrameImageError.missing(path) }
    return PixelSize(width: parts[0], height: parts[1])
  }

  private func image(width: Int, height: Int) throws -> CGImage {
    try XCTUnwrap(makeImage(rgba: [UInt8](repeating: 60, count: width * height * 4), width: width,
                            height: height, alpha: .noneSkipLast,
                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
  }

  func frameSize(_ file: FolderFile) async throws -> PixelSize { try size(file.path) }

  func framePreview(_ file: FolderFile) async throws -> CGImage {
    let size = try size(file.path)
    state.withLock { $0.previews.append(file.path) }
    await withCheckedContinuation { continuation in
      let held = state.withLock {
        guard $0.held.contains(file.path) else { return false }
        $0.waiting[file.path, default: []].append(continuation)
        return true
      }
      if !held { continuation.resume() }
    }
    return try image(width: size.width / 10, height: size.height / 10)
  }

  func frameFull(_ file: FolderFile) async throws -> CGImage {
    let size = try size(file.path)
    let fails = state.withLock {
      $0.fulls.append(file.path)
      return $0.failingFulls.contains(file.path)
    }
    if fails { throw FrameImageError.missing(file.path) }
    return try image(width: size.width, height: size.height)
  }

  func frameThumbnail(_ file: FolderFile) async throws -> CGImage { try image(width: 4, height: 4) }

  func frameMask(_ file: FolderFile) async throws -> MaskImage {
    let size = try size(file.path)
    return MaskImage(width: size.width, height: size.height,
                     pixels: (0..<(size.width * size.height)).map { $0 < size.width ? 1 : 0 })
  }
}

@MainActor
final class ViewerModelTests: XCTestCase {
  private let folder = URL(filePath: "/nowhere")

  private func item(_ path: String, mask: String? = nil, first: String? = nil, band: String? = nil) -> ViewerItem {
    func file(_ path: String) -> FolderFile { FolderFile(folder: folder, path: path) }
    return ViewerItem(id: path, name: path, frame: file(path), mask: file(mask ?? path),
                      firstMask: first.map(file), band: band.map(file))
  }

  private func model(_ items: [ViewerItem], _ source: FakeSource = FakeSource()) async -> ViewerModel {
    let model = ViewerModel(source: source)
    model.resize(viewSize: CGSize(width: 200, height: 100), displayScale: 1)
    model.show(items, selection: nil)
    await model.idle()
    return model
  }

  func testFirstMaskAndBandControlsOnlyWhenTheItemHasThem() async {
    let both = item("a-400x200", first: "a1-400x200", band: "a2-400x200")
    let model = await model([both, item("b-400x200"), item("c-400x200", band: "c2-400x200")])
    XCTAssertEqual(model.extraOverlays, [.firstMask, .band])
    XCTAssertNotNil(model.canvasScene.firstMask)
    XCTAssertNotNil(model.canvasScene.band)
    model.showsBand = false
    XCTAssertNil(model.canvasScene.band)
    model.step(1)
    await model.idle()
    XCTAssertEqual(model.extraOverlays, [])
    XCTAssertNil(model.canvasScene.firstMask)
    model.step(1)
    await model.idle()
    XCTAssertEqual(model.extraOverlays, [.band])
  }

  func testSteppingKeepsZoomForEqualSizesAndRefitsForOthers() async {
    let model = await model([item("a-400x200"), item("b-400x200"), item("c-300x200")])
    XCTAssertTrue(model.transform.isFit)
    model.zoom(by: 4, anchor: CGPoint(x: 20, y: 20))
    let zoomed = model.transform
    model.step(1)
    XCTAssertTrue(model.isLoading)
    await model.idle()
    XCTAssertEqual(model.selectedID, "b-400x200")
    XCTAssertEqual(model.transform, zoomed)
    model.step(1)
    await model.idle()
    XCTAssertTrue(model.transform.isFit)
    XCTAssertEqual(model.transform.scale, 0.5)
    model.step(1)
    XCTAssertEqual(model.selectedID, "c-300x200", "stops at the end")
  }

  func testLateImageOfAFrameAlreadyLeftIsDropped() async throws {
    let source = FakeSource()
    source.hold("slow-800x400")
    let model = ViewerModel(source: source)
    model.resize(viewSize: CGSize(width: 200, height: 100), displayScale: 1)
    model.show([item("slow-800x400"), item("mid-500x100"), item("far-400x200")], selection: nil)
    while !source.isWaiting("slow-800x400") { await Task.yield() }
    model.select("far-400x200")
    while model.picture == nil { await Task.yield() }
    source.release("slow-800x400")
    await model.idle()
    XCTAssertEqual(model.frameSize, PixelSize(width: 400, height: 200))
    XCTAssertEqual(model.picture?.width, 400, "its own full image")
    XCTAssertEqual(model.transform.imageSize, CGSize(width: 400, height: 200))
  }

  func testFullImageReplacesThePreviewOnlyPastItsPixels() async {
    let source = FakeSource()
    let model = await model([item("a-400x200")], source)
    // fit is 0.5 points per pixel, the preview has 0.1 pixels per pixel
    XCTAssertEqual(source.fulls, ["a-400x200"])
    XCTAssertEqual(model.picture?.width, 400)

    let small = FakeSource()
    let tiny = ViewerModel(source: small)
    tiny.resize(viewSize: CGSize(width: 40, height: 20), displayScale: 1)
    tiny.show([item("a-400x200")], selection: nil)
    await tiny.idle()
    XCTAssertEqual(small.fulls, [])
    let before = tiny.transform
    tiny.zoom(by: 2, anchor: nil)
    let zoomed = tiny.transform
    XCTAssertNotEqual(before, zoomed)
    await tiny.idle()
    XCTAssertEqual(tiny.picture?.width, 400)
    XCTAssertEqual(tiny.transform, zoomed, "the picture does not move")
  }

  func testFailedFullImageKeepsThePreviewAndSaysSo() async {
    let source = FakeSource()
    source.failFull("a-400x200")
    let model = await model([item("a-400x200"), item("b-400x200")], source)
    XCTAssertEqual(model.picture?.width, 40, "the preview stays")
    XCTAssertNil(model.failure)
    XCTAssertEqual(model.warnings,
                   ["This is only the preview, the full image did not load: a-400x200 is missing."])
    model.zoom(by: 2, anchor: nil)
    await model.idle()
    XCTAssertEqual(source.fulls, ["a-400x200"], "not on every zoom event")

    // zooming out and back in tries again
    source.failFull("a-400x200", false)
    model.resize(viewSize: CGSize(width: 20, height: 10), displayScale: 1)
    model.fit()
    model.showActualSize()
    await model.idle()
    XCTAssertEqual(model.picture?.width, 400)
    XCTAssertEqual(model.warnings, [])

    source.failFull("b-400x200")
    model.showActualSize()
    model.step(1)
    await model.idle()
    XCTAssertEqual(model.warnings.count, 1)
    model.step(-1)
    XCTAssertEqual(model.warnings, [], "the warning belongs to the frame left")
    await model.idle()
  }

  func testNeighboursAreLoadedAhead() async {
    let source = FakeSource()
    _ = await model([item("a-400x200"), item("b-400x200"), item("c-400x200")], source)
    XCTAssertEqual(Set(source.previews), ["a-400x200", "b-400x200"])
  }

  func testMissingFileAndMaskOfAnotherSize() async {
    let model = await model([item("gone"), item("a-400x200", mask: "m-200x100")])
    XCTAssertEqual(model.failure, "gone is missing.")
    XCTAssertFalse(model.isLoading)
    XCTAssertEqual(model.warnings, ["gone is missing."])
    model.step(1)
    await model.idle()
    XCTAssertNil(model.failure)
    XCTAssertEqual(model.warnings, ["The mask is 200×100 but the frame is 400×200."])
  }

  func testLevelsBrightenAndTurnOff() async throws {
    let model = await model([item("a-400x200")])
    let plain = try ImageFixtures.rgb(XCTUnwrap(model.picture), x: 1, y: 1)
    model.exposure = 1
    await model.idle()
    let bright = try ImageFixtures.rgb(XCTUnwrap(model.picture), x: 1, y: 1)
    XCTAssertGreaterThan(bright[0], plain[0] * 3 / 2)
    model.exposure = 0
    XCTAssertEqual(try ImageFixtures.rgb(XCTUnwrap(model.picture), x: 1, y: 1), plain)
  }

  func testKeys() async {
    let model = await model([item("a-400x200"), item("b-400x200")])
    let canvas = ViewerCanvasView(frame: .zero)
    canvas.model = model
    let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
    XCTAssertTrue(canvas.handle(key: right, modifiers: [.function, .numericPad]))
    XCTAssertEqual(model.selectedID, "b-400x200")
    XCTAssertTrue(canvas.handle(key: "o", modifiers: []))
    XCTAssertEqual(model.overlay, .tint)
    XCTAssertTrue(canvas.handle(key: "1", modifiers: []))
    XCTAssertEqual(model.transform.scale, 1)
    XCTAssertTrue(canvas.handle(key: "0", modifiers: []))
    XCTAssertTrue(model.transform.isFit)
    XCTAssertFalse(canvas.handle(key: "o", modifiers: .command))
    await model.idle()
  }
}
