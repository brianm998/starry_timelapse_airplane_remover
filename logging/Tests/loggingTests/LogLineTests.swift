import XCTest
@testable import logging

/// What a line says once it has gone through `Log` and the global gremlin to a handler.
final class LogLineTests: XCTestCase {

    private final class Recording: LogHandler, @unchecked Sendable {
        let level: Log.Level = .error
        private let lock = NSLock()
        private var recorded: [String] = []
        var messages: [String] {
            lock.lock(); defer { lock.unlock() }
            return recorded
        }

        func log(message: String, at fileLocation: String, with data: LogData?,
                 at logLevel: Log.Level, logTime: TimeInterval)
        {
            lock.lock(); defer { lock.unlock() }
            recorded.append(message + (data.map { " | \($0.description)" } ?? ""))
        }
    }

    private struct Broken: Error, CustomStringConvertible {
        let description: String
    }

    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<3000 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out")
    }

    /// No wait between `add` and the line. Repeated, because an add that raced the line would
    /// only sometimes lose.
    func testALineLoggedRightAfterAddReachesTheHandler() async {
        var handlers: [Recording] = []
        for i in 0..<200 {
            let handler = Recording()
            handlers.append(handler)
            Log.add(handler: handler, for: .alert)
            Log.e("line \(i)")
            Log.removeHandler(for: .alert)
        }

        await waitUntil { handlers.allSatisfy { !$0.messages.isEmpty } }
        for (i, handler) in handlers.enumerated() {
            XCTAssertEqual(handler.messages, ["line \(i)"])
        }
    }

    func testAnErrorPassedToLogIsInTheLine() async {
        let handler = Recording()
        Log.add(handler: handler, for: .alert)
        defer { Log.removeHandler(for: .alert) }

        let short: Error? = Broken(description: "lost-by-e")
        let long: Error? = Broken(description: "lost-by-error")
        Log.e(short)
        Log.error(long)

        await waitUntil { handler.messages.count >= 2 }
        XCTAssertEqual(handler.messages, ["lost-by-e", "lost-by-error"])
    }

    func testFileLinesCarryTheDateOnTheClock() async throws {
        let directory = FileManager.default.temporaryDirectory
          .appendingPathComponent("LogLineTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let handler = try FileLogHandler(at: .error, in: directory)
        Log.add(handler: handler, for: .file)
        defer { Log.removeHandler(for: .file) }

        let before = Date()
        Log.e("dated line")

        var line: Substring?
        await waitUntil {
            let text = (try? String(contentsOf: handler.logURL, encoding: .utf8)) ?? ""
            line = text.split(separator: "\n").first { $0.contains("dated line") }
            return line != nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd H:mm:ss.SSSS"
        let stamp = try XCTUnwrap(line?.components(separatedBy: " | ").first)
        let date = try XCTUnwrap(formatter.date(from: stamp), "no date in '\(stamp)'")
        XCTAssertEqual(date.timeIntervalSince(before), 0, accuracy: 60)
    }
}
