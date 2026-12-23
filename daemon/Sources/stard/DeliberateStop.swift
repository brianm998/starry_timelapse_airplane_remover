import Foundation
import StarCore

/// A stop somebody asked for: `Daemon.Shutdown`, stdin EOF or a signal.
enum DeliberateStop {

    /// Clear the run marker and kill the ffmpegs. Before anything that can block: what follows can outlast what the client waits
    /// before it kills the daemon, and a marker still there then has the next launch report the user's own quit as a crash.
    /// A crash after this is still reported, from the note the signal handler leaves.
    static func record(markers: RunMarkerStore = .shared,
                       killFFmpegs: @Sendable () -> Void = { FFmpegProcesses.terminateAllNow() }) async {
        await markers.finish()
        killFFmpegs()
    }

    /// `record`, then drain.
    static func run(markers: RunMarkerStore = .shared,
                    killFFmpegs: @Sendable () -> Void = { FFmpegProcesses.terminateAllNow() },
                    drain: @Sendable () async -> Void) async {
        await record(markers: markers, killFFmpegs: killFFmpegs)
        await drain()
        // Again, for whatever the drain itself started.
        killFFmpegs()
    }

    /// Close every open session: each stops its run and writes out pending edits.
    static func close(_ sessions: SessionManager) async {
        for session in await sessions.all {
            await session.close()
        }
    }

    /// `run`, draining every open session.
    static func closing(_ sessions: SessionManager) async {
        await run { await close(sessions) }
    }
}
