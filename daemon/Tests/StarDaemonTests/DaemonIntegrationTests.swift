import XCTest
import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf

// §12.3 — spawn `stard`, drive each method, assert outputs.
// Requires the binary to be built first: swift build

final class DaemonIntegrationTests: XCTestCase {

    static var stardPath: String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // StarDaemonTests/
            .deletingLastPathComponent()   // Tests/
            .deletingLastPathComponent()   // daemon/
            .appendingPathComponent(".build/debug/stard")
        return url.path
    }

    // Returns a DaemonProcess, or skips the test if the binary is absent.
    func launchDaemon(scratchDir: String) throws -> DaemonProcess {
        guard FileManager.default.fileExists(atPath: Self.stardPath) else {
            throw XCTSkip("stard binary not found at \(Self.stardPath) — run `swift build` first")
        }
        return try DaemonProcess(binaryPath: Self.stardPath, scratchDir: scratchDir)
    }

    func makeScratchDir() throws -> String {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("stard-test-\(arc4random())").path
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        return tmp
    }

    func testDaemonHello() async throws {
        let tmp = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let daemon = try launchDaemon(scratchDir: tmp)
        defer { daemon.terminate() }

        var req = Star_V1_HelloRequest()
        req.clientVersion = "test-1.0"
        let resp: Star_V1_HelloResponse = try await daemon.call(method: "Daemon.Hello", request: req)

        XCTAssertFalse(resp.daemonVersion.isEmpty)
        XCTAssertEqual(resp.scratchDir, tmp)
    }

    func testUnknownMethodReturnsError() async throws {
        let tmp = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let daemon = try launchDaemon(scratchDir: tmp)
        defer { daemon.terminate() }

        let result = await daemon.rawCall(id: 99, method: "No.Such.Method", payload: Data())
        guard case .error(let msg, _) = result else {
            XCTFail("expected error, got \(result)"); return
        }
        XCTAssertTrue(msg.contains("unknown method"))
    }

    func testDaemonShutdown() async throws {
        let tmp = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let daemon = try launchDaemon(scratchDir: tmp)

        let req = Star_V1_ShutdownRequest()
        let _: Star_V1_ShutdownResponse = try await daemon.call(method: "Daemon.Shutdown", request: req)
        // After Shutdown the process should exit within 1 second.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertTrue(daemon.waitUntilTerminated())
    }

    private enum ExitPath: String, CaseIterable { case shutdown, sigterm, stdinEOF }

    /// Any ffmpeg whose command line names this video and the `.extracting` staging folder.
    private func extractionFFmpegCount(forVideo video: String) -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "command"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(data: data, encoding: .utf8) ?? "").split(separator: "\n")
            .filter { $0.contains("ffmpeg") && $0.contains(".extracting") && $0.contains(video) }.count
    }

    func testEveryExitPathKillsTheExtractionFFmpeg() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let tools = root.appendingPathComponent("external_binaries/bin")
        guard FileManager.default.isExecutableFile(atPath: tools.appendingPathComponent("ffmpeg").path) else {
            throw XCTSkip("external_binaries/bin/ffmpeg is not here")
        }
        guard FileManager.default.fileExists(atPath: Self.stardPath) else {
            throw XCTSkip("stard binary not found at \(Self.stardPath) — run `swift build` first")
        }
        let tmp = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let clip = "\(tmp)/clip.mov"
        let make = Process()
        make.executableURL = tools.appendingPathComponent("ffmpeg")
        make.arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi",
                          "-i", "testsrc2=size=1280x720:rate=24", "-frames:v", "2880", "-c:v", "prores_ks",
                          "-profile:v", "0", "-pix_fmt", "yuv422p10le", clip]
        make.standardInput = FileHandle.nullDevice
        try make.run()
        make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)

        for path in ExitPath.allCases {
            // Each path extracts its own copy from the start.  Sharing one video, the later paths resumed what the earlier ones had
            // extracted, and by the third there could be nothing left for an ffmpeg to do.
            let video = "\(tmp)/clip-\(path.rawValue).mov"
            try FileManager.default.copyItem(atPath: clip, toPath: video)
            var env = ProcessInfo.processInfo.environment
            env[ToolPaths.directoryOverrideVariable] = tools.path
            let scratch = "\(tmp)/scratch-\(path.rawValue)"
            try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
            let daemon = try DaemonProcess(binaryPath: Self.stardPath, scratchDir: scratch, environment: env)
            var open = Star_V1_OpenVideoRequest()
            open.videoPath = video
            open.extractInBackground = true
            let result = try await daemon.stream(method: "Session.OpenVideo", request: open)
            XCTAssertNil(result.failure?.message, "\(path)")
            XCTAssertGreaterThan(extractionFFmpegCount(forVideo: video), 0, "extraction was not running before \(path)")

            switch path {
            case .shutdown:
                let _: Star_V1_ShutdownResponse = try await daemon.call(method: "Daemon.Shutdown", request: Star_V1_ShutdownRequest())
            case .sigterm: daemon.terminate()
            case .stdinEOF: daemon.closeStdin()
            }
            XCTAssertTrue(daemon.waitUntilTerminated(within: 10), "\(path): the daemon did not exit")
            let deadline = Date().addingTimeInterval(2)
            while extractionFFmpegCount(forVideo: video) > 0 && Date() < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertEqual(extractionFFmpegCount(forVideo: video), 0, "\(path) left an ffmpeg running")
        }
    }

    func testAGarbageFrameMakesTheDaemonExit() async throws {
        let daemon = try launchDaemon(scratchDir: try makeScratchDir())
        try daemon.writeRawFrame(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertTrue(daemon.waitUntilTerminated(within: 10), "the daemon kept running after an undecodable frame")
    }

    func testEmptySessionList() async throws {
        let tmp = try makeScratchDir()
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let daemon = try launchDaemon(scratchDir: tmp)
        defer { daemon.terminate() }

        let req = Star_V1_ListSessionsRequest()
        let resp: Star_V1_ListSessionsResponse = try await daemon.call(method: "Session.List", request: req)
        XCTAssertEqual(resp.sessions.count, 0)
    }
}

// MARK: - Minimal DaemonProcess driver

/// Every test that talks to `stard` (DaemonIntegrationTests, the ExportEndToEndTestCase subclasses,
/// SessionConfigPersistenceTests) goes through this driver, and its reads used to have no bound
/// (ticket #209: `swift test` sat at 0% CPU for 95 minutes with the main thread in XCTWaiter).
final class DaemonProcess: @unchecked Sendable {
    private let process: Process
    private let stdinPipe:  Pipe
    private let stdoutPipe: Pipe
    private var nextID: UInt64 = 1
    private let lock = NSLock()
    /// How long the daemon may send nothing while a call waits on it.  The reads below block in the
    /// kernel and ignore task cancellation, so a daemon that goes quiet would otherwise hold the test
    /// (and `swift test`, and the heavy lock) for ever.  It is per message, not per call: an export
    /// that keeps reporting progress can take as long as it likes.
    private let idleTimeout: TimeInterval
    private var timedOutWaitingFor: String?
    private var warnings: [Star_V1_Warning] = []

    /// The warnings the daemon has volunteered so far, as seen by `call`.
    var receivedWarnings: [Star_V1_Warning] {
        lock.lock(); defer { lock.unlock() }
        return warnings
    }

    private func note(_ notification: Star_V1_Envelope) {
        guard notification.method == "Star.Warning",
              let warning = try? Star_V1_Warning(serializedBytes: notification.payload) else { return }
        lock.lock(); defer { lock.unlock() }
        warnings.append(warning)
    }

    /// `environment` replaces the daemon's whole environment if given; nil is this process's own.
    init(binaryPath: String, scratchDir: String, environment: [String: String]? = nil,
         arguments: [String]? = nil, idleTimeout: TimeInterval = 60) throws {
        process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = arguments ?? ["--scratch", scratchDir]
        self.idleTimeout = idleTimeout
        if let environment { process.environment = environment }
        stdinPipe  = Pipe()
        stdoutPipe = Pipe()
        process.standardInput  = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError  = FileHandle.standardError
        // Writing to a daemon that has already died must be an error, not a SIGPIPE that kills xctest.
        signal(SIGPIPE, SIG_IGN)
        try process.run()
        // The daemon holds its ends now.  Keeping ours open means the read end never sees end of
        // file when the daemon dies, so a crashed daemon looked exactly like a quiet one: a hang.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stdinPipe.fileHandleForReading.close()
    }

    var hasTerminated: Bool { !process.isRunning }

    /// Polls (bounded) for the process to be marked exited: on Linux Foundation's
    /// `isRunning` can lag the pipe EOF the caller already saw.
    func waitUntilTerminated(within seconds: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        return hasTerminated
    }

    func terminate() { process.terminate() }

    /// Closes the daemon's stdin: the client going away.
    func closeStdin() { try? stdinPipe.fileHandleForWriting.close() }

    enum Response {
        case response(Data)
        case error(String, Int32)
        case streamItem(Data)
        case streamEnd
    }

    private func nextRequestID() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        let id = nextID; nextID += 1; return id
    }

    /// Writes one frame whose body is arbitrary bytes (not an envelope).
    func writeRawFrame(_ body: Data) throws {
        try stdinPipe.fileHandleForWriting.write(contentsOf: encodeFrame(body))
    }

    private func writeEnvelope(_ env: Star_V1_Envelope) throws {
        let data  = try env.serializedData()
        let frame = encodeFrame(data)
        try stdinPipe.fileHandleForWriting.write(contentsOf: frame)
    }

    /// Reads one envelope.  If the daemon sends nothing for `idleTimeout`, it is killed, which ends
    /// the read with end of file, and the error says what was being waited for.
    private func readEnvelope(waitingFor what: String) throws -> Star_V1_Envelope {
        let watchdog = DispatchWorkItem { [self] in
            lock.lock(); timedOutWaitingFor = what; lock.unlock()
            process.terminate()
            // A daemon that ignores SIGTERM, or a child of it holding the pipe open, must not outlive this.
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if self.process.isRunning { kill(pid, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + idleTimeout, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            let handle = stdoutPipe.fileHandleForReading
            let headerData = handle.readData(ofLength: 4)
            guard headerData.count == 4 else { throw DaemonDriverError.eof }
            let len = headerData.reduce(0) { ($0 << 8) | Int($1) }
            let body = handle.readData(ofLength: len)
            guard body.count == len else { throw DaemonDriverError.eof }
            return try Star_V1_Envelope(serializedBytes: body)
        } catch {
            lock.lock(); let timedOut = timedOutWaitingFor; lock.unlock()
            if timedOut != nil { throw DaemonDriverError.timedOut(what, idleTimeout) }
            throw error
        }
    }

    func rawCall(id: UInt64, method: String, payload: Data) async -> Response {
        await Task.detached {
            var env = Star_V1_Envelope()
            env.id      = id
            env.kind    = .request
            env.method  = method
            env.payload = payload
            do {
                try self.writeEnvelope(env)
                // Notifications the daemon volunteers (warnings) are not the reply: kept aside, and read past.
                while true {
                    let reply = try self.readEnvelope(waitingFor: method)
                    switch reply.kind {
                    case .response:     return .response(reply.payload)
                    case .error:        return .error(reply.error, reply.errorCode)
                    case .streamItem:   return .streamItem(reply.payload)
                    case .streamEnd:    return .streamEnd
                    case .notification: self.note(reply)
                    default:            return .error("unexpected kind \(reply.kind)", -1)
                    }
                }
            } catch {
                return .error("\(error)", -1)
            }
        }.value
    }

    func call<Req: Message, Resp: Message>(method: String, request: Req) async throws -> Resp {
        let id      = nextRequestID()
        let payload = try request.serializedData()
        let result  = await rawCall(id: id, method: method, payload: payload)
        switch result {
        case .response(let data):          return try Resp(serializedBytes: data)
        case .error(let msg, let code):    throw DaemonDriverError.remoteError(msg, code)
        default:                           throw DaemonDriverError.unexpectedShape
        }
    }

    /// What a server-streaming call sent: every item in order, and how it ended.
    struct StreamResult {
        var items: [Data] = []
        /// The daemon's message and code if the stream ended in an error; nil if it ended normally.
        var failure: (message: String, code: Int32)?
    }

    /// Calls a server-streaming method (`Session.OpenVideo`, `Export.Video`, ...) and collects the
    /// stream until the daemon ends it, one way or the other.  Notifications the daemon volunteers
    /// (warnings) are not part of any call's stream and are skipped.
    func stream<Req: Message>(method: String, request: Req) async throws -> StreamResult {
        let id = nextRequestID()
        var env = Star_V1_Envelope()
        env.id      = id
        env.kind    = .request
        env.method  = method
        env.payload = try request.serializedData()
        let sent = env

        return await Task.detached {
            var result = StreamResult()
            do {
                try self.writeEnvelope(sent)
                while true {
                    let reply = try self.readEnvelope(waitingFor: sent.method)
                    switch reply.kind {
                    case .streamItem:
                        result.items.append(reply.payload)
                    case .streamEnd:
                        return result
                    case .response:
                        result.items.append(reply.payload)
                        return result
                    case .error:
                        result.failure = (reply.error, reply.errorCode)
                        return result
                    default:
                        continue
                    }
                }
            } catch {
                result.failure = ("\(error)", -1)
                return result
            }
        }.value
    }

    /// How a processing run ended, by the daemon's own `sequence_state` event.
    struct RunEnd { var state: String; var message: String }

    /// Subscribes to `Processing.StreamProgress` for the session, starts `Processing.Start` with
    /// `startPayload`, and returns when the progress stream announces the end of the run ("done",
    /// "error" or "cancelled").  The progress stream is cancelled and read to its end before this
    /// returns, so no second reader or unread stream item is left on the pipe for the next call.
    /// The idle timeout applies per message, as for every other call.
    func runProcessingToEnd(sessionID: String, startPayload: Data) async throws -> RunEnd {
        let streamID = nextRequestID()
        let startID = nextRequestID()
        var ref = Star_V1_SessionRef()
        ref.sessionID = sessionID
        var streamEnv = Star_V1_Envelope()
        streamEnv.id = streamID; streamEnv.kind = .request
        streamEnv.method = "Processing.StreamProgress"; streamEnv.payload = try ref.serializedData()
        var startEnv = Star_V1_Envelope()
        startEnv.id = startID; startEnv.kind = .request
        startEnv.method = "Processing.Start"; startEnv.payload = startPayload
        let first = streamEnv, second = startEnv
        var cancelEnv = Star_V1_Envelope()
        cancelEnv.id = streamID; cancelEnv.kind = .cancel
        let cancel = cancelEnv

        return try await Task.detached {
            try self.writeEnvelope(first)
            // The stream has to be heard before the run starts: its events are not replayed.
            try self.writeEnvelope(second)
            var startAnswered = false
            var ended: RunEnd?
            while !(startAnswered && ended != nil) {
                let reply = try self.readEnvelope(waitingFor: "the processing run to end")
                if reply.id == startID {
                    if reply.kind == .error { throw DaemonDriverError.remoteError(reply.error, reply.errorCode) }
                    if reply.kind == .response { startAnswered = true }
                } else if reply.id == streamID {
                    if reply.kind == .error { throw DaemonDriverError.remoteError(reply.error, reply.errorCode) }
                    if reply.kind == .streamEnd { throw DaemonDriverError.unexpectedShape }
                    if reply.kind == .streamItem, ended == nil,
                       let event = try? Star_V1_ProgressEvent(serializedBytes: reply.payload),
                       case .sequenceState(let s) = event.kind,
                       s.state == "done" || s.state == "error" || s.state == "cancelled" {
                        ended = RunEnd(state: s.state, message: s.message)
                    }
                }
            }
            try self.writeEnvelope(cancel)
            while true {
                let reply = try self.readEnvelope(waitingFor: "the progress stream to close")
                if reply.id == streamID, reply.kind == .streamEnd || reply.kind == .error { break }
            }
            return ended!
        }.value
    }

    enum DaemonDriverError: Error, CustomStringConvertible {
        case eof
        /// The daemon sent nothing for this long, while this call waited on it.
        case timedOut(String, TimeInterval)
        case remoteError(String, Int32)
        case unexpectedShape

        var description: String {
            switch self {
            case .eof: return "the daemon closed its output (it exited or crashed)"
            case .timedOut(let what, let seconds): return "timed out after \(seconds)s waiting for \(what); the daemon was killed"
            case .remoteError(let message, let code): return "remoteError(\(message), \(code))"
            case .unexpectedShape: return "unexpectedShape"
            }
        }
    }
}
