import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf
import logging

enum DaemonHandlers {
    static func hello(id: UInt64, payload: Data, transport: StdioTransport, scratchRoot: String) async {
        do {
            let request = try Star_V1_HelloRequest(serializedBytes: payload)

            // Adopt the client's language for everything this daemon will say from here on.
            // The daemon has no UI of its own, but it does originate user-visible text —
            // Warning messages and suggestions, error strings — and that text has to arrive
            // in the language the client is already showing. Hello is the right place: it is
            // the first message on the connection, and there is exactly one client per
            // daemon process, so a process-wide setting is not a shared-state problem.
            //
            // An empty locale means "you decide", which leaves the daemon on its own machine
            // settings. An unknown one falls back the same way every other entry point does.
            if !request.locale.isEmpty {
                StarLocalization.shared.languageOverride = request.locale
            }

            var resp = Star_V1_HelloResponse()
            resp.daemonVersion = Config.latestVersion
            resp.scratchDir = scratchRoot
            // What was actually resolved, which is not always what was asked for.
            resp.locale = StarLocalization.shared.currentCode
            try await transport.respond(id: id, payload: resp.serializedData())

            // Now that the client has said what language it shows: tell it about any run that was killed, once, in that language.
            for marker in await AbandonedRunReports.shared.take() {
                let report = AbandonedRunReports.report(for: marker)
                await transport.sendWarning(report.warning, restartableConfigPath: report.restartableConfigPath)
                if let gpu = AbandonedRunReports.gpuMergeWarning(for: marker) {
                    await transport.sendWarning(gpu, restartableConfigPath: nil)
                }
            }
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    static func setLogLevel(id: UInt64, payload: Data, transport: StdioTransport, control: LogControl = .shared) async {
        do {
            let request = try Star_V1_SetLogLevelRequest(serializedBytes: payload)
            let state = try await control.apply(level: request.level,
                                                fileEnabled: request.hasFileEnabled ? request.fileEnabled : nil,
                                                fileLevel: request.fileLevel)
            // Also what makes a file log exist: a handler opens its file at the first line it is given.
            Log.i("stard: log level \(state.level.rawValue)" + (state.fileLogPath.map { ", file log at \(state.fileLevel.rawValue) in \($0)" } ?? ""))
            try await transport.respond(id: id, payload: state.response.serializedData())
        } catch let failure as LogControl.Failure {
            await transport.sendError(id: id, message: failure.description, code: 400)
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    static func shutdown(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        // Close every open session before answering: the answer is the client's cue that it is
        // safe to exit, and an edit still waiting for its save timer is lost if the process goes.
        for session in await sessions.all {
            await session.close()
        }
        do {
            let resp = Star_V1_ShutdownResponse()
            try await transport.respond(id: id, payload: resp.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
        // An explicit shutdown is the daemon's other clean exit besides stdin EOF, so it
        // has to clear the run marker too — otherwise every normal quit would have the
        // next daemon report a crash that never happened.
        await RunMarkerStore.shared.finish()
        // Sessions are closed; whatever ffmpeg is left (extraction, an export) must not outlive us.
        FFmpegProcesses.terminateAllNow()
        // Give the response time to flush, then exit.
        try? await Task.sleep(nanoseconds: 100_000_000)
        Foundation.exit(0)
    }
}
