import Foundation
import logging

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import ucrt
import WinSDK
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Writes `message` to stderr, and drops it if nobody can take it.
///
/// The non-throwing `FileHandle.write` raises when the terminal or the pipe is gone, which kills the process inside the write:
/// after closing a terminal mid-run, the first message would end star before it had stopped anything.
public func writeToStderr(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
}

/// Turns an interruption — Ctrl-C, `kill`, a closed terminal, a client shutting the daemon
/// down — into an orderly stop instead of an instant death.
///
/// Three things go wrong without this, and the third is the one that made it urgent:
///
///   1. Queued log lines are lost. `LogGremlin` moves lines to its handlers on a 1ms poll, so
///      whatever is in the queue when the process dies never reaches the file.
///   2. The user is told nothing — in particular not that the run can be resumed, which is
///      the single most useful thing to say to somebody who just interrupted an hour of work.
///   3. The run marker is left behind, and the *next* launch reports the interruption as a
///      crash. That one is self-inflicted: it appeared the moment `RunMarker` landed. It is
///      not hypothetical for the daemon either — the desktop client's `DaemonProcess.destroy()`
///      calls `Process.destroy()`, which is SIGTERM, so every normal quit of the Kotlin client
///      would have accused the daemon of crashing.
///
/// Deliberately *not* the same mechanism as the fatal-signal handler. These signals arrive in
/// a process that is still healthy, so there is no reason to be restricted to
/// async-signal-safe code — `DispatchSource.makeSignalSource` delivers them on a queue,
/// outside handler context, where ordinary Swift is fine. `crash_handler.c` exists because a
/// process that has just segfaulted cannot make that assumption.
public enum StarShutdown {

    /// How long the orderly path gets before it is abandoned.
    ///
    /// There has to be a limit. Cancelling operations and draining the log queue should take
    /// well under a second, but "should" is not good enough for the path a user takes when
    /// they have already decided to stop: an interrupt that does not interrupt is worse than
    /// an abrupt one. The watchdog runs on a plain Dispatch queue rather than as a `Task` on
    /// purpose — if the Swift concurrency pool is what is wedged, a `Task`-based timeout is
    /// wedged with it.
    public static let gracePeriod: TimeInterval = 5

    /// Signals treated as "stop cleanly": Ctrl-C, `kill`, and a closed terminal.
    ///
    /// SIGHUP matters for the cli specifically — closing the terminal window mid-run is an
    /// ordinary thing to do, and it should leave a resumable state and a complete log rather
    /// than a marker that reads as a crash.
    #if !os(Windows)
    static let handledSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP]
    #else
    // no POSIX signals: the console's Ctrl-C and close events are handled instead, and reported as SIGINT
    static let handledSignals: [Int32] = []
    #endif

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        #if !os(Windows)
        var sources: [DispatchSourceSignal] = []
        #else
        var consoleHandlerInstalled = false
        #endif
        var shuttingDown = false
        var hook: (@Sendable () async -> Void)?
        var clientName = "star"
        var quiet = false
    }

    private static let state = State()

    /// How long `install` waits for the signal sources to be registered before it warns and carries on.
    static let registrationLimit: TimeInterval = 5

    /// Begin handling interruptions.
    ///
    /// - Parameters:
    ///   - clientName: what to call this process in the message the user sees.
    ///   - quiet: suppress that message. For the gui, where stderr goes nowhere a user will
    ///     read and the point of installing at all is only to clear the run marker when
    ///     something sends SIGTERM.
    ///   - onShutdown: client-specific work — closing a session, stopping a server. Runs
    ///     inside the grace period, before the log queue is drained.
    ///
    /// Idempotent.
    ///
    /// Returns once every signal source is registered (waiting at most `registrationLimit`), so that a signal sent from
    /// then on is handled.  `activate()` alone does not say so: on Linux libdispatch registers later, on its own thread.
    ///
    /// On Windows this is a console control handler: Ctrl-C, Ctrl-Break, a closed console window, log off and shutdown.
    /// `TerminateProcess` (what `Process.terminate` and Task Manager do) cannot be caught.
    public static func install(clientName: String = "star",
                               quiet: Bool = false,
                               onShutdown: (@Sendable () async -> Void)? = nil)
    {
        #if !os(Windows)
        state.lock.lock()
        defer { state.lock.unlock() }

        state.clientName = clientName
        state.quiet = quiet
        state.hook = onShutdown

        guard state.sources.isEmpty else { return }   // already installed; hook updated above

        let registration = DispatchGroup()
        for signo in handledSignals {
            let source = DispatchSource.makeSignalSource(signal: signo,
                                                         queue: .global(qos: .userInitiated))
            source.setEventHandler { @Sendable in
                StarShutdown.received(signo)
            }
            registration.enter()
            // Runs on the source's queue and takes no lock, so the wait below cannot hold it up.
            source.setRegistrationHandler { @Sendable in
                // A dispatch signal source on Darwin *observes* delivery, it does not replace the disposition, so the
                // default action would end the process before the handler ran.  Only now, so that a signal is never
                // ignored while nothing is observing it: it would be discarded.  Not on Linux, where libdispatch has
                // installed its own handler by now and SIG_IGN would undo it.
                #if canImport(Darwin)
                signal(signo, SIG_IGN)
                #endif
                registration.leave()
            }
            source.activate()
            state.sources.append(source)
        }

        let installed = handledSignals.map(String.init).joined(separator: ", ")
        if registration.wait(timeout: .now() + registrationLimit) == .success {
            Log.i("shutdown handlers installed for \(installed)")
        } else {
            Log.w("shutdown handlers for \(installed) are not registered after \(Int(registrationLimit))s")
        }
        #else
        state.lock.lock()
        defer { state.lock.unlock() }

        state.clientName = clientName
        state.quiet = quiet
        state.hook = onShutdown

        guard !state.consoleHandlerInstalled else { return }
        let handler: PHANDLER_ROUTINE = { event in StarShutdown.consoleEvent(event) }
        state.consoleHandlerInstalled = SetConsoleCtrlHandler(handler, true)
        if state.consoleHandlerInstalled {
            Log.i("console control handler installed")
        } else {
            Log.w("could not install the console control handler")
        }
        #endif
    }

    #if os(Windows)
    /// Runs on a thread Windows makes for the event.
    private static func consoleEvent(_ event: DWORD) -> WindowsBool {
        if event == DWORD(CTRL_C_EVENT) || event == DWORD(CTRL_BREAK_EVENT) {
            received(Int32(SIGINT), grace: gracePeriod)
            return true
        }
        // Close, log off, shutdown: Windows ends the process when this returns, or after about 5s whatever it does. So
        // never return, and give up in time to still clear the marker.
        received(Int32(SIGINT), grace: 3)
        while true { Sleep(1000) }
    }
    #endif

    /// Ends the process after an orderly stop, running no exit handlers and no static destructors.
    ///
    /// `exit` runs them while dispatch queues and the Swift pool still have threads at work (preview pre-warm, ffmpeg
    /// probes), which then use what has just been destroyed: stard died of SIGSEGV inside libdispatch on Linux this way.
    /// So everything that has to be written must have been by the time this is called; only C's stdio buffers are
    /// flushed here.  A build instrumented for coverage (`LLVM_PROFILE_FILE` set) still uses `exit`, because its
    /// profile is written by an exit handler.
    public static func quickExit(_ status: Int32) -> Never {
        // All streams, by nil: the `stdout` and `stderr` globals are mutable vars, an error in Swift 6 on Linux.
        fflush(nil)
        if runsExitHandlers(environment: ProcessInfo.processInfo.environment) { exit(status) }
        _exit(status)
    }

    static func runsExitHandlers(environment: [String: String]) -> Bool {
        environment["LLVM_PROFILE_FILE"] != nil
    }

    /// Whether an orderly shutdown is under way. Long-running work can poll this to bail out
    /// early rather than being cut off by the watchdog.
    public static var isShuttingDown: Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.shuttingDown
    }

    /// The orderly stop for output nobody is reading any more, for a client that ignores SIGPIPE (the cli): the same path as a
    /// signal, ending with SIGPIPE's exit status.  Does nothing while a stop is already under way, so that it is never taken for
    /// a second interrupt.  A no-op on Windows.
    public static func stopForClosedOutput() {
        #if !os(Windows)
        guard !isShuttingDown else { return }
        received(SIGPIPE)
        #endif
    }

    private static func name(of signo: Int32) -> String {
        #if !os(Windows)
        switch signo {
        case SIGINT:  return "SIGINT"
        case SIGTERM: return "SIGTERM"
        case SIGHUP:  return "SIGHUP"
        case SIGPIPE: return "SIGPIPE"
        default:      return "signal \(signo)"
        }
        #else
        return signo == Int32(SIGINT) ? "Ctrl-C" : "signal \(signo)"
        #endif
    }

    /// Straight to fd 2 rather than through `Log`, because at this point the log queue is
    /// about to be drained and shut down, and this is the one message that must not be lost
    /// to it.
    private static func tell(_ message: String) {
        writeToStderr(message)
    }

    private static func received(_ signo: Int32, grace: TimeInterval = gracePeriod) {
        state.lock.lock()
        let alreadyStopping = state.shuttingDown
        state.shuttingDown = true
        let clientName = state.clientName
        let quiet = state.quiet
        let hook = state.hook
        state.lock.unlock()

        // Second interrupt: the user has asked twice, so stop asking them to wait. `_exit`
        // rather than `exit` — no atexit handlers, no flushing, no chance of blocking on
        // whatever the first attempt is stuck on.
        if alreadyStopping {
            if !quiet { tell("\n\(clientName): stopping now.\n") }
            // Still a deliberate stop, so still not a crash. `_exit` skips everything the
            // orderly path would have done, including clearing the marker — and leaving it
            // behind would have the next launch report the user's own second Ctrl-C as an
            // unexpected stop, which is precisely the noise this whole file exists to remove.
            // The synchronous variant, because there is no awaiting an actor from here.
            RunMarkerStore.finishWithoutWaiting()
            FFmpegProcesses.terminateAllNow()
            FFmpegProcesses.terminateAllNow()
            _exit(128 + signo)
        }

        if !quiet {
            tell("\n\(clientName): interrupted (\(name(of: signo))), stopping. " +
                 "Press Ctrl-C again to stop immediately.\n")
        }

        // The backstop, armed before any of the work below is attempted.
        DispatchQueue.global(qos: .userInitiated)
          .asyncAfter(deadline: .now() + grace) {
            tell("\(clientName): shutdown took too long, exiting.\n")
            // Same reasoning as the second-interrupt path: the orderly clear never got to
            // run, but this was still an interruption and not a crash.
            RunMarkerStore.finishWithoutWaiting()
            FFmpegProcesses.terminateAllNow()
            _exit(128 + signo)
        }

        Task {
            await performShutdown(signo: signo, clientName: clientName, quiet: quiet, hook: hook)
        }
    }

    private static func performShutdown(signo: Int32,
                                        clientName: String,
                                        quiet: Bool,
                                        hook: (@Sendable () async -> Void)?) async
    {
        // Stop new work first, so everything after this is racing less. Operations already
        // running are not interrupted — `cancelAllOperations` only unqueues what has not
        // started and asks the rest to notice — which is fine: output frames are written to a
        // temp file and atomically renamed, so an operation cut off mid-write cannot leave a
        // half-written frame behind.
        await frameGraphBuilder.cancelAllOperations()

        await hook?()

        // Whatever ffmpeg is still running (extraction, a render) must not outlive us.
        FFmpegProcesses.terminateAllNow()

        // Say how to pick up where this left off, while the user is still looking at the
        // terminal they just pressed Ctrl-C in.
        let marker = await RunMarkerStore.shared.current()
        if !quiet, let resume = marker?.resumeConfigPath {
            tell("\(clientName): resume this run with:\n  star \(resume)\n")
        }

        // An interruption is not a crash. Clearing the marker is what stops the next launch
        // reporting it as one.
        await RunMarkerStore.shared.finish()

        Log.i("\(clientName) interrupted by \(name(of: signo)), shutting down")
        await logging.gremlin.finishLogging()

        quickExit(128 + signo)
    }
}
