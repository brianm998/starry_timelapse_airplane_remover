// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// What the viewer's Save and Restore act on.
@MainActor
struct MaskSaveContext {
  let saver: MaskSaver
  let submission: Submission
}

/// Save and "Restore submitted mask" for the selected frame's mask, and why the last run failed.
struct MaskSaveBar: View {
  let model: ViewerModel
  let context: MaskEditContext
  @State private var restoring: String?

  var body: some View {
    if let save = context.save {
      let id = context.submission
      let mask = model.selectedItem?.mask?.path
      let saving = context.store.isSaving(id)
      let locked = context.refusal != nil
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Button("Save mask") {
            if let mask { save.saver.save(id, mask: mask) }
          }
          .keyboardShortcut("s", modifiers: .command)
          .disabled(locked || mask.map { context.store.isEdited(id, $0) } != true)
          if let mask, save.submission.isRevised(mask: mask) {
            Button("Restore submitted mask…") { restoring = mask }
              .disabled(locked)
          }
          if saving {
            ProgressView().controlSize(.small)
            Text(verbatim: MaskEditStore.savingRefusal).foregroundStyle(.secondary)
          }
          Spacer()
        }
        if let failure = save.saver.failures[id] {
          Text(verbatim: "\(failure.mask): \(failure.message)").foregroundStyle(.red).textSelection(.enabled)
          if !failure.output.isEmpty {
            ScrollView {
              Text(verbatim: failure.output)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 70)
          }
        }
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 8)
      .alert("Restore the submitted mask?",
             isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
             presenting: restoring)
      { mask in
        Button("Restore", role: .destructive) { save.saver.restore(id, mask: mask) }
        Button("Cancel", role: .cancel) {}
      } message: { mask in
        Text(verbatim: "\(mask) goes back to what was submitted. Saved and unsaved edits of it are lost.")
      }
    }
  }
}
