import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf
import logging

/// Deleting the intermediate data after a render (StarCore `RunCleanup`, the plan the cli runs), and telling a client that a saved
/// config's data was deleted before it tries to open the sequence.
enum CleanupHandlers {

    // MARK: - pure parts, for tests

    /// What a saved config says about a cleanup, read without a session.
    static func inspect(configPath: String) throws -> Star_V1_InspectConfigResponse {
        let config = try Config.read(fromJsonFilename: configPath)
        let state = RunCleanup.State.of(config)
        var out = Star_V1_InspectConfigResponse()
        out.intermediateDataDeleted = state.workingFilesGone
        out.framesMissing = !state.framesAvailable
        out.sequenceName = config.imageSequenceDirname
        if let video = config.sourceVideoPath {
            out.sourceVideoPath = video
            out.sourceVideoExists = FileManager.default.fileExists(atPath: video)
        }
        return out
    }

    /// nil when the client named no video: nothing is then planned beyond the working files.
    static func rendered(videoPath: String, filenames: [String]) -> RunCleanup.Rendered? {
        videoPath.isEmpty ? nil : RunCleanup.Rendered(videoPath: videoPath, sourceFilenames: filenames)
    }

    static func estimate(config: Config, configPath: String, rendered: RunCleanup.Rendered?) -> Star_V1_CleanupEstimateResponse {
        let plan = RunCleanup.plan(config: config, configPath: configPath, rendered: rendered)
        var out = Star_V1_CleanupEstimateResponse()
        out.bytes = RunCleanup.estimate(plan)
        out.removesFrames = RunCleanup.removesFrames(config, rendered: rendered)
        return out
    }

    /// Deletes and marks the config.  The session must already be closed.  Every deletion is tried; the first failure is reported.
    static func perform(config: Config, configPath: String, rendered: RunCleanup.Rendered?) -> Star_V1_CleanupRunResponse {
        let plan = RunCleanup.plan(config: config, configPath: configPath, rendered: rendered)
        var out = Star_V1_CleanupRunResponse()
        out.bytesFreed = RunCleanup.estimate(plan)
        out.removedFrames = RunCleanup.removesFrames(config, rendered: rendered)
        do {
            try RunCleanup.perform(plan)
        } catch {
            Log.w("could not remove every file after the render: \(error)")
            out.error = "\(error)"
            out.removedFrames = false
            return out
        }
        do { try RunCleanup.markDeleted(configPath: configPath) } catch {
            Log.w("could not record the cleanup in \(configPath): \(error)")
            out.error = "\(error)"
        }
        return out
    }

    // MARK: - handlers

    static func inspectConfig(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let req = try Star_V1_InspectConfigRequest(serializedBytes: payload)
            try await transport.respond(id: id, payload: inspect(configPath: req.configJsonPath).serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    static func estimate(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_CleanupEstimateRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found: \(req.sessionID)", code: 404)
                return
            }
            let config = await session.configManager.config()
            let filenames = await session.imageSequence.filenames
            let response = estimate(config: config, configPath: session.configJsonPath,
                                    rendered: rendered(videoPath: req.videoPath, filenames: filenames))
            try await transport.respond(id: id, payload: response.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// Stops what writes into the folders (the extraction, a run), closes the session, deletes, marks the config.
    static func run(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_CleanupRunRequest(serializedBytes: payload)
            guard let session = await sessions.get(id: req.sessionID) else {
                await transport.sendError(id: id, message: "session not found: \(req.sessionID)", code: 404)
                return
            }
            let config = await session.configManager.config()
            let configPath = session.configJsonPath
            let filenames = await session.imageSequence.filenames
            let plannedRender = Self.rendered(videoPath: req.videoPath, filenames: filenames)

            // nothing may write into the folders being emptied
            if RunCleanup.removesFrames(config, rendered: plannedRender),
               let extracting = session.extractionSource as? VideoFrameSource, !extracting.progress.isComplete {
                await extracting.stopAndWaitForTheWriters()
            }
            await session.close()
            await sessions.remove(id: req.sessionID)

            try await transport.respond(id: id, payload: perform(config: config, configPath: configPath, rendered: plannedRender).serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }
}
