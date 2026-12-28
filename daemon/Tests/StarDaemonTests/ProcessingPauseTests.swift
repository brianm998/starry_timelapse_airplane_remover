import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// `Processing.Pause` and `Processing.Resume`: the session's state, the frame graph builder's, and the `paused` flag of the step reports.
final class ProcessingPauseTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ProcessingPauseTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func makeSession(frames: Int = 4) async throws -> Session {
        let dir = scratch.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let width = 8, height = 8
        for n in 0..<frames {
            let data = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 3)
            for i in 0..<(width * height * 3) { data[i] = UInt8((i * 7 + n) % 256) }
            let mat = MatWrapper(width: width, height: height,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                                 bytesPerRow: width * 3,
                                 data: UnsafeMutableRawPointer(data),
                                 takeOwnership: true)
            mat.write(to: dir.appendingPathComponent("frame\(n).tif").path)
        }
        let sequence = try ImageSequence(dirname: dir.path, supportedImageFileTypes: [".tif", ".tiff"])
        let info = try await sequence.getImageInfo()
        let sessionDir = scratch.appendingPathComponent("session").path
        try FileManager.default.createDirectory(atPath: sessionDir, withIntermediateDirectories: true)
        var config = Config()
        config.useGPUForMerge = false
        config.outputPath = scratch.appendingPathComponent("output").path
        config.tempOutputPath = scratch.appendingPathComponent("temp").path
        config.imageSequencePath = scratch.path
        config.imageSequenceDirname = "seq"
        let finalConfig = config
        let configManager = await MainActor.run {
            ConfigManager(configFilename: "\(sessionDir)/config.json", config: finalConfig)
        }
        let session = Session(sessionID: "s", scratchSessionDir: sessionDir,
                              configJsonPath: "\(sessionDir)/config.json",
                              configManager: configManager, imageSequence: sequence, imageInfo: info)
        try await session.buildFrameGraph()
        return session
    }

    /// What a progress subscriber has heard.
    private actor Heard {
        private(set) var paused: [Bool] = []
        private(set) var states: [String] = []
        func add(_ event: Star_V1_ProgressEvent) {
            switch event.kind {
            case .stepProgress(let report): paused.append(report.paused)
            case .sequenceState(let state): states.append(state.state)
            default: break
            }
        }
    }

    private func listen(to session: Session) async -> Heard {
        let heard = Heard()
        let (stream, cont) = AsyncStream<Star_V1_ProgressEvent>.makeStream()
        _ = await session.addProgressSubscriber(cont)
        Task { for await event in stream { await heard.add(event) } }
        return heard
    }

    private func wait(for what: String, _ condition: () async -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(120)
        while !(await condition()) {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testPauseAndResumeChangeTheSessionAndTheReportedFlag() async throws {
        let session = try await makeSession()
        let heard = await listen(to: session)
        await session.startProcessing()

        // At once, before the build has queued anything: the pause holds through it.
        var paused = await session.pauseProcessing()
        XCTAssertTrue(paused)
        var state = await session.isPaused
        XCTAssertTrue(state)
        XCTAssertTrue(frameGraphBuilder.isPaused)
        try await wait(for: "a report that says paused") { await heard.paused.last == true }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(frameGraphBuilder.isPaused, "the build cleared the pause")
        let early = await heard.states
        XCTAssertEqual(early, [], "a paused run ended")

        paused = await session.resumeProcessing()
        XCTAssertFalse(paused)
        state = await session.isPaused
        XCTAssertFalse(state)
        XCTAssertFalse(frameGraphBuilder.isPaused)
        // the run ends (these tiny frames have no stars, so it may end in an error)
        try await wait(for: "the run to end") { await !heard.states.isEmpty }
        let last = await heard.paused.last
        XCTAssertEqual(last, false)
        await session.close()
    }

    func testCancelWhilePausedEndsTheRunUnpaused() async throws {
        let session = try await makeSession()
        let heard = await listen(to: session)
        await session.startProcessing()
        await session.pauseProcessing()
        try await wait(for: "a report that says paused") { await heard.paused.last == true }

        await session.cancelProcessing()
        let state = await session.isPaused
        XCTAssertFalse(state)
        XCTAssertFalse(frameGraphBuilder.isPaused)
        try await wait(for: "the cancel to be heard") { await heard.states == ["cancelled"] }
        let last = await heard.paused.last
        XCTAssertEqual(last, false)
        await session.close()
    }

    func testAStartWhilePausedBeginsAnUnpausedRun() async throws {
        let session = try await makeSession()
        await session.startProcessing()
        await session.pauseProcessing()

        await ProcessingHandlers.begin(session, startIndex: 0, endIndex: nil, force: false)
        let state = await session.isPaused
        XCTAssertFalse(state)
        XCTAssertFalse(frameGraphBuilder.isPaused)
        await session.close()
    }

    func testWithoutARunNothingIsPaused() async throws {
        let session = try await makeSession()
        var paused = await session.pauseProcessing()
        XCTAssertFalse(paused)
        XCTAssertFalse(frameGraphBuilder.isPaused)
        paused = await session.resumeProcessing()
        XCTAssertFalse(paused)
        await session.close()
    }
}
