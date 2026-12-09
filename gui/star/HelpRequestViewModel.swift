import Foundation
import Observation
import StarCore

// "Get help with a problem": what the dialog holds and what Send passes on.  The desktop's `domain/HelpRequestModel.kt` does the
// same.  The summary is required and at most `maxSummary` characters, the description at most `maxDescription`; with the system
// details on, what is sent is exactly the preview.

/// Sends a help request; StarCore's `HelpRequestClient`, or a stand-in in a test.
protocol HelpSending: Sendable {
    func send(_ help: HelpRequest) async throws -> HelpRequestResult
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
    private(set) var phase = Phase.editing
    /// The catalogue key of the message for the last failure; nil when there is none.
    private(set) var errorKey: String? = nil
    /// The system details that will be sent.
    let report: SystemReport

    @ObservationIgnored private let sender: HelpSending
    @ObservationIgnored private let onClose: () -> Void

    init(sender: HelpSending = HelpRequestClient(),
         report: SystemReport = SystemReport.current(client: "gui"),
         onClose: @escaping () -> Void = {}) {
        self.sender = sender
        self.report = report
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
        do {
            let result = try await sender.send(request)
            phase = .sent(number: result.number, url: result.url)
        } catch let error as HelpRequestError {
            errorKey = error.messageKey
            phase = .editing
        } catch {
            errorKey = HelpRequestError.network("").messageKey
            phase = .editing
        }
    }
}
