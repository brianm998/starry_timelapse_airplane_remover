import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf

// In-app help: the engine's machine report, and sending a help request to the relay.
enum HelpHandlers {

    static func getSystemReport(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let req = try Star_V1_GetSystemReportRequest(serializedBytes: payload)
            let report = SystemReport.current(client: req.client, extra: req.extra)
            var resp = Star_V1_GetSystemReportResponse()
            resp.entries = report.entries.map {
                var entry = Star_V1_SystemReportEntry()
                entry.key = $0.key
                entry.value = $0.value
                return entry
            }
            try await transport.respond(id: id, payload: resp.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    static func submit(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let req = try Star_V1_SubmitHelpRequest(serializedBytes: payload)
            let system = req.includeSystem
                ? SystemReport.current(client: req.client, extra: req.extra).dictionary : nil
            let help = HelpRequest(summary: req.summary, description: req.description_p,
                                   system: system, client: req.client)
            var resp = Star_V1_SubmitHelpResponse()
            do {
                // Trimmed, scrubbed and gzipped here, on the user's machine, before anything leaves it.
                let logs = req.attachLogs ? HelpLogAttachment.prepare(HelpLogAttachment.candidates()) : []
                let result = try await HelpRequestClient().send(help, logs: logs)
                resp.issueNumber = Int32(clamping: result.number)
                resp.issueURL = result.url
                resp.failedLogs = result.failedLogs
            } catch let error as HelpRequestError {
                resp.errorCode = error.code
            }
            try await transport.respond(id: id, payload: resp.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// The files `Help.Submit` with `attach_logs` would attach: name and size on disk.
    static func listLogs(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            _ = try Star_V1_ListHelpLogsRequest(serializedBytes: payload)
            var resp = Star_V1_ListHelpLogsResponse()
            resp.folder = DiagnosticLog.directory().path
            resp.logs = HelpLogAttachment.candidates().map {
                var info = Star_V1_HelpLogInfo()
                info.name = $0.name
                info.size = Int64($0.size)
                return info
            }
            try await transport.respond(id: id, payload: resp.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }
}
