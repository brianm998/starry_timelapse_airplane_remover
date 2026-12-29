import SwiftUI
import StarCore
import logging

// Horizon submissions being packaged and uploaded in the background, and the indicator that shows them (desktop
// `ui/components/HorizonUploadIndicator.kt`).

/// The uploads of this run, as the indicator shows them.  They belong to the app, not to a sequence.
@MainActor @Observable
final class HorizonSubmissionUploads {
    enum State: Equatable {
        case preparing
        case uploading(percent: Int)
        case waiting
        case finishing
        case done(id: String)
        case failed(reason: String, retryable: Bool)

        var isTerminal: Bool {
            switch self {
            case .done, .failed: true
            default: false
            }
        }
    }

    struct Item: Identifiable, Equatable {
        let id: UUID
        var uploadID: String?
        var state: State
        /// How many horizons it sends.
        var horizonCount = 1
    }

    private(set) var items: [Item] = []
    /// How many submissions are being packaged, which reads the sequence's files.
    private(set) var packaging = 0
    /// Called when the last packaging ends.
    @ObservationIgnored var packagingEnded: () -> Void = {}
    @ObservationIgnored private var resumed = false

    /// nil for a cancelled upload, which is not shown.
    static func state(_ status: HorizonUploadStatus, uploadID: String) -> State? {
        switch status.state {
        case .queued, .uploading:
            let percent = status.bytesTotal > 0 ? Int(Int64(status.bytesSent) * 100 / Int64(status.bytesTotal)) : 0
            return .uploading(percent: min(100, max(0, percent)))
        case .waiting:    return .waiting
        case .completing: return .finishing
        case .complete:   return .done(id: status.submissionID.flatMap { $0.isEmpty ? nil : $0 } ?? uploadID)
        case .failed:     return .failed(reason: status.errorMessage ?? "", retryable: status.retryable)
        case .cancelling, .cancelled: return nil
        }
    }

    /// Package and upload in the background.  Returns at once.
    @discardableResult
    func submit(_ backend: any HorizonSubmissionBackend, _ options: HorizonSubmissionOptions,
                horizonCount: Int = 1) -> Task<Void, Never>
    {
        let key = UUID()
        items.append(Item(id: key, uploadID: nil, state: .preparing, horizonCount: horizonCount))
        packaging += 1
        return Task(priority: .utility) {
            let uploadID: String
            do {
                uploadID = try await backend.start(options)
            } catch {
                Log.w("could not package the horizon submission: \(error)")
                set(key, .failed(reason: "\(error)", retryable: false))
                packagingDone()
                return
            }
            packagingDone()
            if let index = items.firstIndex(where: { $0.id == key }) { items[index].uploadID = uploadID }
            await follow(key, uploadID, backend)
        }
    }

    /// Once per run: carry on what an earlier run left unfinished, and show it.
    func resume(_ queue: any HorizonUploadResuming) async {
        guard !resumed else { return }
        resumed = true
        for uploadID in await queue.resume() where !items.contains(where: { $0.uploadID == uploadID }) {
            let key = UUID()
            items.append(Item(id: key, uploadID: uploadID, state: .uploading(percent: 0)))
            Task { await follow(key, uploadID, queue) }
        }
    }

    /// Take a finished upload off the screen.
    func dismiss(_ id: UUID) {
        items.removeAll { $0.id == id && $0.state.isTerminal }
    }

    private func packagingDone() {
        packaging -= 1
        if packaging == 0 { packagingEnded() }
    }

    private func set(_ key: UUID, _ state: State, horizonCount: Int = 0) {
        guard let index = items.firstIndex(where: { $0.id == key }) else { return }
        items[index].state = state
        if horizonCount > 0 { items[index].horizonCount = horizonCount }
    }

    private func follow(_ key: UUID, _ uploadID: String, _ source: any HorizonUploadFollowing) async {
        if let updates = await source.updates(uploadID) {
            for await status in updates {
                guard let state = Self.state(status, uploadID: uploadID) else { break }
                set(key, state, horizonCount: status.horizonCount)
            }
        }
        // Ended with nothing to say: cancelled, or nothing in this run can move it.
        items.removeAll { $0.id == key && !$0.state.isTerminal }
    }
}

/// Progress and, when done, the submission id with a copy button: one card per upload, over the window's lower left.
struct HorizonUploadIndicatorView: View {
    let uploads: HorizonSubmissionUploads

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(uploads.items) { item in
                card(item)
            }
        }
        .padding(12)
    }

    static func text(_ state: HorizonSubmissionUploads.State, horizonCount: Int = 1) -> String {
        let many = horizonCount > 1
        return switch state {
        case .preparing:
            many ? localized("ui.horizon_submission.upload.preparing_many", horizonCount)
                 : localized("ui.horizon_submission.upload.preparing")
        case .uploading(let percent):
            many ? localized("ui.horizon_submission.upload.uploading_many", horizonCount, percent)
                 : localized("ui.horizon_submission.upload.uploading", percent)
        case .waiting:                localized("ui.horizon_submission.upload.waiting")
        case .finishing:              localized("ui.horizon_submission.upload.finishing")
        case .done(let id):
            many ? localized("ui.horizon_submission.upload.done_many", horizonCount, id)
                 : localized("ui.horizon_submission.upload.done", id)
        case .failed(let reason, _):  localized("ui.horizon_submission.upload.failed", reason)
        }
    }

    /// Writes the id through `write`; by default to the general pasteboard.
    static func copy(_ id: String, write: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }) {
        write(id)
    }

    private func card(_ item: HorizonSubmissionUploads.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if !item.state.isTerminal {
                ProgressView().controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.text(item.state, horizonCount: item.horizonCount))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("horizon_upload.status")
                if case .failed(_, true) = item.state {
                    Text(localized("ui.horizon_submission.upload.retry_later"))
                        .foregroundColor(.gray)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if item.state.isTerminal {
                    HStack(spacing: 8) {
                        if case .done(let id) = item.state {
                            Button(localized("ui.horizon_submission.upload.copy")) { Self.copy(id) }
                                .accessibilityIdentifier("horizon_upload.copy")
                        }
                        Button(localized("ui.dismiss")) { uploads.dismiss(item.id) }
                            .accessibilityIdentifier("horizon_upload.dismiss")
                    }
                }
            }
        }
        .font(.callout)
        .foregroundColor(.white)
        .padding(10)
        .frame(width: 340, alignment: .leading)
        .background(Color(red: 0.12, green: 0.12, blue: 0.12))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.4)))
        .showsSystemCursorOverHorizonPainter()
    }
}
