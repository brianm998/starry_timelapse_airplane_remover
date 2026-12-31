// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import HorizonReviewKit

@MainActor
private final class Answers {
  var asked: [String] = []
  var close = false
}

/// What editing does to the rest of the app: the viewer's gestures, Approve, the queue, closing, and the drawing.
@MainActor
final class MaskEditStateTests: XCTestCase {
  private let folder = URL(filePath: "/nowhere")
  private let store = MaskEditStore(enabled: true)

  private func item(_ path: String, mask: Bool = true) -> ViewerItem {
    ViewerItem(id: path, name: path, frame: FolderFile(folder: folder, path: path),
               mask: mask ? FolderFile(folder: folder, path: path) : nil)
  }

  /// A 100×80 view of 400×320 frames, a quarter point per pixel. `FakeSource` masks have one row of sky.
  private func model(_ submission: String = "a", items: [ViewerItem]? = nil,
                     refusal: String? = nil) async -> ViewerModel
  {
    let model = ViewerModel(source: FakeSource())
    model.setEditContext(MaskEditContext(store: store, submission: submission, refusal: refusal))
    model.resize(viewSize: CGSize(width: 100, height: 80), displayScale: 1)
    model.show(items ?? [item("f-400x320"), item("g-400x320")], selection: nil)
    await model.idle()
    return model
  }

  private func drag(_ model: ViewerModel, from: CGPoint, to: CGPoint, option: Bool = false) {
    model.pointerDown(at: from, option: option)
    model.pointerDragged(to: to, option: option)
    model.pointerUp()
  }

  private func pixel(_ model: ViewerModel, _ x: Int, _ y: Int) -> UInt8? {
    model.currentEdit.map { $0.model.pixels[y * $0.model.width + x] }
  }

  func testTheBrushIsSizedInViewPointsAndOptionSwaps() async {
    let model = await model()
    model.beginEditing()
    XCTAssertTrue(model.isEditing)
    model.tool = .sky
    model.brushSize = 10
    // 10 points at a quarter point a pixel is a radius of 20 pixels
    drag(model, from: CGPoint(x: 25, y: 40), to: CGPoint(x: 75, y: 40))
    XCTAssertEqual(pixel(model, 200, 141), 1)
    XCTAssertEqual(pixel(model, 200, 139), 0)
    drag(model, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 50, y: 40), option: true)
    XCTAssertEqual(pixel(model, 200, 160), 0, "Option paints ground with the sky brush")
    XCTAssertEqual(pixel(model, 300, 160), 1)
    model.changeBrushSize(by: 1)
    XCTAssertEqual(model.brushSize, 13)
    model.changeBrushSize(by: -100)
    XCTAssertEqual(model.brushSize, ViewerModel.brushSizes.lowerBound)
  }

  func testTheLineIsAppliedOnReleaseAndOneDragIsOneStep() async {
    let model = await model()
    model.beginEditing()
    model.tool = .line
    model.pointerDown(at: CGPoint(x: 0, y: 40), option: false)
    model.pointerDragged(to: CGPoint(x: 100, y: 40), option: false)
    XCTAssertEqual(pixel(model, 200, 100), 0, "nothing until the release")
    XCTAssertEqual(model.linePoints.count, 3)
    model.pointerUp()
    XCTAssertEqual(pixel(model, 200, 100), 1)
    XCTAssertTrue(model.linePoints.isEmpty)
    model.undo()
    XCTAssertEqual(pixel(model, 200, 100), 0)
    XCTAssertFalse(model.currentEdit!.model.canUndo)
    model.redo()
    model.revert()
    XCTAssertEqual(pixel(model, 200, 100), 0)
    model.undo()
    XCTAssertEqual(pixel(model, 200, 100), 1, "reverting can be undone")
  }

  func testPendingEditsBlockApproveUntilReverted() async throws {
    let runner = FakeRunner()
    runner.answer(answered(true, "done").output)
    let (app, submissions) = makeStore(FakeRunner())
    let context = DecisionContext(model: app, store: submissions, queue: makeQueue(runner), edits: store)
    let submission = try decidable(self, "a", precision: "exact")
    let form = DecisionForm(submission)
    let model = await model()
    model.beginEditing()
    XCTAssertNil(context.approveBlocked(submission, form), "opening is not editing")
    XCTAssertNil(store.unsavedQuestion)

    model.brushSize = 10
    model.tool = .sky
    drag(model, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 60, y: 40))
    XCTAssertEqual(context.approveBlocked(submission, form), "Save or discard the mask edits first")
    XCTAssertTrue(store.isEdited("a", "f-400x320"))
    XCTAssertEqual(store.unsavedQuestion, "1 frame has unsaved mask edits.")
    context.approve(submission, form)
    XCTAssertTrue(context.queue.entries.isEmpty)

    // kept while another frame is looked at, and by another viewer of the same submission
    model.endEditing()
    model.step(1)
    await model.idle()
    XCTAssertFalse(store.isEdited("a", "g-400x320"))
    model.step(-1)
    await model.idle()
    XCTAssertEqual(pixel(model, 200, 160), 1)
    XCTAssertNotNil(model.canvasScene.edit, "shown outside the edit mode too")
    let again = await self.model()
    XCTAssertEqual(pixel(again, 200, 160), 1)

    model.beginEditing()
    model.revert()
    XCTAssertNil(context.approveBlocked(submission, form))
    XCTAssertNil(store.unsavedQuestion)
    context.approve(submission, form)
    try await eventually { runner.inputs.count == 1 }
  }

  func testEditingIsRefusedForAQueuedSubmission() async throws {
    let runner = FakeRunner()
    runner.hold()
    let queue = makeQueue(runner)
    let submission = try decidable(self, "a")
    XCTAssertNil(MaskEditStore.refusal("a", queue: queue))
    let model = await model()
    model.beginEditing()
    XCTAssertTrue(model.isEditing)

    queue.add(.deny, submission, precision: nil, tags: [])
    let refusal = MaskEditStore.refusal("a", queue: queue)
    XCTAssertEqual(refusal, "This submission has a decision queued")
    model.setEditContext(MaskEditContext(store: store, submission: "a", refusal: refusal))
    XCTAssertFalse(model.isEditing)
    XCTAssertEqual(model.editBlocked, refusal)
    model.beginEditing()
    XCTAssertFalse(model.isEditing)
    drag(model, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 60, y: 40))
    XCTAssertFalse(store.hasUnsaved("a"))
    XCTAssertNil(store.open("a", "f-400x320", refusal: refusal) { MaskImage(width: 1, height: 1, pixels: [0]) })
    queue.remove("a")
    runner.release()
  }

  func testNoEditingWithoutAContextAMaskOrTheSwitch() async {
    let corpus = ViewerModel(source: FakeSource())
    corpus.show([item("f-400x320")], selection: nil)
    await corpus.idle()
    XCTAssertFalse(corpus.canOfferEditing)
    corpus.beginEditing()
    XCTAssertFalse(corpus.isEditing)

    let bare = await model(items: [item("f-400x320", mask: false)])
    XCTAssertEqual(bare.editBlocked, "This frame has no mask")
    bare.beginEditing()
    XCTAssertFalse(bare.isEditing)

    XCTAssertFalse(MaskEditStore.isEnabled, "off until edits can be saved")
    XCTAssertFalse(MaskEditStore().enabled)
    XCTAssertNil(MaskEditStore().open("a", "f", refusal: nil) { MaskImage(width: 1, height: 1, pixels: [0]) })
  }

  func testSteppingDuringAStrokeKeepsItAndADecisionThatSucceedsDiscards() async {
    let model = await model()
    model.beginEditing()
    model.tool = .sky
    model.pointerDown(at: CGPoint(x: 50, y: 40), option: false)
    model.step(1)
    await model.idle()
    model.pointerDragged(to: CGPoint(x: 80, y: 40), option: false)
    XCTAssertEqual(pixel(model, 320, 160), 0, "the drag does not carry on into the next frame")
    XCTAssertTrue(store.isEdited("a", "f-400x320"))
    XCTAssertFalse(store.isEdited("a", "g-400x320"))
    store.discard(submission: "a")
    XCTAssertFalse(store.hasUnsaved("a"))
  }

  func testTheCanvasPaintsAndSpaceDragPans() async {
    let model = await model()
    let canvas = ViewerCanvasView(frame: NSRect(x: 0, y: 0, width: 100, height: 80))
    canvas.model = model
    model.beginEditing()
    model.tool = .sky
    canvas.press(at: CGPoint(x: 50, y: 40), option: false)
    canvas.release()
    XCTAssertEqual(pixel(model, 200, 160), 1)

    model.zoom(by: 4, anchor: nil)
    let origin = model.transform.origin
    let painted = model.currentEdit!.model.pixels
    XCTAssertTrue(canvas.handle(key: " ", modifiers: []))
    canvas.press(at: CGPoint(x: 10, y: 10), option: false)
    canvas.drag(to: CGPoint(x: 20, y: 10), by: CGSize(width: 10, height: 0), option: false)
    canvas.release()
    XCTAssertEqual(model.transform.origin.x, origin.x + 10)
    XCTAssertEqual(model.currentEdit!.model.pixels, painted, "panning paints nothing")
    let brush = model.brushSize
    XCTAssertTrue(canvas.handle(key: "]", modifiers: []))
    XCTAssertGreaterThan(model.brushSize, brush)
    XCTAssertTrue(canvas.handle(key: "[", modifiers: .option))
    XCTAssertEqual(model.brushSize, brush, accuracy: 1)
  }

  func testTheClosingWindowAsksOnlyWithUnsavedEdits() async {
    let model = await model()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80), styleMask: .titled,
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let guardView = CloseGuard.GuardView { [store] in store.unsavedQuestion }
    let owner = Answers()
    guardView.confirm = { owner.asked.append($0); return owner.close }
    window.contentView?.addSubview(guardView)
    let delegate = window.delegate
    XCTAssertEqual(delegate?.windowShouldClose?(window), true)
    XCTAssertEqual(owner.asked, [])
    model.beginEditing()
    model.tool = .sky
    drag(model, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 60, y: 40))
    XCTAssertEqual(delegate?.windowShouldClose?(window), false)
    owner.close = true
    XCTAssertEqual(delegate?.windowShouldClose?(window), true)
    XCTAssertEqual(owner.asked.count, 2)
    XCTAssertFalse(window.isVisible)
  }

  func testTheTiledEdgeIsTheWholeEdge() {
    var pixels = [UInt8](repeating: 0, count: 600 * 300)
    for y in 0..<300 {
      for x in 0..<600 where y < 100 + (x / 7) % 90 || (x > 500 && y > 280) { pixels[y * 600 + x] = 1 }
    }
    let mask = MaskImage(width: 600, height: 300, pixels: pixels)
    let layer = EditLayer(MaskEditModel(mask))
    func length(_ path: CGPath) -> CGFloat {
      var total: CGFloat = 0, from = CGPoint.zero
      path.applyWithBlock { element in
        let to = element.pointee.points[0]
        if element.pointee.type == .addLineToPoint { total += abs(to.x - from.x) + abs(to.y - from.y) }
        from = to
      }
      return total
    }
    let tiles = layer.model.tiles(in: PixelRect(x0: 0, y0: 0, x1: 600, y1: 300))
    XCTAssertEqual(tiles.count, 6)
    XCTAssertEqual(tiles.reduce(0) { $0 + length(layer.edge(tile: $1)) },
                   length(mask.edgePath(in: CGSize(width: 600, height: 300))))
  }

  /// The edited outline is where the mask now is, and the submitted edge stays, broken into dashes.
  func testTheEditedMaskDraws() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var black = [UInt8](repeating: 0, count: 80 * 80 * 4)
    for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
    let picture = try XCTUnwrap(makeImage(rgba: black, width: 80, height: 80, alpha: .noneSkipLast,
                                          colorSpace: space))
    let edit = MaskEdit(MaskImage(width: 80, height: 80, pixels: (0..<6400).map { $0 / 80 < 20 ? 1 : 0 }))
    func render(_ mode: OverlayMode) throws -> (Int, Int) -> [Int] {
      let scene = CanvasScene(picture: picture,
                              transform: ViewportTransform(imageSize: CGSize(width: 80, height: 80),
                                                           viewSize: CGSize(width: 80, height: 80)),
                              mode: mode, color: ViewerColor(red: 1, green: 0, blue: 0), opacity: 1,
                              firstMaskColor: ViewerColor(red: 0, green: 1, blue: 0),
                              bandColor: ViewerColor(red: 0, green: 1, blue: 0), edit: edit.layer)
      let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8,
                                            bytesPerRow: 320, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.translateBy(x: 0, y: 80)
      context.scaleBy(x: 1, y: -1)
      scene.draw(in: context)
      let image = try XCTUnwrap(context.makeImage())
      let data = try XCTUnwrap(image.dataProvider?.data) as Data
      return { x, y in (0..<3).map { Int(data[(y * image.bytesPerRow) + x * 4 + $0]) } }
    }
    _ = try render(.outline)
    let changed = try XCTUnwrap(edit.model.drawLine([CGPoint(x: 0, y: 60), CGPoint(x: 80, y: 60)]))
    edit.layer.invalidate(changed)

    let outline = try render(.outline)
    XCTAssertGreaterThan(outline(40, 60)[0], 150, "the new edge")
    let old = (8..<72).map { outline($0, 20)[1] + outline($0, 19)[1] }
    XCTAssertTrue(old.contains { $0 > 100 }, "the submitted edge is there")
    XCTAssertTrue(old.contains(0), "and it is dashed")
    XCTAssertEqual(outline(40, 40), [0, 0, 0])

    let tint = try render(.tint)
    XCTAssertEqual(tint(40, 40), [255, 0, 0])
    XCTAssertEqual(tint(40, 70), [0, 0, 0])
  }

  /// The whole viewer in the edit mode, in a window that is never ordered in.
  func testTheViewerRendersTheEditMode() async throws {
    let root = try ImageFixtures.folder(self)
    let frame = try ImageFixtures.image(width: 300, height: 200, bits: 8, channels: 3) { _, y in
      [60, 90, y < 100 ? 200 : 40]
    }
    let mask = try ImageFixtures.image(width: 300, height: 200, bits: 8, channels: 1) { _, y in [y < 100 ? 255 : 0] }
    try ImageFixtures.write(frame, to: root.appending(path: "a.tif"), type: .tiff)
    try ImageFixtures.write(mask, to: root.appending(path: "m.tif"), type: .tiff)
    let items = [ViewerItem(id: "a", name: "a.tif", frame: FolderFile(folder: root, path: "a.tif"),
                            mask: FolderFile(folder: root, path: "m.tif"))]
    let loader = FrameImageLoader(thumbnailFolder: root.appending(path: "thumbnails"))
    let model = ViewerModel(source: loader)
    let view = HorizonViewer(items: items, selection: .constant("a"), source: loader, model: model)
      .maskEditing(MaskEditContext(store: store, submission: "a"))
    let host = NSHostingView(rootView: view.frame(width: 900, height: 600).environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    for _ in 0..<300 where model.editBlocked != nil || model.transform.viewSize.width == 0 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    model.beginEditing()
    model.pointerDown(at: model.transform.viewPoint(fromImage: CGPoint(x: 60, y: 100)), option: false)
    model.pointerDragged(to: model.transform.viewPoint(fromImage: CGPoint(x: 240, y: 140)), option: false)
    model.pointerUp()
    XCTAssertTrue(store.isEdited("a", "a"))
    try await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    XCTAssertFalse(window.isVisible)
    if let folder = ProcessInfo.processInfo.environment["HORIZON_REVIEW_RENDERS"] {
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(filePath: folder).appending(path: "viewer-editing.png"))
    }
    await model.idle()
  }
}
