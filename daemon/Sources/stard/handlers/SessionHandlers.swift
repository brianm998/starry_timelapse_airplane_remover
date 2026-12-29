import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf
import logging

enum SessionHandlers {
    static func openSequence(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_OpenSequenceRequest(serializedBytes: payload)
            let sessionID = await sessions.newSessionID()
            let scratchDir = await sessions.scratchDir(for: sessionID)
            let session: Session
            do {
                session = try await Session.openSequence(
                    sessionID: sessionID,
                    scratchSessionDir: scratchDir,
                    sequenceDir: req.sequenceDir,
                    protoConfig: req.initialConfig,
                    openAnyway: req.openAnyway
                )
            } catch {
                try? FileManager.default.removeItem(atPath: scratchDir)
                throw error
            }
            guard let info = await publish(session, sessions: sessions) else {
                try? FileManager.default.removeItem(atPath: scratchDir)
                return
            }
            try await transport.respond(id: id, payload: info.serializedData())
        } catch {
            await sendOpenError(id: id, error: error, transport: transport)
        }
    }

    static func openConfig(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_OpenConfigRequest(serializedBytes: payload)
            let sessionID = await sessions.newSessionID()
            let scratchDir = await sessions.scratchDir(for: sessionID)
            let session: Session
            do {
                session = try await Session.openConfig(
                    sessionID: sessionID,
                    scratchSessionDir: scratchDir,
                    configPath: req.configJsonPath,
                    openAnyway: req.openAnyway
                )
            } catch {
                try? FileManager.default.removeItem(atPath: scratchDir)
                throw error
            }
            guard let info = await publish(session, sessions: sessions) else {
                try? FileManager.default.removeItem(atPath: scratchDir)
                return
            }
            try await transport.respond(id: id, payload: info.serializedData())
        } catch {
            await sendOpenError(id: id, error: error, transport: transport)
        }
    }

    static func downloadVideo(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let request = try Star_V1_DownloadVideoRequest(serializedBytes: payload)
            // Test switch for the loopback HTTP stub only. Other hosts still require HTTPS.
            let allowLoopback = ProcessInfo.processInfo.environment["STARD_DOWNLOAD_ALLOW_LOOPBACK_HTTP"] == "1"
            let (updates, continuation) = AsyncStream<Star_V1_DownloadVideoProgress>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            let work = Task {
                defer { continuation.finish() }
                return try await VideoDownload.download(
                    from: request.url, toDirectory: URL(fileURLWithPath: request.destinationFolder).path,
                    allowLoopbackHTTP: allowLoopback
                ) { received, total in
                    var bytes = Star_V1_DownloadProgressBytes()
                    bytes.received = UInt64(received)
                    if let total {
                        bytes.total = UInt64(total)
                        bytes.totalKnown = true
                    }
                    var item = Star_V1_DownloadVideoProgress()
                    item.kind = .progress(bytes)
                    continuation.yield(item)
                }
            }

            let outcome = await withTaskCancellationHandler {
                for await update in updates {
                    guard !Task.isCancelled else { break }
                    if let data = try? update.serializedData() {
                        await transport.sendStreamItem(id: id, payload: data, droppable: true)
                    }
                }
                return await work.result
            } onCancel: {
                work.cancel()
            }

            try Task.checkCancellation()
            var last = Star_V1_DownloadVideoProgress()
            switch outcome {
            case .success(let path):
                last.kind = .done(path)
            case .failure(let error) where error is VideoDownloadRefusal || error is VideoDownloadError:
                last.kind = .refused(error.localizedDescription)
            case .failure(let error):
                throw error
            }
            try await transport.sendStreamItem(id: id, payload: last.serializedData())
            try Task.checkCancellation()
            await transport.sendStreamEnd(id: id)
        } catch {
            if Task.isCancelled {
                Log.i("stard: a download was cancelled by its client")
            } else {
                await transport.sendError(id: id, message: "\(error)")
            }
        }
    }

    /// `Session.OpenVideo`: decodes the video to frames, then opens them; streams how it is going, then the session.
    static func openVideo(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_OpenVideoRequest(serializedBytes: payload)
            let sessionID = await sessions.newSessionID()
            let scratchDir = await sessions.scratchDir(for: sessionID)
            await streamOpen(id: id, transport: transport, sessions: sessions, scratchDir: scratchDir) { report in
                try await Session.openVideo(sessionID: sessionID, scratchSessionDir: scratchDir, videoPath: req.videoPath,
                                            protoConfig: req.initialConfig, frameFormat: Mapping.frameDecodeFormat(from: req),
                                            extractInBackground: req.extractInBackground,
                                            extractionSettings: Mapping.extractionSettings(from: req), openAnyway: req.openAnyway, report: report)
            }
        } catch {
            await sendOpenError(id: id, error: error, transport: transport)
        }
    }

    /// `Session.GetFreeSpace`: the free space on the volume holding a path, as StarCore counts it.
    static func freeSpace(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let req = try Star_V1_FreeSpaceRequest(serializedBytes: payload)
            try await transport.respond(id: id, payload: Mapping.freeSpaceResponse(for: req.path).serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// `Session.ProbeVideo`: the size and length of a video, from its header, with what each frame format will cost in disk.
    static func probeVideo(id: UInt64, payload: Data, transport: StdioTransport) async {
        do {
            let req = try Star_V1_ProbeVideoRequest(serializedBytes: payload)
            try await transport.respond(id: id, payload: Mapping.probeVideoResponse(for: req.videoPath).serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// `Session.OpenSequenceStream`: as `OpenSequence`, but streams how the frames are coming (`FramesLoaded`) and can be cancelled.
    static func openSequenceStream(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_OpenSequenceRequest(serializedBytes: payload)
            let sessionID = await sessions.newSessionID()
            let scratchDir = await sessions.scratchDir(for: sessionID)
            await streamOpen(id: id, transport: transport, sessions: sessions, scratchDir: scratchDir) { report in
                try await Session.openSequence(sessionID: sessionID, scratchSessionDir: scratchDir, sequenceDir: req.sequenceDir,
                                               protoConfig: req.initialConfig, openAnyway: req.openAnyway, report: report)
            }
        } catch {
            await sendOpenError(id: id, error: error, transport: transport)
        }
    }

    /// `Session.OpenConfigStream`: as `OpenConfig`, but streams how the frames are coming and can be cancelled.
    static func openConfigStream(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_OpenConfigRequest(serializedBytes: payload)
            let sessionID = await sessions.newSessionID()
            let scratchDir = await sessions.scratchDir(for: sessionID)
            await streamOpen(id: id, transport: transport, sessions: sessions, scratchDir: scratchDir) { report in
                try await Session.openConfig(sessionID: sessionID, scratchSessionDir: scratchDir, configPath: req.configJsonPath, openAnyway: req.openAnyway, report: report)
            }
        } catch {
            await sendOpenError(id: id, error: error, transport: transport)
        }
    }

    /// A sequence another star has is code 423 with that client's name, for the client to word and to offer to open anyway.
    private static func sendOpenError(id: UInt64, error: Error, transport: StdioTransport) async {
        if let refusal = error as? SequenceInUse {
            await transport.sendError(id: id, message: refusal.client.rawValue, code: 423)
        } else {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    /// Run an open and answer as a stream: its stage and progress events as it works, then the new session's info as the last item.
    ///
    /// Cancelling the call cancels the work (which stops ffmpeg if it was decoding, and otherwise stops between frames), and whatever session
    /// the work had already made is closed and its scratch directory removed: the client has gone, and nothing else knows about it.  A
    /// failed open removes its scratch directory too.  The work
    /// is its own task, not a child of this one, because the events have to be forwarded from here while it runs.
    private static func streamOpen(
        id: UInt64, transport: StdioTransport, sessions: SessionManager, scratchDir: String,
        open: @escaping @Sendable (_ report: @escaping OpenReport) async throws -> Session
    ) async {
        let (stream, continuation) = AsyncStream<Star_V1_OpenProgress>.makeStream()
        let work = Task<Session, Error> {
            defer { continuation.finish() }
            return try await open { continuation.yield($0) }
        }

        let outcome: Result<Session, Error> = await withTaskCancellationHandler {
            for await item in stream {
                if let data = try? item.serializedData() {
                    var droppable = false
                    if case .progress = item.kind { droppable = true }
                    await transport.sendStreamItem(id: id, payload: data, droppable: droppable)
                }
            }
            return await work.result
        } onCancel: {
            work.cancel()
        }

        if Task.isCancelled {
            if case .success(let session) = outcome { await session.abandonOpen() }
            try? FileManager.default.removeItem(atPath: scratchDir)
            Log.i("stard: an open was cancelled by its client")
            return
        }

        switch outcome {
        case .failure(let error):
            try? FileManager.default.removeItem(atPath: scratchDir)
            await sendOpenError(id: id, error: error, transport: transport)
        case .success(let session):
            guard let info = await publish(session, sessions: sessions) else {
                try? FileManager.default.removeItem(atPath: scratchDir)
                return
            }
            var done = Star_V1_OpenProgress()
            done.kind = .done(info)
            if let data = try? done.serializedData() {
                await transport.sendStreamItem(id: id, payload: data)
            }
            await transport.sendStreamEnd(id: id)
        }
    }

    /// Make a newly opened session available to its client and describe it.  Getting it ready takes a while (`didOpen()` surveys every
    /// frame), and a client that cancels in that time never hears of the session and so never closes it: then it is taken back here, and
    /// the result is nil.  `didOpen` is a parameter so a test can cancel from inside it.
    static func publish(
        _ session: Session, sessions: SessionManager,
        didOpen: @Sendable (Session) async -> Void = { await $0.didOpen() }
    ) async -> Star_V1_SessionInfo? {
        await sessions.add(session: session)
        await didOpen(session)
        let config     = await session.configManager.config()
        let imageInfo  = await session.imageInfo
        let frameCount = await session.frameCount
        let info = Mapping.sessionInfo(session: session, config: config, imageInfo: imageInfo,
                                       frameCount: frameCount, sourceJPEGQuality: await session.sourceJPEGQuality,
                                       videoInfo: await session.videoInfo)
        guard Task.isCancelled else { return info }
        await session.abandonOpen()
        await sessions.remove(id: session.sessionID)
        Log.i("stard: an open was cancelled by its client")
        return nil
    }

    static func close(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            let req = try Star_V1_CloseSessionRequest(serializedBytes: payload)
            // Stop and drain the session before it is dropped: its run must not outlive it.  An
            // unknown id is a close of something already closed, and harmless.
            if let session = await sessions.get(id: req.sessionID) {
                await session.close()
            }
            await sessions.remove(id: req.sessionID)
            try await transport.respond(id: id, payload: Star_V1_CloseSessionResponse().serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }

    static func list(id: UInt64, payload: Data, transport: StdioTransport, sessions: SessionManager) async {
        do {
            var resp = Star_V1_ListSessionsResponse()
            for session in await sessions.all {
                let config = await session.configManager.config()
                let imageInfo = await session.imageInfo
                let frameCount = await session.frameCount
                resp.sessions.append(Mapping.sessionInfo(session: session, config: config, imageInfo: imageInfo, frameCount: frameCount,
                                           sourceJPEGQuality: await session.sourceJPEGQuality))
            }
            try await transport.respond(id: id, payload: resp.serializedData())
        } catch {
            await transport.sendError(id: id, message: "\(error)")
        }
    }
}
