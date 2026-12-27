import Foundation
import StarCore
import StarCppBridge
import StarDaemonMessages
import logging

// Manages the [sessionId: Session] registry for the daemon.
actor SessionManager {
    private var sessions: [String: Session] = [:]
    let scratchRoot: String

    init(scratchRoot: String) {
        self.scratchRoot = scratchRoot
    }

    func add(session: Session) {
        sessions[session.sessionID] = session

        // Tell the run marker what this daemon is working on, so a daemon that gets killed
        // leaves behind a report that names the sequence rather than just a pid.
        //
        // Here rather than in the handlers because all three open paths (sequence, config,
        // video) funnel through this one call, and describing the run in three places is
        // three places to forget.
        Task {
            // Same reasoning as the gui: one daemon serves many sessions, and the output
            // write warning only fires once per run unless it is re-armed here.
            await OutputWriteFailures.shared.reset()
            await UnalignedFrames.shared.reset()
            GPUMergeRun.start()

            let config = await session.configManager.config()
            // The file this session actually writes: where a restart of a killed run has to resume from.
            await RunMarkerStore.shared.update(
              frameCount: await session.frameCount,
              resumeConfigPath: session.configJsonPath,
              imageWidth: config.imageWidth,
              imageHeight: config.imageHeight,
              imageBytesPerPixel: config.imageBytesPerPixel,
              gpuMergeEnabled: GPUCapability.mergeWillUseGPU(requested: config.useGPUForMerge)
            )
            await RunMarkerStore.shared.describe(
              sequenceName: config.imageSequenceDirname,
              sequencePath: config.imageSequencePath
            )
        }
    }

    func get(id: String) -> Session? {
        sessions[id]
    }

    func remove(id: String) {
        sessions.removeValue(forKey: id)
    }

    var all: [Session] { Array(sessions.values) }

    // Generate a unique session id.
    func newSessionID() -> String {
        UUID().uuidString
    }

    // Scratch directory for a session.
    func scratchDir(for sessionID: String) -> String {
        "\(scratchRoot)/\(sessionID)"
    }

    /// Remove session folders under `root` that a daemon left behind when it was killed.  Only
    /// direct children named like a UUID are considered (`logs/` is never touched).  Kept: a folder
    /// whose `.stard-pid` names a live process other than this one, and one holding `output`
    /// (a session that wrote its output into scratch).  Returns how many were removed.
    @discardableResult
    static func sweepStaleSessionDirs(in root: String,
                                      isAlive: (Int32) -> Bool = StaleTempFiles.processIsAlive) -> Int {
        let fm = FileManager.default
        let me = ProcessInfo.processInfo.processIdentifier
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            guard UUID(uuidString: name) != nil else { continue }
            let dir = "\(root)/\(name)"
            if let text = try? String(contentsOfFile: "\(dir)/\(Session.scratchOwnerFileName)", encoding: .utf8),
               let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
               pid != me, isAlive(pid) {
                continue
            }
            if fm.fileExists(atPath: "\(dir)/output") { continue }
            if (try? fm.removeItem(atPath: dir)) != nil { removed += 1 }
        }
        return removed
    }
}
