#if canImport(Darwin)
import Darwin
import XCTest
@testable import star

/// A run whose terminal or pipe goes away stops in the orderly way: its ffmpeg is killed and its run marker cleared.
///
/// The two whole runs hold frame 1 back, so the run is still under way when its output is taken from it.
final class ClosedOutputTests: XCTestCase {

    /// The watch itself: one call when the reader goes, and the timer cancels itself.
    func testAPipeThatLosesItsReaderCallsOnCloseOnceAndCancelsTheWatch() throws {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&ends), 0)
        defer { close(ends[1]) }

        let closed = expectation(description: "onClose")
        let watch = watchForClosedOutput(ends[1]) { closed.fulfill() }
        defer { watch?.cancel() }
        let timer = try XCTUnwrap(watch)
        close(ends[0])

        wait(for: [closed], timeout: 10)
        // two more ticks of the timer, for a second call to show up in
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertTrue(timer.isCancelled)
    }

    func testOnlyAPipeIsWatched() throws {
        let null = open("/dev/null", O_WRONLY)
        XCTAssertGreaterThanOrEqual(null, 0)
        defer { close(null) }
        XCTAssertNil(watchForClosedOutput(null) {})
    }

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
