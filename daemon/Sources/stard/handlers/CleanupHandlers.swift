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

    /// nil unless `videoPath` is the video this session last exported successfully: only then may the frames go.
    /// Anything else plans just the working files, as an empty path does.
    static func rendered(videoPath: String, filenames: [String], lastExport: String?,
                         missingFrames: Int = 0) -> RunCleanup.Rendered? {
        guard !videoPath.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: videoPath).standardizedFileURL.path
        guard let lastExport, standardized == lastExport else {
            Log.w("cleanup: \(videoPath) is not the video this session exported; keeping the frames")
            return nil
        }
        // the checked spelling, not the client's: `a/missing/../b.mov` fails the file system's own existence check
        return RunCleanup.Rendered(videoPath: standardized, sourceFilenames: filenames, missingFrames: missingFrames)
    }

    /// The error to answer a cleanup with while a video export is running, else nil.
    static func refusal(exportsRunning: Int) -> String? {
        exportsRunning > 0 ? localized("error.cleanup_while_exporting") : nil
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
            try RunCleanup.runAndMark(config: config, configPath: configPath, rendered: rendered)
        } catch {
            Log.w("could not remove every file or record the cleanup after the render: \(error)")
            out.error = "\(error)"
            out.removedFrames = false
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
                                    rendered: rendered(videoPath: req.videoPath, filenames: filenames,
                                                       lastExport: await session.lastExportedVideoPath,
                                                       missingFrames: await session.lastExportMissingFrames))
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
            if let message = refusal(exportsRunning: await session.exportsRunning) {
                await transport.sendError(id: id, message: message, code: 409)
                return
            }
            let config = await session.configManager.config()
            // before anything is stopped or closed: the session stays as it was
            if SequenceOwnership.otherOwner(folder: config.tempOutputPath) != nil {
                await transport.sendError(id: id, message: localized("error.cleanup_sequence_in_use"), code: 409)
                return
            }
            let configPath = session.configJsonPath
            let filenames = await session.imageSequence.filenames
            let plannedRender = Self.rendered(videoPath: req.videoPath, filenames: filenames,
                                              lastExport: await session.lastExportedVideoPath,
                                              missingFrames: await session.lastExportMissingFrames)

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
