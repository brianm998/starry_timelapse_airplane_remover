// Windows only: what star leaves behind when a process there crashes or is interrupted, so that the next start reports
// the one and not the other.  StarCore's own tests are not built on Windows, so these live here.
#if os(Windows)
import XCTest
@testable import StarCore

final class WindowsCrashReportTests: XCTestCase {

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
          .appendingPathComponent("windows-crash-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// `StarWindowsProbe`, built by `swift test` beside stard.
    private func probe(_ mode: String) throws -> Process {
        let path = URL(fileURLWithPath: builtStardPath).deletingLastPathComponent()
          .appendingPathComponent("StarWindowsProbe.exe").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "no probe at \(path)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = [mode, directory.path]
        var environment = ProcessInfo.processInfo.environment
        environment["STAR_RUN_MARKER_DIR"] = directory.path
        process.environment = environment
        try process.run()
        return process
    }

    private func waitForExit(_ process: Process) {
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning {
            process.terminate()
            XCTFail("the probe did not end")
        }
        process.waitUntilExit()
    }

    func testAFinishedProcessReadsAsDeadAndThisOneAsAlive() throws {
        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe")
        finished.arguments = ["/c", "exit"]
        try finished.run()
        finished.waitUntilExit()
        // `finished` still holds a handle to it, so it can still be opened
        XCTAssertFalse(RunMarkerStore.processIsAlive(pid: finished.processIdentifier))

        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertTrue(RunMarkerStore.processIsAlive(pid: own))
        XCTAssertTrue(RunMarkerStore.processIsAlive(pid: own, startedBefore: Date()))
        XCTAssertFalse(RunMarkerStore.processIsAlive(pid: own, startedBefore: Date(timeIntervalSince1970: 0)),
                       "a process younger than the marker has only reused its id")
        XCTAssertFalse(RunMarkerStore.processIsAlive(pid: 0))
    }

    func testACrashOnASecondThreadLeavesANoteNamingIt() throws {
        let process = try probe("crash")
        waitForExit(process)

        let note = directory.appendingPathComponent(
          StarCrashHandler.noteFileName(pid: process.processIdentifier))
        let text = try String(contentsOf: note, encoding: .utf8)
        XCTAssertEqual(text, "SIGSEGV\n", "exit status \(process.terminationStatus)")
    }

    func testCtrlCLeavesNoRunMarker() throws {
        let process = try probe("interrupt")
        waitForExit(process)

        let before = try String(contentsOf: directory.appendingPathComponent("markers-before"), encoding: .utf8)
        XCTAssertEqual(before, "1", "the probe had no marker to clear")
        XCTAssertEqual(process.terminationStatus, 130)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(left.contains { $0.hasSuffix(".json") }, "\(left)")
    }
}
#endif
