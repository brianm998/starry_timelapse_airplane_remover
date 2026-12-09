import Foundation
import Observation
import StarCore

// "Get help with a problem": what the dialog holds and what Send passes on.  The desktop's `domain/HelpRequestModel.kt` does the
// same.  The summary is required and at most `maxSummary` characters, the description at most `maxDescription`; with the system
// details on, what is sent is exactly the preview.

/// Sends a help request; StarCore's `HelpRequestClient`, or a stand-in in a test.
protocol HelpSending: Sendable {
    /// Opens the issue and uploads `logs` after it; `onProgress(done, total)` counts the logs.
    func send(_ help: HelpRequest, logs: [PreparedHelpLog],
              onProgress: (@Sendable (Int, Int) -> Void)?) async throws -> HelpRequestResult
}

extension HelpRequestClient: HelpSending {}

@MainActor @Observable
final class HelpRequestViewModel: Identifiable {
    static let maxSummary = 120
    static let maxDescription = 20_000

    enum Phase: Equatable {
        case editing
        case sending
        case sent(number: Int, url: String)
    }

    private(set) var summary = ""
    private(set) var description = ""
    var includeSystem = true
    /// "Attach recent logs".  Off by default; with it off no log is read or sent.
    var attachLogs = false
    /// The files "Attach recent logs" would send, newest first; read once when the dialog opens.
    let logCandidates: [HelpLogCandidate]
    /// Logs uploaded so far while sending, as (done, total); nil when no logs go with the request.
    private(set) var logProgress: (done: Int, total: Int)? = nil
    /// After a send with logs: the logs that did not arrive (empty: all did, or none were sent).
    private(set) var failedLogs: [String] = []
    /// After a send: whether logs were part of it.
    private(set) var sentWithLogs = false
    private(set) var phase = Phase.editing
    /// The catalogue key of the message for the last failure; nil when there is none.
    private(set) var errorKey: String? = nil
    /// The system details that will be sent.
    let report: SystemReport

    @ObservationIgnored private let sender: HelpSending
    @ObservationIgnored private let onClose: () -> Void
    @ObservationIgnored private let prepareLogs: @Sendable ([HelpLogCandidate]) -> [PreparedHelpLog]

    init(sender: HelpSending = HelpRequestClient(),
         report: SystemReport = SystemReport.current(client: "gui"),
         logCandidates: [HelpLogCandidate] = HelpLogAttachment.candidates(),
         prepareLogs: @escaping @Sendable ([HelpLogCandidate]) -> [PreparedHelpLog] = { HelpLogAttachment.prepare($0) },
         onClose: @escaping () -> Void = {}) {
        self.sender = sender
        self.report = report
        self.logCandidates = logCandidates
        self.prepareLogs = prepareLogs
        self.onClose = onClose
    }

    func setSummary(_ text: String) {
        summary = String(text.replacingOccurrences(of: "\n", with: " ").prefix(Self.maxSummary))
    }

    func setDescription(_ text: String) {
        description = String(text.prefix(Self.maxDescription))
    }

    /// The `key: value` lines the preview shows, and that are sent when the toggle is on.
    var previewText: String { report.entries.map { "\($0.key): \($0.value)" }.joined(separator: "\n") }

    var canSend: Bool {
        phase == .editing && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isSending: Bool { phase == .sending }

    /// No candidates: the toggle is disabled and says "No logs found".
    var canAttachLogs: Bool { !logCandidates.isEmpty }

    /// The files that will be sent: the candidates when the toggle is on, none otherwise.
    var logsToSend: [HelpLogCandidate] { attachLogs && canAttachLogs ? logCandidates : [] }

    /// The folder the logs are in, for "Show in Finder".
    var logFolder: URL? { logCandidates.first?.url.deletingLastPathComponent() }

    /// The message shown after sending.
    var sentMessage: String? {
        guard case .sent(let number, _) = phase else { return nil }
        if !sentWithLogs { return localized("help.sent", number) }
        if failedLogs.isEmpty { return localized("help.logs.sent", number) }
        return localized("help.logs.partial", number, failedLogs.joined(separator: ", "))
    }

    /// The request Send would make now.
    var request: HelpRequest {
        HelpRequest(summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), description: description,
                    system: includeSystem ? report.dictionary : nil, client: "gui")
    }

    func close() { onClose() }

    /// Sends it.  A failure puts the dialog back to editing with the text kept and the message for the failure set.
    func send() async {
        guard canSend else { return }
        phase = .sending
        errorKey = nil
        failedLogs = []
        let chosen = logsToSend
        logProgress = chosen.isEmpty ? nil : (0, chosen.count)
        do {
            // Trimmed, scrubbed and gzipped on this machine, off the main actor.
            let prepare = prepareLogs
            var logs: [PreparedHelpLog] = []
            if !chosen.isEmpty { logs = await Task.detached { prepare(chosen) }.value }
            if !chosen.isEmpty { logProgress = (0, logs.count) }
            let result = try await sender.send(request, logs: logs) { [weak self] done, total in
                Task { @MainActor in self?.logProgress = (done, total) }
            }
            sentWithLogs = !chosen.isEmpty
            // Logs that could not even be read are missing too.
            let missing = chosen.count - logs.count
            failedLogs = result.failedLogs
            if missing > 0 {
                let sentNames = Set(logs.map(\.name))
                let unread = chosen.map { HelpLogAttachment.uploadName($0.name) }.filter { !sentNames.contains($0) }
                failedLogs += unread
            }
            logProgress = nil
            phase = .sent(number: result.number, url: result.url)
        } catch let error as HelpRequestError {
            errorKey = error.messageKey
            logProgress = nil
            phase = .editing
        } catch {
            errorKey = HelpRequestError.network("").messageKey
            logProgress = nil
            phase = .editing
        }
    }
}
