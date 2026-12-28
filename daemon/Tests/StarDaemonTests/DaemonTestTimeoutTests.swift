import XCTest
import Foundation

/// A `swift test` run must not be able to hang on a wait that never ends (ticket #209).  Each test
/// here runs the wait that used to be unbounded and checks it gives up, quickly, with a message.
final class DaemonTestTimeoutTests: XCTestCase {

    func test_a_never_completing_wait_fails_within_its_bound() async throws {
        // 1. A daemon that says nothing and stays up: the call must give up at the idle timeout.
        let silent = try DaemonProcess(binaryPath: "/bin/sleep", scratchDir: "", arguments: ["600"], idleTimeout: 1)
        defer { silent.terminate() }
        let start = Date()
        let result = await silent.rawCall(id: 1, method: "Daemon.Hello", payload: Data())
        guard case .error(let message, _) = result else { return XCTFail("a silent daemon answered: \(result)") }
        XCTAssertTrue(message.contains("timed out"), "the failure says why: \(message)")
        XCTAssertTrue(message.contains("Daemon.Hello"), "and what it was waiting for: \(message)")
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertTrue(silent.waitUntilTerminated(), "the stuck daemon is killed, not left behind")

        // 2. A daemon that exits at once: the read sees end of file, it does not wait for ever.
        let gone = try DaemonProcess(binaryPath: "/usr/bin/true", scratchDir: "", arguments: [], idleTimeout: 20)
        defer { gone.terminate() }
        let goneStart = Date()
        let goneResult = await gone.rawCall(id: 1, method: "Daemon.Hello", payload: Data())
        guard case .error(let goneMessage, _) = goneResult else { return XCTFail("a dead daemon answered") }
        XCTAssertFalse(goneMessage.contains("timed out"), "end of file, not the timeout: \(goneMessage)")
        XCTAssertLessThan(Date().timeIntervalSince(goneStart), 10)

        // 3. A stream that is never finished.
        let (stream, _) = AsyncStream<Int>.makeStream()
        let timeouts = Locked<[TestTimeout]>([])
        let streamStart = Date()
        var elements = 0
        for await _ in boundedStream(stream, seconds: 1, what: "an AsyncStream nobody finishes",
                                     onTimeout: { timeout in timeouts.withLock { $0.append(timeout) } }) { elements += 1 }
        XCTAssertEqual(elements, 0)
        XCTAssertEqual(timeouts.withLock { $0.map(\.what) }, ["an AsyncStream nobody finishes"])
        XCTAssertLessThan(Date().timeIntervalSince(streamStart), 10)

        // 3b. A task that never finishes, awaited by its value.
        let stuck = Task<Int, Never> {
            do { try await Task.sleep(nanoseconds: 600_000_000_000); return 0 } catch { return -1 }
        }
        do {
            _ = try await boundedValue(of: stuck, seconds: 1, what: "a task nobody finishes")
            XCTFail("boundedValue returned")
        } catch let timeout as TestTimeout {
            XCTAssertEqual(timeout.what, "a task nobody finishes")
        }
        XCTAssertTrue(stuck.isCancelled, "the stuck task is cancelled, not left running")

        // 4. withTimeout itself names what it was waiting for.
        do {
            _ = try await withTimeout(1, what: "a continuation nobody resumes") {
                try await Task.sleep(nanoseconds: 600_000_000_000)
                return 0
            }
            XCTFail("withTimeout returned")
        } catch let timeout as TestTimeout {
            XCTAssertEqual(timeout.what, "a continuation nobody resumes")
        }
    }

#if !os(Windows)
    // MARK: - a daemon that dies of a signal fails its test

    private func standIn(_ script: String, _ failures: Locked<[String]>) throws -> DaemonProcess {
        try DaemonProcess(binaryPath: "/bin/sh", scratchDir: "", arguments: ["-c", script],
                          reportFailure: { message in failures.withLock { $0.append(message) } })
    }

    func testADaemonThatCrashesWhileRunningIsReported() throws {
        let failures = Locked<[String]>([])
        let daemon = try standIn("kill -SEGV $$", failures)
        XCTAssertTrue(daemon.waitUntilTerminated())
        daemon.terminate()
        daemon.terminate()   // told once
        let told = failures.withLock { $0 }
        XCTAssertEqual(told.count, 1, "\(told)")
        XCTAssertTrue(told.first?.contains("signal \(SIGSEGV)") == true, "\(told)")
    }

    func testADaemonThatCrashesAsItShutsDownIsReported() throws {
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent("stand-in-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: ready) }
        let failures = Locked<[String]>([])
        let daemon = try standIn("trap 'kill -SEGV $$' TERM; : > '\(ready)'; while :; do sleep 0.05; done", failures)
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "the stand-in never set its trap")
        daemon.terminate()
        let told = failures.withLock { $0 }
        XCTAssertEqual(told.count, 1, "\(told)")
        XCTAssertTrue(told.first?.contains("signal \(SIGSEGV)") == true, "\(told)")
    }

    func testADaemonEndedByTheDriverIsNotReported() throws {
        let failures = Locked<[String]>([])
        let daemon = try DaemonProcess(binaryPath: "/bin/sleep", scratchDir: "", arguments: ["600"],
                                       reportFailure: { message in failures.withLock { $0.append(message) } })
        daemon.terminate()
        XCTAssertTrue(daemon.hasTerminated)
        XCTAssertEqual(failures.withLock { $0 }, [])
    }
#endif
}
