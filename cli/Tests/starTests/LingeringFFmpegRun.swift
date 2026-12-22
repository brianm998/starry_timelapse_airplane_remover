#if canImport(Darwin)
import Darwin
import XCTest
import StarCore

/// The built `star` on a small video, with an ffmpeg whose background extraction never ends.
///
/// `ffmpeg` in `STAR_FFMPEG_DIR` is a script: the extraction runs the real one and then stays, ignoring SIGTERM, as a decode of
/// a big video does; every other call is the real ffmpeg.  The `.hold` seam of `VideoFrameSource` keeps the frames from 20 on
/// out of the frames folder, so the extraction is never complete and star never has a reason of its own to stop it.
final class LingeringFFmpegRun {
    private let fm = FileManager.default
    let root: URL
    let video: URL
    private let pidFile: URL
    private let markers: URL
    let process = Process()

    /// `heldFrom`: the first frame that never arrives.
    init(heldFrom: Int = 20) throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg/ffprobe unavailable")
        root = fm.temporaryDirectory.appendingPathComponent("LingeringFFmpeg-\(UUID().uuidString)")
        video = root.appendingPathComponent("clip.mp4")
        pidFile = root.appendingPathComponent("ffmpeg.pid")
        markers = root.appendingPathComponent("markers")
        let tools = root.appendingPathComponent("tools")
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)

        let make = Process()
        make.executableURL = URL(fileURLWithPath: ToolPaths.ffmpeg)
        make.arguments = ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=10",
                          "-t", "3", "-c:v", "libx264", "-pix_fmt", "yuv420p", video.path]
        try make.run()
        make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)
        try Data("\(heldFrom)".utf8).write(to: URL(fileURLWithPath: video.path + ".hold"))

        let fake = tools.appendingPathComponent("ffmpeg")
        try """
        #!/bin/sh
        case " $* " in
          *" -atomic_writing "*)
            echo $$ >> '\(pidFile.path)'
            '\(ToolPaths.ffmpeg)' "$@" || exit 1
            trap '' TERM
            exec sleep 120 >/dev/null 2>&1 ;;
        esac
        exec '\(ToolPaths.ffmpeg)' "$@"

        """.write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try fm.createSymbolicLink(atPath: tools.appendingPathComponent("ffprobe").path, withDestinationPath: ToolPaths.ffprobe)

        var environment = ProcessInfo.processInfo.environment
        environment["STAR_FFMPEG_DIR"] = tools.path
        environment["STAR_RUN_MARKER_DIR"] = markers.path
        environment["STAR_USE_GPU_FOR_MERGE"] = "0"
        process.environment = environment
        process.executableURL = Bundle(for: LingeringFFmpegRun.self).bundleURL.deletingLastPathComponent()
          .appendingPathComponent("star")
    }

    func arguments(_ more: [String] = []) -> [String] {
        ["--language", "en", "--no-use-gpu", "--no-horizon", "--last-frame", "1", "--extract-in-background",
         "--extraction-jump-workers", "0", "--extraction-long-gop-jump-workers", "0"] + more + [video.path]
    }

    /// Runs star to its end with its output in a file (a pipe would be held open by an ffmpeg that was left behind).
    func runToEnd(_ more: [String] = []) throws -> (status: Int32, log: String) {
        let log = root.appendingPathComponent("star.log")
        XCTAssertTrue(fm.createFile(atPath: log.path, contents: nil))
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        // A debug log in a file, so what star prints is what it would print without it; in a home of its own, not the user's.
        let documents = root.appendingPathComponent("home/Documents")
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        process.environment?["CFFIXED_USER_HOME"] = documents.deletingLastPathComponent().path
        process.arguments = ["--file-log-level", "debug"] + arguments(more)
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        let finished = waitUntil(180) { !process.isRunning }
        let text = String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self)
        // a run that hangs says where before it is killed
        if !finished {
            let debugLog = ((try? fm.contentsOfDirectory(atPath: documents.path)) ?? [])
              .compactMap { try? String(contentsOf: documents.appendingPathComponent($0), encoding: .utf8) }
              .joined()
              .split(separator: "\n").suffix(150).joined(separator: "\n")
            XCTFail("star did not finish\n\(debugLog)\n\(sample())")
        }
        return (process.isRunning ? -1 : process.terminationStatus, text)
    }

    /// Where star's threads are, from `/usr/bin/sample`.
    private func sample() -> String {
        let file = root.appendingPathComponent("sample.txt")
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(process.processIdentifier)", "2", "-file", file.path]
        sampler.standardOutput = FileHandle.nullDevice
        sampler.standardError = FileHandle.nullDevice
        do { try sampler.run() } catch { return "no sample: \(error)" }
        sampler.waitUntilExit()
        return String(((try? String(contentsOf: file, encoding: .utf8)) ?? "no sample").prefix(30_000))
    }

    /// The fake extraction ffmpegs that have started.
    var ffmpegPids: [pid_t] {
        ((try? String(contentsOf: pidFile, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }

    /// Whether every extraction ffmpeg is gone, allowing a moment for the killed ones to be reaped.
    func ffmpegsAreGone() -> Bool {
        waitUntil(10) { ffmpegPids.allSatisfy { kill($0, 0) != 0 } }
    }

    /// The run markers star has on disk.
    var markerTexts: [String] {
        ((try? fm.contentsOfDirectory(atPath: markers.path)) ?? [])
          .filter { $0.hasSuffix(".json") }
          .compactMap { try? String(contentsOf: markers.appendingPathComponent($0), encoding: .utf8) }
    }

    /// Whether star is in the middle of a run that knows how to be resumed.
    var isUnderWay: Bool { markerTexts.contains { $0.contains("resumeConfigPath") } && !ffmpegPids.isEmpty }

    func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            usleep(50_000)
        }
        return true
    }

    func cleanUp() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        for pid in ffmpegPids { kill(pid, SIGKILL) }
        try? fm.removeItem(at: root)
    }
}
#endif
