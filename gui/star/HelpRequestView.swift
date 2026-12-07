import AppKit
import SwiftUI
import StarCore

/// "Get help with a problem" (desktop `HelpDialog`).  Esc cancels; no button has Return, so a stray key never sends anything.
struct HelpRequestView: View {
    @Bindable var model: HelpRequestViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("help.title")).font(.headline)
            if case .sent(let number, let url) = model.phase {
                sent(number: number, url: url)
            } else {
                form
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func sent(number: Int, url: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("help.sent", number))
                .accessibilityIdentifier("helpdialog.sent")
            HStack {
                Button(localized("help.open_in_browser")) {
                    if let link = URL(string: url) { NSWorkspace.shared.open(link) }
                }
                .accessibilityIdentifier("helpdialog.open")
                Button(localized("help.copy_link")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                }
                .accessibilityIdentifier("helpdialog.copy")
                Spacer()
                Button(localized("ui.ok")) { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("helpdialog.done")
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("help.summary"))
            TextField("", text: Binding(get: { model.summary }, set: { model.setSummary($0) }))
                .textFieldStyle(.roundedBorder)
                .disabled(model.isSending)
                .accessibilityIdentifier("helpdialog.summary")
            Text("\(model.summary.count)/\(HelpRequestViewModel.maxSummary)")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("helpdialog.counter")
            Text(localized("help.what_happened"))
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(get: { model.description }, set: { model.setDescription($0) }))
                    .font(.body)
                    .disabled(model.isSending)
                    .accessibilityIdentifier("helpdialog.description")
                if model.description.isEmpty {
                    Text(localized("help.what_happened.placeholder"))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 140)
            .border(.gray.opacity(0.5))
            Toggle(localized("help.include_system"), isOn: $model.includeSystem)
                .toggleStyle(.checkbox)
                .disabled(model.isSending)
                .accessibilityIdentifier("helpdialog.include_system")
            if model.includeSystem {
                ScrollView {
                    Text(model.previewText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 140)
                .border(.gray.opacity(0.5))
                .accessibilityIdentifier("helpdialog.preview")
            }
            Text(localized("help.public_notice"))
                .font(.callout).foregroundStyle(.orange)
            if let key = model.errorKey {
                Text(localized(key))
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("helpdialog.error")
            }
            HStack {
                Spacer()
                if model.isSending {
                    ProgressView().controlSize(.small)
                        .accessibilityIdentifier("helpdialog.progress")
                }
                Button(localized("ui.cancel")) { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("helpdialog.cancel")
                Button(localized("help.send")) { Task { await model.send() } }
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("helpdialog.send")
            }
        }
    }
}
