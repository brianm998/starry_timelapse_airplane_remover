// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// A drag of one of the tools, from press to release.
struct EditGesture {
  let edit: MaskEdit
  let tool: MaskTool
  /// The last point of a brush.
  var last: CGPoint
  /// The line as drawn so far.
  var line: [CGPoint]
}

/// The mask editor's part of the viewer. Points come in as view points and are kept in image pixels; each call
/// returns the image rectangle that needs drawing again.
extension ViewerModel {
  public static let brushSizes: ClosedRange<CGFloat> = 2...400

  /// The edit of the selected frame's mask, when it has one that fits the frame.
  var currentEdit: MaskEdit? {
    guard let editContext, let file = selectedItem?.mask?.path, let frameSize,
          let edit = editContext.store.edit(editContext.submission, file),
          edit.model.width == frameSize.width, edit.model.height == frameSize.height
    else { return nil }
    return edit
  }

  /// Why "Edit mask" is disabled; nil when it is not.
  var editBlocked: String? {
    guard let editContext else { return "Editing is off" }
    if let refusal = editContext.refusal { return refusal }
    if selectedItem?.mask == nil { return "This frame has no mask" }
    return maskImage == nil || frameSize == nil ? "The mask is not loaded yet" : nil
  }

  /// Whether this viewer offers editing at all.
  var canOfferEditing: Bool { editContext != nil }

  /// Whether a save has the submission locked.
  private var isLocked: Bool {
    editContext.map { $0.store.isSaving($0.submission) } ?? false
  }

  func setEditContext(_ context: MaskEditContext?) {
    editContext = context
    if context == nil || context?.refusal != nil { endEditing() }
  }

  func beginEditing() {
    guard canOfferEditing, editBlocked == nil else { return }
    isEditing = true
    attachEdit()
  }

  func endEditing() {
    finishGesture()
    guard isEditing else { return }
    isEditing = false
    editContext?.store.releaseUntouched()
  }

  /// Gets the selected frame its edit, once its mask and size are known.
  func attachEdit() {
    guard isEditing, let editContext, let file = selectedItem?.mask?.path, let mask = maskImage, let size = frameSize
    else { return }
    let edit = editContext.store.open(editContext.submission, file, refusal: editContext.refusal) {
      mask.fitted(toWidth: size.width, height: size.height)
    }
    editContext.store.releaseUntouched(except: edit)
  }

  public func changeBrushSize(by steps: Int) {
    var size = brushSize * pow(1.25, CGFloat(steps))
    // always by at least one point
    if abs(size - brushSize) < 1 { size = brushSize + CGFloat(steps) }
    brushSize = min(max(size.rounded(), Self.brushSizes.lowerBound), Self.brushSizes.upperBound)
  }

  /// The brush that paints: Option swaps sky and ground while held.
  func effectiveTool(option: Bool) -> MaskTool {
    switch tool {
    case .sky: option ? .ground : .sky
    case .ground: option ? .sky : .ground
    case .line: .line
    }
  }

  /// The line being drawn, in image pixels.
  var linePoints: [CGPoint] { gesture?.line ?? [] }

  @discardableResult
  func pointerDown(at point: CGPoint, option: Bool) -> PixelRect? {
    finishGesture()
    guard isEditing, !isLocked, editContext?.refusal == nil, let edit = currentEdit else { return nil }
    let start = transform.imagePoint(fromView: point)
    gesture = EditGesture(edit: edit, tool: tool, last: start, line: tool == .line ? [start] : [])
    edit.model.beginStroke()
    return paint(to: start, option: option)
  }

  @discardableResult
  func pointerDragged(to point: CGPoint, option: Bool) -> PixelRect? {
    guard gesture != nil else { return nil }
    return paint(to: transform.imagePoint(fromView: point), option: option)
  }

  @discardableResult
  func pointerUp() -> PixelRect? {
    guard let gesture else { return nil }
    let model = gesture.edit.model
    let changed: PixelRect?
    if gesture.tool == .line {
      changed = model.drawLine(gesture.line)
      if let changed { gesture.edit.layer.invalidate(changed) }
    } else {
      changed = nil
      model.endStroke()
    }
    self.gesture = nil
    editContext?.store.changed()
    return changed
  }

  /// A gesture cut short by another frame or by leaving: a brush keeps what it painted, a line is dropped.
  func finishGesture() {
    guard let gesture else { return }
    self.gesture = nil
    if gesture.edit.model.endStroke() { editContext?.store.changed() }
  }

  private func paint(to point: CGPoint, option: Bool) -> PixelRect? {
    guard var gesture else { return nil }
    defer { self.gesture = gesture }
    if gesture.tool == .line {
      gesture.line.append(point)
      return nil
    }
    let changed = gesture.edit.model.paint(from: gesture.last, to: point,
                                           radius: brushSize / 2 / transform.scale,
                                           sky: effectiveTool(option: option) == .sky)
    gesture.last = point
    if let changed { gesture.edit.layer.invalidate(changed) }
    return changed
  }

  func undo() { history { $0.undo() } }
  func redo() { history { $0.redo() } }
  func revert() { history { $0.revert() } }

  private func history(_ change: (MaskEditModel) -> PixelRect?) {
    guard isEditing, !isLocked, gesture == nil, editContext?.refusal == nil, let edit = currentEdit,
          let changed = change(edit.model)
    else { return }
    edit.layer.invalidate(changed)
    editContext?.store.changed()
  }
}
