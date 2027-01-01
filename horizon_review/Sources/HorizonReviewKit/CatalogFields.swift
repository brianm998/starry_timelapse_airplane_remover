// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A text field's text and the stored value it was taken from, so that a stored value that changes reaches an
/// untouched field and only what was typed is saved.
struct DraftField: Equatable {
  var text: String
  private var base: String

  init(_ value: String) {
    text = value
    base = value
  }

  mutating func follow(_ value: String) {
    if text == base { text = value }
    base = value
  }

  /// What was typed since the last call or `follow`; nil when nothing was.
  mutating func take() -> String? {
    guard text != base else { return nil }
    base = text
    return text
  }
}

/// The two things the owner may change of a submission or sample: camera and notes. Each is saved on Return and
/// when the field loses focus or goes away.
struct CatalogFields: View {
  let id: String
  let values: CatalogValues
  /// The cameras already in use, to suggest.
  let cameras: [String]
  let edits: CatalogEditor

  private enum Field { case camera, notes }

  @State private var camera: DraftField
  @State private var notes: DraftField
  @FocusState private var focus: Field?

  init(id: String, values: CatalogValues, cameras: [String], edits: CatalogEditor) {
    self.id = id
    self.values = values
    self.cameras = cameras
    self.edits = edits
    _camera = State(initialValue: DraftField(values.camera ?? ""))
    _notes = State(initialValue: DraftField(values.notes))
  }

  /// Those holding what has been typed; all of them when it is one of them or nothing.
  static func suggestions(_ cameras: [String], typed: String) -> [String] {
    let typed = typed.trimmingCharacters(in: .whitespaces)
    if typed.isEmpty || cameras.contains(typed) { return cameras }
    return cameras.filter { $0.localizedCaseInsensitiveContains(typed) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Camera").font(.caption).foregroundStyle(.secondary)
      TextField("Camera", text: $camera.text, prompt: Text(CorpusSample.unknown))
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
        .textInputSuggestions {
          ForEach(Self.suggestions(cameras, typed: camera.text), id: \.self) {
            Text(verbatim: $0).textInputCompletion($0)
          }
        }
        .focused($focus, equals: .camera)
        .onSubmit {
          // Return on a camera nobody has looked at yet says it is right.
          if !saveCamera(), values.isFromShootName { send(.confirmCamera) }
        }
      if values.isFromShootName {
        HStack {
          Text("from the shoot name").font(.caption).foregroundStyle(.secondary)
          Button("Confirm") { send(.confirmCamera) }.controlSize(.small)
        }
      }
      Text("Your notes").font(.caption).foregroundStyle(.secondary)
      TextField("Your notes", text: $notes.text, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
        .lineLimit(4...10)
        .focused($focus, equals: .notes)
        .onSubmit { saveNotes() }
      if edits.isSaving(id) {
        Text("Saving…").font(.caption).foregroundStyle(.secondary)
      }
      if let failure = edits.failure(id) {
        Label {
          Text(verbatim: failure).textSelection(.enabled)
        } icon: {
          Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(.red)
      }
    }
    .onChange(of: values.camera) { camera.follow(values.camera ?? "") }
    .onChange(of: values.notes) { notes.follow(values.notes) }
    // a save refused before the value it took back was ever drawn
    .onChange(of: edits.failure(id)) {
      camera.follow(values.camera ?? "")
      notes.follow(values.notes)
    }
    .onChange(of: focus) { old, _ in
      if old == .camera { saveCamera() }
      if old == .notes { saveNotes() }
    }
    .onDisappear {
      saveCamera()
      saveNotes()
    }
  }

  @discardableResult private func saveCamera() -> Bool {
    guard let text = camera.take() else { return false }
    let change = CatalogChange.typedCamera(text)
    guard values.applying(change) != values else {
      // only spaces or "Unknown" differed
      camera = DraftField(values.camera ?? "")
      return false
    }
    send(change)
    return true
  }

  private func saveNotes() {
    guard let text = notes.take() else { return }
    send(CatalogChange.typedNotes(text))
  }

  private func send(_ change: CatalogChange) {
    edits.commit(change, to: id, current: values)
  }
}
