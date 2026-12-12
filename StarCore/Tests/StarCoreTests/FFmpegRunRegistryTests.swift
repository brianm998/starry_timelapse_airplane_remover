import XCTest
@testable import StarCore

/// `FFmpegRun.killAllLive()`: a process-wide kill for every live ffmpeg, whatever started it.
final class FFmpegRunRegistryTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        #if os(Windows)
        throw XCTSkip("shell-script stand-in for ffmpeg")
        #endif
        dir = NSTemporaryDirectory() + "ffmpeg-registry-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        FFmpegRun.resetAfterTerminateForTesting()
        if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) }
    }

    /// An "ffmpeg" that ignores SIGTERM and never exits by itself.
    private func stubbornRun() throws -> FFmpegRun {
        let script = "\(dir)/ffmpeg"
        try "#!/bin/sh\ntrap '' TERM\nwhile :; do sleep 0.1; done\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        return try FFmpegRun(arguments: [], totalFrames: nil, ffmpegPath: script,
                             outputFolder: dir, progress: { _, _, _ in })
    }

    private func waitUntilDead(_ run: FFmpegRun, within seconds: TimeInterval = 1) async {
        let deadline = Date().addingTimeInterval(seconds)
        while run.process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func assertKilled(_ run: FFmpegRun, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(run.process.isRunning, "still running", file: file, line: line)
        XCTAssertEqual(run.process.terminationReason, .uncaughtSignal, file: file, line: line)
        XCTAssertEqual(run.process.terminationStatus, SIGKILL, file: file, line: line)
    }

    func testKillAllLiveKillsARunThatIgnoresSIGTERM() async throws {
        let run = try stubbornRun()
        defer { run.killNow() }
        try await Task.sleep(nanoseconds: 200_000_000)   // let the shell install its trap
        FFmpegRun.killAllLive()
        await waitUntilDead(run)
        assertKilled(run)
    }

    func testARunStartedAfterTheKillIsKilledAtOnce() async throws {
        FFmpegRun.killAllLive()
        let run = try stubbornRun()
        defer { run.killNow() }
        await waitUntilDead(run)
        assertKilled(run)
    }
}
