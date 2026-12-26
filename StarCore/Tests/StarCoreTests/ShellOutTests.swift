import XCTest
@testable import StarCore

final class ShellOutTests: XCTestCase {

    /// A child that writes far more than a pipe holds, to stdout and stderr both, used to hang: it
    /// blocked on the full pipe and never exited while the parent waited for it to. The timeout is
    /// a backstop, not the check.
    func testALargeAmountOfOutputOnBothPipesDoesNotDeadlock() throws {
        let script = "yes x | head -c 400000; yes y | head -c 400000 >&2"
        let done = expectation(description: "finished")
        nonisolated(unsafe) var output = ""
        nonisolated(unsafe) var failure: Error?
        DispatchQueue.global().async {
            do { output = try shellOut(to: "/bin/sh", arguments: ["-c", script]) } catch { failure = error }
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertNil(failure)
        XCTAssertEqual(output.utf8.count, 400_000)
        XCTAssertTrue(output.hasPrefix("x\nx\n"))
    }

    func testStderrIsReportedWithTheExitCode() {
        XCTAssertThrowsError(try shellOut(to: "/bin/sh", arguments: ["-c", "echo out; echo problem >&2; exit 3"])) { error in
            guard let failure = error as? ShellOutError else { return XCTFail("\(error)") }
            XCTAssertEqual(failure.exitCode, 3)
            XCTAssertTrue(failure.output.contains("out"))
            XCTAssertTrue(failure.errorOutput.contains("problem"))
        }
    }

    func testPlainOutputStillComesBack() throws {
        XCTAssertEqual(try shellOut(to: "/bin/echo", arguments: ["hello"]), "hello\n")
    }

#if !os(Windows)
    /// Ignores SIGTERM, so it takes the kill that follows.
    func testAChildThatOutlivesTheLimitIsKilledAndReported() {
        let script = "trap '' TERM; echo $$; exec sleep 30"
        XCTAssertThrowsError(try shellOut(to: "/bin/sh", arguments: ["-c", script], timeout: 2, killGrace: 0.5)) { error in
            guard let failure = error as? ShellOutTimeout else { return XCTFail("\(error)") }
            XCTAssertEqual(failure.limit, 2)
            guard let pid = pid_t(failure.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return XCTFail("no pid in \(failure.output)")
            }
            // On Linux the dead child can be waiting a moment to be reaped, which `kill` counts as there.
            let deadline = Date().addingTimeInterval(5)
            while kill(pid, 0) == 0, Date() < deadline { usleep(10_000) }
            XCTAssertNotEqual(kill(pid, 0), 0, "the child is still there")
        }
    }

    func testAByteThatIsNotUTF8DoesNotLoseTheRestOfTheOutput() throws {
        XCTAssertEqual(try shellOut(to: "/bin/sh", arguments: ["-c", #"printf 'before\377after'"#]),
                       "before\u{FFFD}after")
        XCTAssertThrowsError(try shellOut(to: "/bin/sh", arguments: ["-c", #"printf 'bad \377 name' >&2; exit 1"#])) { error in
            guard let failure = error as? ShellOutError else { return XCTFail("\(error)") }
            XCTAssertEqual(failure.errorOutput, "bad \u{FFFD} name")
        }
    }

    /// The sleeper is still running when the call returns, so the call did not wait for it.
    func testASleeperThatHoldsTheOutputDoesNotHoldTheCall() throws {
        let output = try shellOut(to: "/bin/sh", arguments: ["-c", "sleep 30 & echo $!"], timeout: 2)
        let pid = try XCTUnwrap(pid_t(output.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), 0, "the call waited for the sleeper to end")
        kill(pid, SIGKILL)
    }
#endif
}
