import SwiftUI
import AppKit
import StarCore
import logging

/// Downloads a video from a link: `(link, folder, progress) -> path of the finished file`.  `VideoDownload.download` in the app;
/// a stub in the tests, so no network is used.
typealias VideoDownloader = @Sendable (String, String, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> String

/// The state and the rules of the "Load Video from URL" sheet, apart from its drawing.
@MainActor @Observable
final class DownloadVideoModel: Identifiable {
    var url = ""
    var folder: String
    var received: Int64 = 0
    var total: Int64? = nil
    var isDownloading = false
    /// The localized refusal or failure of the last try, shown inline; the sheet stays open so the link can be fixed.
    var errorMessage: String? = nil

    private let downloader: VideoDownloader
    private let onFinished: (String) -> Void
    private(set) var task: Task<Void, Never>? = nil

    init(folder: String, downloader: @escaping VideoDownloader, onFinished: @escaping (String) -> Void) {
        self.folder = folder
        self.downloader = downloader
        self.onFinished = onFinished
    }

    /// Download needs something that looks like a link and a folder to put it in.
    var canDownload: Bool {
        !isDownloading && !folder.isEmpty
          && VideoDownloadPolicy.looksLikeURL(url.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var progressFraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }

    var progressText: String {
        let got = UInt64(max(0, received)).humanReadableBytes
        if let total, total > 0 { return localized("ui.download_video_progress", got, UInt64(total).humanReadableBytes) }
        return localized("ui.download_video_progress_unknown", got)
    }

    func start() {
        guard canDownload else { return }
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = folder
        errorMessage = nil
        received = 0
        total = nil
        isDownloading = true
        task = Task { [weak self, downloader] in
            do {
                let path = try await downloader(link, destination) { got, all in
                    Task { @MainActor [weak self] in
                        guard let self, self.isDownloading else { return }
                        self.received = got
                        self.total = all
                    }
                }
                guard let self else { return }
                self.isDownloading = false
                self.onFinished(path)
            } catch is CancellationError {
                self?.isDownloading = false
            } catch {
                guard let self else { return }
                self.isDownloading = false
                if Task.isCancelled { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Stops the download; whatever it had is the downloader's to clean up.
    func cancel() {
        task?.cancel()
        isDownloading = false
    }
}

/// "Load Video from URL…": a link, a folder to save in, progress with Cancel, and the refusals inline.
struct DownloadVideoSheetView: View {
    @State var model: DownloadVideoModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localized("ui.download_video_title")).font(.title2).bold()
            Text(localized("ui.download_video_explainer"))
              .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)

            Text(localized("ui.download_video_link"))
            TextField("https://", text: $model.url)
              .textFieldStyle(.roundedBorder)
              .disabled(model.isDownloading)
              .onSubmit { model.start() }

            HStack {
                Text(localized("ui.download_video_folder"))
                Text(model.folder).lineLimit(1).truncationMode(.head).foregroundColor(.secondary)
                Spacer()
                Button(localized("ui.download_video_choose_folder"), action: chooseFolder)
                  .disabled(model.isDownloading)
            }

            if model.isDownloading {
                if let fraction = model.progressFraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(model.progressText).font(.caption).foregroundColor(.secondary)
            }
            if let message = model.errorMessage {
                Text(message).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(localized("ui.cancel")) {
                    model.cancel()
                    onClose()
                }.keyboardShortcut(.cancelAction)
                Button(localized("ui.download_video_start")) { model.start() }
                  .keyboardShortcut(.defaultAction)
                  .disabled(!model.canDownload)
            }
        }
          .padding(20)
          .frame(minWidth: 520)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: model.folder, isDirectory: true)
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        FolderAccess.remember(chosen)
        model.folder = chosen.path
    }
}
