import XCTest
@testable import StarCore

/// `StarShutdown` turns an interruption into an orderly stop.  Most of it can only be
/// exercised by actually signalling a process — `performShutdown` ends in `exit`, so it cannot
/// be called from a test at all — and that end-to-end behaviour is verified by signalling the
/// real `star` binary rather than from here.
///
/// What is worth testing in-process is the part that is pure decision-making, plus the
/// invariant that installing must never be the thing that breaks a client: it happens during
/// startup in all three, and a throw or a hang there would take down every run.
final class StarShutdownTests: XCTestCase {

    /// Which signals count as "stop cleanly".
    ///
    /// Pinned because the set is a judgement, not an obvious default, and each one is here for
    /// a stated reason: SIGINT is Ctrl-C, SIGTERM is `kill` and — the case that made this
    /// urgent — the desktop client's `Process.destroy()`, and SIGHUP is a closed terminal
    /// window, which is an ordinary way to abandon a long cli run.
    ///
    /// Notably absent: SIGQUIT, which conventionally means "dump core", so honouring it as a
    /// clean stop would take away the one thing its user wanted.
    func testTheHandledSignalsAreTheThreeCleanStopSignals() throws {
        #if os(Windows)
        throw XCTSkip("no signals on Windows")
        #else
        XCTAssertEqual(Set(StarShutdown.handledSignals), [SIGINT, SIGTERM, SIGHUP])
        XCTAssertFalse(StarShutdown.handledSignals.contains(SIGQUIT),
                       "SIGQUIT asks for a core dump; treating it as a clean stop discards it")
        // These belong to the crash handler, which reports them and re-raises. Treating any of
        // them as a clean stop would swallow a crash.
        XCTAssertFalse(StarShutdown.handledSignals.contains(SIGSEGV))
        XCTAssertFalse(StarShutdown.handledSignals.contains(SIGABRT))
        #endif
    }

    /// The two signal mechanisms must not overlap: whatever `StarShutdown` claims, the crash
    /// handler does not, and vice versa. An overlap would mean one silently replacing the
    /// other's disposition depending on install order — a crash reported as a clean stop, or
    /// a Ctrl-C reported as a crash.
    func testTheCleanStopSignalsDoNotOverlapTheFatalOnes() throws {
        #if os(Windows)
        throw XCTSkip("no signals on Windows")
        #else
        let fatal: Set<Int32> = [SIGSEGV, SIGILL, SIGFPE, SIGABRT, SIGBUS, SIGTRAP]
        XCTAssertTrue(Set(StarShutdown.handledSignals).isDisjoint(with: fatal))
        #endif
    }

    /// Installing is done during startup in all three clients, so it has to be safe to call
    /// more than once and safe to call when nothing else has been set up yet.
    func testInstallingIsIdempotentAndDoesNotThrow() {
        StarShutdown.install(clientName: "test", quiet: true)
        StarShutdown.install(clientName: "test", quiet: true)
        StarShutdown.install(clientName: "test", quiet: true)
        // Nothing is shutting down just because handlers exist.
        XCTAssertFalse(StarShutdown.isShuttingDown)
    }

    /// `install` must not return before the sources are registered: a signal sent in between was discarded, and stard kept
    /// running.  The disposition shows it: SIG_IGN on Darwin is set on registration, and on Linux libdispatch puts its own
    /// handler in place as it registers.  No signal is sent, which would end the test process.
    func testEverySignalIsObservedWhenInstallReturns() throws {
        #if os(Windows)
        throw XCTSkip("no signals on Windows")
        #else
        StarShutdown.install(clientName: "test", quiet: true)
        for signo in StarShutdown.handledSignals {
            var action = sigaction()
            XCTAssertEqual(sigaction(signo, nil, &action), 0)
            // SIG_DFL is 0 (nil) and SIG_IGN is 1.
            #if canImport(Darwin)
            let handler = unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self)
            XCTAssertEqual(handler, 1, "signal \(signo) is not ignored")
            #else
            let handler = unsafeBitCast(action.__sigaction_handler.sa_handler, to: Int.self)
            XCTAssertNotEqual(handler, 0, "signal \(signo) still has its default action")
            XCTAssertNotEqual(handler, 1, "signal \(signo) is ignored")
            #endif
        }
        #endif
    }

    /// The watchdog is the difference between an interrupt that always works and one that
    /// works most of the time.  It has to be long enough that the ordinary path (cancel
    /// operations, drain the log queue) finishes first, and short enough that a user who has
    /// pressed Ctrl-C is not left wondering.
    func testTheGracePeriodIsShortButNotInstant() {
        XCTAssertGreaterThanOrEqual(StarShutdown.gracePeriod, 1)
        XCTAssertLessThanOrEqual(StarShutdown.gracePeriod, 15)
    }

    /// Every way out kills the live ffmpegs: the orderly path and both `_exit`s.
    func testEveryExitPathKillsFFmpeg() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/StarCore/StarShutdown.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let call = "FFmpegProcesses.terminateAllNow()"
        let lines = source.components(separatedBy: "\n")
        let exits = lines.indices.filter { lines[$0].contains("_exit(128 + signo)") }
        XCTAssertEqual(exits.count, 2)
        for i in exits {
            XCTAssertTrue(lines[max(0, i - 1)].contains(call), "no kill-all right before the _exit at line \(i + 1)")
        }
        let perform = try XCTUnwrap(source.range(of: "private static func performShutdown"))
        let tail = String(source[perform.upperBound...])
        let kill = try XCTUnwrap(tail.range(of: call), "performShutdown does not kill ffmpeg")
        let hook = try XCTUnwrap(tail.range(of: "await hook?()"))
        let exit = try XCTUnwrap(tail.range(of: "quickExit(128 + signo)"))
        XCTAssertTrue(hook.upperBound <= kill.lowerBound && kill.upperBound <= exit.lowerBound)
    }

    func testOnlyACoverageBuildRunsTheExitHandlers() {
        XCTAssertFalse(StarShutdown.runsExitHandlers(environment: [:]))
        XCTAssertFalse(StarShutdown.runsExitHandlers(environment: ["HOME": "/home/x"]))
        XCTAssertTrue(StarShutdown.runsExitHandlers(environment: ["LLVM_PROFILE_FILE": "star-%p.profraw"]))
    }

    /// A plain `exit` runs the exit handlers while other threads work, which crashed stard on Linux.  The race cannot be
    /// forced, so this checks that no way out of an orderly stop takes it.
    func testNoOrderlyStopRunsTheExitHandlers() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plain = try NSRegularExpression(pattern: #"(?<![_A-Za-z0-9])exit\("#)
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let shutdown = try source("StarCore/Sources/StarCore/StarShutdown.swift")
        let perform = try XCTUnwrap(shutdown.range(of: "private static func performShutdown"))
        for (name, text) in [("performShutdown", String(shutdown[perform.upperBound...])),
                             ("Stard.swift", try source("daemon/Sources/stard/Stard.swift")),
                             ("DaemonHandlers.swift", try source("daemon/Sources/stard/handlers/DaemonHandlers.swift"))] {
            let code = text.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            XCTAssertEqual(plain.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code)), 0,
                           "\(name) calls exit(); use StarShutdown.quickExit")
            XCTAssertTrue(code.contains("quickExit("), "\(name) does not end with quickExit")
        }
    }

    /// The non-throwing `write` raises once the terminal is gone, so neither this file nor the cli may use it on stderr.
    /// The behaviour itself is `ClosedOutputTests` in the cli, which closes a pty under a running `star`.
    func testNoStderrWriteCanRaise() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let raising = try NSRegularExpression(pattern: #"standardError\s*\.write\(\s*(?!contentsOf:)"#)
        for path in ["StarCore/Sources/StarCore/StarShutdown.swift", "cli/Sources/star/StarCli.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            let found = raising.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source))
            XCTAssertEqual(found, 0, "\(path) writes to stderr with a write that raises; use writeToStderr")
        }
    }
}
