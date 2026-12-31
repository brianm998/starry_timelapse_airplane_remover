// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// What the pointer does in the mask editor.
public enum MaskTool: String, CaseIterable, Identifiable, Sendable {
  case sky, ground, line

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .sky: "Sky brush"
    case .ground: "Ground brush"
    case .line: "Line"
    }
  }
}

/// One frame's mask being corrected, and what draws it.
final class MaskEdit {
  let model: MaskEditModel
  let layer: EditLayer

  init(_ mask: MaskImage) {
    model = MaskEditModel(mask)
    layer = EditLayer(model)
  }
}

/// The unsaved mask edits, per submission and mask file (frames that share a mask share its edit), kept while
/// the app runs.
@MainActor @Observable
public final class MaskEditStore {
  public nonisolated static let approveBlocked = "Save or discard the mask edits first"
  public nonisolated static let queuedRefusal = "This submission has a decision queued"
  public nonisolated static let savingRefusal = "Saving the mask…"

  private struct Key: Hashable {
    let submission: String
    let mask: String
  }

  /// The submissions a mask of which is being saved; editing them is locked.
  public private(set) var saving: Set<String> = []
  /// Goes up whenever a mask has changed: what it holds is read through this.
  public private(set) var revision = 0
  @ObservationIgnored private var edits: [Key: MaskEdit] = [:]

  public init() {}

  public func isSaving(_ submission: String) -> Bool {
    saving.contains(submission)
  }

  func setSaving(_ submission: String, _ on: Bool) {
    if on { saving.insert(submission) } else { saving.remove(submission) }
  }

  /// Why a submission's masks cannot be edited; nil when they can.
  public static func refusal(_ submission: String, queue: DecisionQueue) -> String? {
    queue.entry(submission) == nil ? nil : queuedRefusal
  }

  func edit(_ submission: String, _ file: String) -> MaskEdit? {
    _ = revision
    return edits[Key(submission: submission, mask: file)]
  }

  /// The mask file's edit, begun from `mask` if it has none. nil when editing is refused.
  func open(_ submission: String, _ file: String, refusal: String?, mask: () -> MaskImage) -> MaskEdit? {
    guard refusal == nil, !isSaving(submission) else { return nil }
    let key = Key(submission: submission, mask: file)
    if let edit = edits[key] { return edit }
    let edit = MaskEdit(mask())
    edits[key] = edit
    changed()
    return edit
  }

  func changed() {
    revision += 1
  }

  /// Lets go of the frames that were opened and not painted on: each holds two full masks.
  func releaseUntouched(except: MaskEdit? = nil) {
    let untouched = edits.filter { !$0.value.model.hasHistory && !$0.value.model.isStroking && $0.value !== except }
    guard !untouched.isEmpty else { return }
    for key in untouched.keys { edits[key] = nil }
    changed()
  }

  public func discard(submission: String) {
    let keys = edits.keys.filter { $0.submission == submission }
    guard !keys.isEmpty else { return }
    for key in keys { edits[key] = nil }
    changed()
  }

  public func discard(submission: String, mask: String) {
    guard edits.removeValue(forKey: Key(submission: submission, mask: mask)) != nil else { return }
    changed()
  }

  public func isEdited(_ submission: String, _ file: String) -> Bool {
    edit(submission, file)?.model.isModified ?? false
  }

  public func hasUnsaved(_ submission: String) -> Bool {
    _ = revision
    return edits.contains { $0.key.submission == submission && $0.value.model.isModified }
  }

  /// How many frames have unsaved edits.
  public var unsavedCount: Int {
    _ = revision
    return edits.values.count { $0.model.isModified }
  }

  /// What closing the window or quitting should ask; nil when nothing is unsaved.
  public var unsavedQuestion: String? {
    let count = unsavedCount
    guard count > 0 else { return nil }
    return count == 1 ? "1 frame has unsaved mask edits." : "\(count) frames have unsaved mask edits."
  }
}

/// What a viewer needs to edit the masks of what it shows.
@MainActor
struct MaskEditContext {
  let store: MaskEditStore
  let submission: String
  /// Why editing is off; nil when it is not.
  var refusal: String?
  /// Saving and restoring; without it there are no buttons for them.
  var save: MaskSaveContext?
}
