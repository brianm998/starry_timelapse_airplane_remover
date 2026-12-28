import Foundation
import XCTest
@testable import StarCore

/// How `FFmpegRun` reads what ffmpeg prints, with a shell script standing in for ffmpeg.
final class FFmpegRunOutputTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        #if os(Windows)
        throw XCTSkip("shell-script stand-in for ffmpeg")
        #endif
        dir = NSTemporaryDirectory() + "ffmpeg-output-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) }
    }

    private func run(_ body: String, progress: @escaping ProgressCallback = { _, _, _ in }) throws -> FFmpegRun {
        let script = "\(dir)/ffmpeg"
        try "#!/bin/sh\n\(body)\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        return try FFmpegRun(arguments: [], totalFrames: nil, ffmpegPath: script,
                             outputFolder: dir, progress: progress)
    }

    private func wait(upTo seconds: TimeInterval = 10, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testProgressArrivesWhileFFmpegRunsAndAllOfItByTheTimeFinishReturns() async throws {
        let frames = LockedBox<[Int]>([])
        let go = "\(dir)/go"
        let run = try run("""
            echo 'frame= 1' >&2
            while [ ! -f '\(go)' ]; do sleep 0.05; done
            echo 'frame= 2' >&2
            """) { frame, _, _ in frames.withValue { $0.append(frame) } }
        defer { run.killNow() }

        await wait { !frames.get().isEmpty }
        XCTAssertEqual(frames.get(), [1])
        XCTAssertTrue(run.process.isRunning)

        XCTAssertTrue(FileManager.default.createFile(atPath: go, contents: nil))
        await run.exit()
        try run.finish()
        XCTAssertEqual(frames.get(), [1, 2])
    }

    func testAllOfALargeStderrReachesTheErrorOfAFailedRun() async throws {
        // Far more than a pipe holds, so it is only all read if it is read as it comes.
        let run = try run("""
            i=0
            while [ $i -lt 3000 ]; do
              echo 'a line of chatter from ffmpeg, number '$i >&2
              i=$((i + 1))
            done
            printf '[error] the unterminated last line' >&2
            exit 1
            """)
        defer { run.killNow() }
        await run.exit()

        XCTAssertThrowsError(try run.finish()) { error in
            let stderr = (error as NSError).userInfo["stderr"] as? String ?? ""
            XCTAssertTrue(stderr.contains("number 2999\n"), "lost the end of the chatter")
            XCTAssertTrue(stderr.hasSuffix("[error] the unterminated last line"))
        }
        XCTAssertTrue(run.reportedErrors)
    }

    func testFinishDoesNotHangWhenAGrandchildHoldsStderrOpen() async throws {
        let pidFile = "\(dir)/pid"
        let run = try run("""
            sleep 30 >/dev/null &
            echo $! > '\(pidFile)'
            """)
        defer {
            if let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
               let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                #if !os(Windows)
                kill(pid, SIGKILL)
                #endif
            }
        }
        // (On Linux this waits for the grandchild too, see `exitStatus` in ShellOut.swift, so only `finish()` is timed.)
        await run.exit()

        let start = Date()
        try run.finish()
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testClosePipeClosesTheReadEndAndStopsTheCallbacks() async throws {
        let calls = LockedBox(0)
        let broken = "\(dir)/broken"
        // SIGPIPE ignored, so a write to a pipe with no reader fails instead of killing the shell.
        let run = try run("""
            trap '' PIPE
            while echo 'frame= 1' >&2; do sleep 0.05; done
            touch '\(broken)'
            """) { _, _, _ in calls.withValue { $0 += 1 } }
        defer { run.killNow() }
        await wait { calls.get() > 0 }
        XCTAssertGreaterThan(calls.get(), 0)

        run.closePipe()
        let atClose = calls.get()
        await wait { FileManager.default.fileExists(atPath: broken) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken), "the read end is still open")
        XCTAssertEqual(calls.get(), atClose)
    }
}
