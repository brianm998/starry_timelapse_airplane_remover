#if canImport(Darwin)
import Darwin
import XCTest

/// A run whose terminal or pipe goes away stops in the orderly way: its ffmpeg is killed and its run marker cleared.
///
/// Both hold frame 1 back, so the run is still under way when its output is taken from it.
final class ClosedOutputTests: XCTestCase {

    /// Closing a terminal window: the pty goes, and SIGHUP follows.  star's first message used to raise inside the write,
    /// before anything had been stopped.
    func testClosingTheTerminalReachesTheEndOfTheShutdownPath() throws {
        let run = try LingeringFFmpegRun(heldFrom: 1)
        defer { run.cleanUp() }

        let master = posix_openpt(O_RDWR | O_NOCTTY)
        XCTAssertGreaterThanOrEqual(master, 0)
        XCTAssertEqual(grantpt(master), 0)
        XCTAssertEqual(unlockpt(master), 0)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        let slave = open(try XCTUnwrap(ptsname(master).map { String(cString: $0) }), O_RDWR | O_NOCTTY)
        XCTAssertGreaterThanOrEqual(slave, 0)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        run.process.arguments = run.arguments()
        run.process.standardInput = terminal
        run.process.standardOutput = terminal
        run.process.standardError = terminal
        try run.process.run()
        close(slave)

        // read what star prints as it goes, so that it never blocks on a full terminal
        var buffer = [UInt8](repeating: 0, count: 4096)
        let underWay = run.waitUntil(120) {
            while read(master, &buffer, buffer.count) > 0 {}
            return run.isUnderWay
        }
        close(master)
        XCTAssertTrue(underWay, "the run never got under way")
        kill(run.process.processIdentifier, SIGHUP)

        XCTAssertTrue(run.waitUntil(30) { !run.process.isRunning }, "star did not stop")
        XCTAssertEqual(run.process.terminationReason, .exit, "star crashed instead of stopping")
        XCTAssertEqual(run.process.terminationStatus, 128 + SIGHUP)
        XCTAssertEqual(run.markerTexts, [], "the run marker was left behind")
        XCTAssertTrue(run.ffmpegsAreGone(), "ffmpeg outlived star")
    }

    /// `star ... | head`: the reader leaves, and the run must neither die where it stands nor carry on for nobody.
    func testAPipeThatLosesItsReaderStopsTheRun() throws {
        let run = try LingeringFFmpegRun(heldFrom: 1)
        defer { run.cleanUp() }

        let output = Pipe()
        _ = fcntl(output.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
        run.process.arguments = run.arguments()
        run.process.standardOutput = output
        run.process.standardError = FileHandle.nullDevice
        try run.process.run()
        try output.fileHandleForWriting.close()

        let reader = output.fileHandleForReading.fileDescriptor
        _ = fcntl(reader, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let underWay = run.waitUntil(120) {
            while read(reader, &buffer, buffer.count) > 0 {}
            return run.isUnderWay
        }
        try output.fileHandleForReading.close()
        XCTAssertTrue(underWay, "the run never got under way")

        XCTAssertTrue(run.waitUntil(30) { !run.process.isRunning }, "star ran on with nobody reading it")
        XCTAssertEqual(run.process.terminationReason, .exit)
        XCTAssertEqual(run.process.terminationStatus, 128 + SIGPIPE)
        XCTAssertEqual(run.markerTexts, [], "the run marker was left behind")
        XCTAssertTrue(run.ffmpegsAreGone(), "ffmpeg outlived star")
    }
}
#endif
