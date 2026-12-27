import XCTest
import Foundation
import logging
@testable import StarCore

/// Records every line the logger delivers, so a test can say what a code path printed.
private final class RecordingHandler: LogHandler, @unchecked Sendable {
    let level: Log.Level = .debug
    private let lock = NSLock()
    private var recorded: [(level: Log.Level, message: String)] = []

    func log(message: String, at fileLocation: String, with data: LogData?,
             at logLevel: Log.Level, logTime: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        recorded.append((logLevel, message))
    }

    var lines: [(level: Log.Level, message: String)] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    /// Forget everything delivered so far.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        recorded.removeAll()
    }

    /// Log delivery is asynchronous and in order: once a sentinel arrives, everything logged
    /// before it has too.  The sentinel is logged again now and then: installing a handler is an
    /// unstructured `Task`, so a line logged before it has run is dropped, not delivered late.
    func drain() async {
        let sentinel = "OpenLogNoiseTests-sentinel-\(UUID().uuidString)"
        for attempt in 0..<3000 {
            if attempt % 50 == 0 { Log.d(sentinel) }
            if lines.contains(where: { $0.message.contains(sentinel) }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let pending = await gremlin.pendingLogCount()
        let installed = await gremlin.getHandlers()[.gui] != nil
        XCTFail("the log handler never saw the sentinel (pending lines: \(pending), handler installed: \(installed))")
    }

    /// `Log.add` installs the handler in an unstructured `Task`; wait until it has run, because
    /// the queue drops every line logged before that.
    static func waitForHandlerInstalled() async {
        for _ in 0..<3000 {
            let installed = await gremlin.getHandlers()[.gui] != nil
            if installed { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

final class OpenLogNoiseTests: XCTestCase {
    private var harness: FrameHarness?

    /// One handler for the whole class, added once and removed once.  `Log.add` and
    /// `Log.removeHandler` each start an unordered `Task`, so adding and removing per test let one
    /// test's removal run after the next test's add and silently drop every line it logged.
    private static let shared = RecordingHandler()
    private var handler: RecordingHandler { Self.shared }

    override class func setUp() {
        super.setUp()
        Log.add(handler: shared, for: .gui)
    }

    override class func tearDown() {
        Log.removeHandler(for: .gui)
        super.tearDown()
    }

    override func setUp() async throws {
        try await super.setUp()
        // wait until the handler is installed, then start each test from an empty record
        await RecordingHandler.waitForHandlerInstalled()
        await handler.drain()
        handler.reset()
    }

    override func tearDown() {
        harness?.cleanUp()
        harness = nil
        super.tearDown()
    }

    func testOpenIsQuiet() async throws {
        let count = 20
        let h = try await FrameHarness.make(frameCount: count, named: "opennoise")
        harness = h
        let root = h.root.path

        for i in 0..<count {
            // what opening a static sequence asks of every frame
            _ = try await h.frames[i].outlierProcessor.loadOutliersFromFile()
            _ = await h.imageAccessor.loadInt(frameIndex: i, type: .horizon, atSize: .original)
            // the gui's missing-preview loop
            for mode in FrameViewMode.allCases
            where h.imageAccessor.nameForImage(frameIndex: i, ofType: mode, atSize: .original) != nil {
                _ = h.imageAccessor.urlForImage(frameIndex: i, ofType: mode, atSize: .original)
            }
        }
        await handler.drain()

        let ours = handler.lines.filter { $0.message.contains(root) || $0.message.contains("blobs") }
        let loud = ours.filter { $0.level == .warn || $0.level == .info || $0.level == .error }
        XCTAssertTrue(loud.isEmpty, "opening logged: \(loud.map { "\($0.level) \($0.message)" })")
    }

    func testConfigUpdateLogsOncePerChange() async throws {
        let fraction = 0.5123
        LogOnChange.configBlock.reset()
        await MemoryMonitor.shared.configure(budgetFraction: fraction)
        await MemoryMonitor.shared.configure(budgetFraction: fraction)
        await handler.drain()
        func configured() -> Int {
            handler.lines.filter { $0.message.hasPrefix("MemoryMonitor configured") }.count
        }
        XCTAssertEqual(configured(), 1, "an unchanged config logged the block twice")

        await MemoryMonitor.shared.configure(budgetFraction: 0.6123)
        await handler.drain()
        XCTAssertEqual(configured(), 2, "a changed value must still be logged")

        let cache = KeypointCache()
        await cache.configure(maxBytes: 64 * 1024 * 1024)
        await cache.configure(maxBytes: 64 * 1024 * 1024)
        await handler.drain()
        let budgets = handler.lines.filter { $0.message.hasPrefix("KeypointCache budget") }.count
        XCTAssertEqual(budgets, 1)
    }

    func testASupersededSaveTimerLogsNoError() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "superseded")
        harness = h
        let ran = expectation(description: "the later timer ran")

        await h.frames[0].startSaveTimerTask(waitTime: 60) { XCTFail("a superseded timer ran") }
        await h.frames[0].startSaveTimerTask(waitTime: 0.2) { ran.fulfill() }
        await fulfillment(of: [ran], timeout: 30)
        await handler.drain()

        let errors = handler.lines.filter { $0.level == .error }.map(\.message)
        XCTAssertFalse(errors.contains { $0.contains("CancellationError") }, "\(errors)")
    }

    func testRealProblemsStillLogged() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "realproblems")
        harness = h

        // an original that vanished
        let original = try XCTUnwrap(h.imageAccessor.nameForImage(
                                       frameIndex: 1, ofType: .original, atSize: .original))
        try FileManager.default.removeItem(atPath: original)
        _ = await h.imageAccessor.loadInt(frameIndex: 1, type: .original, atSize: .original)

        // an outliers.bin that is there but is not one
        let outlier = await h.frames[0].outlierProcessor
        let path = await outlier.blobBinaryFilename
        try FileManager.default.createDirectory(
          atPath: (path as NSString).deletingLastPathComponent,
          withIntermediateDirectories: true)
        // present but unreadable: a directory where the file belongs makes the read throw
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try? await outlier.loadOutliersFromFile()

        await handler.drain()
        let infos = handler.lines.filter { $0.level == .info }.map { $0.message }
        XCTAssertTrue(infos.contains { $0.contains(original) && $0.contains("does not exist") },
                      "a missing original went unlogged")
        XCTAssertTrue(infos.contains { $0.contains("failed to load outliers") && $0.contains(path) },
                      "an unparsable outliers.bin went unlogged")
    }
}
