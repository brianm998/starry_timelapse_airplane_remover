import Foundation
import ArgumentParser
import StarCore
import StarCppBridge
import StarDaemonMessages
import SwiftProtobuf
import logging

/// What the `stard` program (Sources/stard-main) calls.  The daemon itself is this library, so that tests can import it.
public enum StardProgram {
    /// Parses the command line and runs the daemon.  `registerClassifiers` is run once, after the protocol and logging are set
    /// up.  The program passes it because it alone links StarDecisionTrees (see Package.swift).
    public static func run(registerClassifiers: @escaping @Sendable () async -> Void) async {
        await Stard.$registerClassifiers.withValue(registerClassifiers) {
            await Stard.main()
        }
    }
}

struct Stard: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stard",
        abstract: "Star headless daemon — serves StarCore over protobuf-over-stdio"
    )

    @Option(name: .customLong("scratch"), help: "Root scratch directory for session data")
    var scratchDir: String = "\(FileManager.default.temporaryDirectory.path)/star-scratch"

    @Option(name: [.customShort("l"), .customLong("log-level")], help: "Log level (debug/info/warn/error)")
    var logLevel: Log.Level = .info

    /// Starting language for user-visible text the daemon originates.
    ///
    /// Normally unnecessary — `Daemon.Hello` carries the client's locale and overrides this
    /// as soon as the connection opens. It matters for the window before Hello (a warning
    /// posted during startup, a crash report from a previous run) and for driving `stard`
    /// by hand.
    @Option(name: [.customLong("language")], help: "Language for user-visible messages (BCP-47, e.g. pt-BR)")
    var language: String?

    @TaskLocal static var registerClassifiers: (@Sendable () async -> Void)?

    mutating func run() async throws {
        // FIRST, before any I/O or logging: move the protocol onto private FDs and redirect the
        // process-wide stdout→stderr / stdin→/dev/null, so no stray write/read can corrupt the
        // frame stream. Also sets binary mode on Windows. (See StdioTransport.setupProtocolIO.)
        setupProtocolIO()

        // Logging goes to stderr (never the protocol stream). StderrLogHandler writes fd 2 directly;
        // and because setupProtocolIO redirected fd 1→fd 2, even a stray print()/ConsoleLogHandler
        // can no longer reach the protocol.
        Log.name = "stard"
        Log.add(handler: StderrLogHandler(at: logLevel), for: .console)
        // So that Daemon.SetLogLevel knows what it started from, and puts a log file of the user's asking beside the client's engine log.
        await LogControl.shared.adopt(level: logLevel, logsDirectory: URL(fileURLWithPath: scratchDir).appendingPathComponent("logs", isDirectory: true))

        // Before the abandoned-run reports below, which are user-visible prose.
        if let language { StarLocalization.shared.languageOverride = language }

        // Always on, and the only durable record the daemon has. stderr is drained by whatever
        // launched it, and the desktop client's default sink is System.err.println — which in
        // a packaged app goes nowhere a user can reach. A daemon that died therefore left no
        // evidence at all, which matters more here than anywhere: it is the process most
        // likely to be killed and the least likely to be watched.
        let diagnosticLogPath = DiagnosticLog.enable(level: logLevel)

        // Without this the C++ code's messages (why an image write failed, say) are dropped.
        // They go to the handlers above, so never to stdout.
        setupKHTLogging()

        // Register decision-tree classifiers (same as CLI).
        await Self.registerClassifiers?()

        // Fatal signals. Worth more in the daemon than anywhere: its stderr may go nowhere a
        // user will ever look, so without this a crashed daemon is a client that says
        // "engine stopped" and nothing else.
        StarCrashHandler.install(logPath: diagnosticLogPath)

        // A daemon that was killed left a marker behind.  The client cannot see this yet
        // beyond the stderr drain, but the daemon is the process most likely to be killed
        // and least likely to be watched, so recording it is worth more here than anywhere.
        let abandoned = await RunMarkerStore.shared.abandonedRuns()
        for marker in abandoned {
            Log.e("previous run did not finish: \(marker.summary)")
            for line in marker.report.split(separator: "\n", omittingEmptySubsequences: false) {
                Log.e("  \(line)")
            }
        }
        // Kept for the client, which hears of them from the first Daemon.Hello (see AbandonedRunReports).
        await AbandonedRunReports.shared.store(abandoned)
        await RunMarkerStore.shared.clearAbandoned()

        await RunMarkerStore.shared.begin(client: "stard", logPath: diagnosticLogPath)

        // Find out which video encoders this machine can use (and start the GPU ones once) in the
        // background, so that the client's first request for them is not what waits.
        FFmpegCapabilities.shared.warmUp()

        // Ensure scratch root exists.
        try FileManager.default.createDirectory(atPath: scratchDir, withIntermediateDirectories: true)
        let swept = SessionManager.sweepStaleSessionDirs(in: scratchDir)
        if swept > 0 { Log.i("removed \(swept) abandoned session folder(s) from \(scratchDir)") }

        let transport = StdioTransport()
        await transport.startWriter()

        // Machine-level warnings go to stderr *and* to the client. Installed here rather than
        // earlier because it needs the transport: stderr alone was never enough, since the
        // desktop client drains it into a sink that in a packaged app goes nowhere a user can
        // read, so a daemon under memory pressure had no way to say so.
        var callbacks = Callbacks()
        callbacks.warningCallback = { warning in
            Log.w("STAR-WARNING \(warning.kind.rawValue) \(warning.severity.rawValue): " +
                  warning.oneLineDescription)
            Task { await transport.sendWarning(warning) }
        }
        await callbacks.installWarningHandler()

        let sessions = SessionManager(scratchRoot: scratchDir)
        let dispatcher = Dispatcher(transport: transport, sessions: sessions)
        await dispatcher.registerAll()

        // The desktop client's DaemonProcess.destroy() calls Process.destroy(), which is
        // SIGTERM — so this is not an edge case, it is what happens every time the Kotlin
        // client quits. Handling it stops each of those normal shutdowns leaving a run marker
        // for the next daemon to report as a crash, and gives in-flight sessions a chance to
        // stop rather than being cut off mid-frame.
        StarShutdown.install(clientName: "stard") { await DeliberateStop.closing(sessions) }

        Log.i("stard: ready (scratch=\(scratchDir)) pid=\(ProcessInfo.processInfo.processIdentifier)")

        // Run the blocking stdin read loop on a DEDICATED thread, not here.
        //
        // AsyncParsableCommand runs `run()` on the MainActor. `readFrame()` does a *synchronous*
        // blocking `read()` on stdin, which — if run on the MainActor executor — blocks it for the
        // entire time we're waiting for the next client frame. That starves every
        // `Task { @MainActor in … }` in StarCore, most importantly `GraphCompletionOp`'s completion:
        // processing finishes (all output written) but the graph never signals "done", so the client
        // waits forever. Reading on a dedicated thread keeps the MainActor free to service that work.
        let (envelopes, received) = AsyncStream<Star_V1_Envelope>.makeStream()
        let dispatching = dispatcher.consume(envelopes)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let reader = Thread {
                _ = readLoop(next: { readFrame() }) { envelope in received.yield(envelope) }
                received.finish()
                cont.resume()
            }
            reader.name = "stard-stdin-reader"
            reader.stackSize = 4 << 20
            reader.start()
        }

        // stdin EOF is the daemon's normal exit — the client closed the pipe. The same stop
        // `Daemon.Shutdown` and SIGTERM run: record it as deliberate, then stop the run in flight and write out pending edits,
        // rather than exiting with a session's last edits unsaved.
        await DeliberateStop.run {
            // What the client already asked for is made first, starting no run (see Dispatcher.drainTurns).
            await dispatching.value
            await dispatcher.drainTurns()
            await DeliberateStop.close(sessions)
        }

        await TaskWaiter.shared.finish()
        await logging.gremlin.finishLogging()
        // Not by returning, which runs the exit handlers under threads still at work (see `quickExit`).
        StarShutdown.quickExit(0)
    }
}

extension Log.Level: @retroactive ExpressibleByArgument {}

/// How `readLoop` ended.
enum ReadLoopEnd: Equatable {
    case eof
    case undecodable
}

/// Reads frames until EOF or a frame that is not an envelope. An undecodable envelope has no
/// usable id, so no error can be sent for it and the caller would wait for ever; like the client,
/// treat it as a desync and end the protocol (the caller then closes sessions and exits, as on EOF).
func readLoop(next: () -> Data?, handle: (Star_V1_Envelope) -> Void) -> ReadLoopEnd {
    while true {
        guard let frameData = next() else {
            Log.i("stard: stdin EOF — exiting")
            return .eof
        }
        guard let envelope = try? Star_V1_Envelope(serializedBytes: frameData) else {
            Log.e("stard: undecodable envelope (\(frameData.count) bytes) — closing the protocol stream")
            return .undecodable
        }
        handle(envelope)
    }
}
