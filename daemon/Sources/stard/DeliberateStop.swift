import Foundation
import StarCore

/// A stop somebody asked for: `Daemon.Shutdown`, stdin EOF or a signal.
enum DeliberateStop {

    /// Clear the run marker and kill the ffmpegs, then drain. In that order because the drain can outlast what the client waits
    /// before it kills the daemon, and a marker still there then has the next launch report the user's own quit as a crash.
    /// A crash during the drain is still reported, from the note the signal handler leaves.
    static func run(markers: RunMarkerStore = .shared,
                    killFFmpegs: @Sendable () -> Void = { FFmpegProcesses.terminateAllNow() },
                    drain: @Sendable () async -> Void) async {
        await markers.finish()
        killFFmpegs()
        await drain()
        // Again, for whatever the drain itself started.
        killFFmpegs()
    }

    /// `run`, draining every open session: each stops its run and writes out pending edits.
    static func closing(_ sessions: SessionManager) async {
        await run {
            for session in await sessions.all {
                await session.close()
            }
        }
    }
}
