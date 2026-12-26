import XCTest
import StarCore
import StarDaemonMessages
@testable import stard

/// A session opened on a video whose frames are still being extracted: it opens once the first frame is out, tells its progress
/// subscribers which frames are there, moves the extractor when asked, and stops it when it closes.
///
/// The extraction here is `StubVideoTools`, so it is still running however fast the machine is.  Only the open that waits for every
/// frame runs the real ffmpeg.  (Extracting and jumping in a real video is `VideoFrameSourceTests` in StarCore.)
final class BackgroundExtractionSessionTests: XCTestCase {

    private var scratch: URL!
    private var previousOverride: String?
#if !os(Windows)
    private var stub: StubVideoTools?
#endif

    private var shippedToolsDirectory: URL {
        URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("external_binaries").appendingPathComponent("bin")
    }

    override func setUpWithError() throws {
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("BackgroundExtraction-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
#if !os(Windows)
        stub?.killAll()
#endif
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// A short ProRes video made by the shipped ffmpeg, which is what the session then extracts.
    private func makeProRes(frames: Int) throws -> String {
        let directory = shippedToolsDirectory
        for tool in ["ffmpeg", "ffprobe"] {
            try XCTSkipUnless(FileManager.default.fileExists(atPath: directory.appendingPathComponent(tool).path),
                              "ffmpeg is not built here; run ffmpeg/build.sh --install")
        }
        setenv(ToolPaths.directoryOverrideVariable, directory.path, 1)
        let folder = scratch.appendingPathComponent("video")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("clip.mov").path
        let process = Process()
        process.executableURL = directory.appendingPathComponent("ffmpeg")
        process.arguments = [
          "-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24",
          "-frames:v", "\(frames)", "-c:v", "prores_ks", "-profile:v", "0", "-pix_fmt", "yuv422p10le", path]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        waitUntilExit(process, what: "ffmpeg making the test ProRes video")
        XCTAssertEqual(process.terminationStatus, 0)
        return path
    }

#if !os(Windows)
    private func useStubTools(frames: Int, holdingUntilReleased: Bool = false) throws -> StubVideoTools {
        let tools = try StubVideoTools(in: scratch, frames: frames, holdingUntilReleased: holdingUntilReleased)
        stub = tools
        setenv(ToolPaths.directoryOverrideVariable, tools.directory.path, 1)
        return tools
    }
#endif

    private func open(_ path: String, background: Bool = true) async throws -> Session {
        let sessionDir = scratch.appendingPathComponent("session").path
        return try await Session.openVideo(
          sessionID: "s", scratchSessionDir: sessionDir, videoPath: path, protoConfig: Star_V1_Config(),
          extractInBackground: background)
    }

    private func waitUntil(_ timeout: TimeInterval = 60, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

#if !os(Windows)
    func testTheSessionIsOpenWhileFramesAreStillBeingExtracted() async throws {
        let tools = try useStubTools(frames: 100)
        let session = try await open(tools.video)
        let source = try XCTUnwrap(session.extractionSource, "the frames were all there already")
        XCTAssertEqual(source.frameCount, 100)
        let count = await session.frameCount
        XCTAssertEqual(count, 100)
        XCTAssertTrue(source.isAvailable(0))

        let config = await session.configManager.config()
        let info = Mapping.sessionInfo(session: session, config: config, imageInfo: await session.imageInfo, frameCount: 100, sourceJPEGQuality: nil)
        XCTAssertEqual(info.frameCount, 100)
        XCTAssertTrue(info.extraction.active)
        XCTAssertTrue(info.extraction.seekable)
        XCTAssertEqual(info.extraction.total, 100)
        XCTAssertFalse(info.extraction.available.isEmpty, "the snapshot lists what is there")
        await session.close()
    }

    func testASubscriberIsSeededWithAFullSnapshotThenGetsDeltas() async throws {
        let tools = try useStubTools(frames: 100, holdingUntilReleased: true)
        let session = try await open(tools.video)
        await session.didOpen()
        let (stream, continuation) = AsyncStream<Star_V1_ProgressEvent>.makeStream()
        _ = await session.addProgressSubscriber(continuation)
        await session.seedFrameStates(to: continuation)
        try tools.release()   // what arrives from here on arrives after the subscriber did

        var first: Star_V1_FrameExtraction?
        var sawAvailable = false
        let deadline = Date().addingTimeInterval(30)
        for await event in boundedStream(stream, seconds: 120, what: "the subscriber's first extraction events") {
            switch event.kind {
            case .frameExtraction(let extraction)? where first == nil: first = extraction
            case .framesAvailable(let arrived)?: if arrived.ranges.contains(where: { $0.end > 1 }) { sawAvailable = true }
            default: break
            }
            if first != nil && sawAvailable { break }
            if Date() > deadline { break }
        }
        XCTAssertNotNil(first, "the first thing a subscriber learns is how far the extraction has got")
        XCTAssertTrue(first?.active ?? false)
        XCTAssertFalse(first?.available.isEmpty ?? true)
        XCTAssertTrue(sawAvailable, "frames that arrive afterwards are announced")
        await session.close()
    }

    func testPrioritizingMovesTheExtractorAndAPendingFrameIsMarkedNotExtracted() async throws {
        let tools = try useStubTools(frames: 100)
        let session = try await open(tools.video)
        let source = try XCTUnwrap(session.extractionSource)

        let late = 80
        let pending = await session.frame(at: late)
        let frame = try XCTUnwrap(pending)
        let before = await Mapping.frameInfo(frame: frame, outlierGroups: nil)
        XCTAssertTrue(before.notExtracted)
        let eta = await session.frameEta(late)
        XCTAssertFalse(eta.available)

        await session.prioritizeFrames(viewing: late, nearby: Array((late - 4)..<late))
        let arrived = await waitUntil { source.isAvailable(late) }
        XCTAssertTrue(arrived)
        XCTAssertLessThan(source.progress.extracted, 50, "the frame came from a jump, not from the sweep reaching it")
        let after = await Mapping.frameInfo(frame: frame, outlierGroups: nil)
        XCTAssertFalse(after.notExtracted)
        let done = await session.frameEta(late)
        XCTAssertTrue(done.available)
        await session.close()
    }

    func testClosingStopsTheExtractionAndKeepsWhatIsThere() async throws {
        let tools = try useStubTools(frames: 100)
        let session = try await open(tools.video)
        let source = try XCTUnwrap(session.extractionSource)
        XCTAssertFalse(tools.runningPids().isEmpty, "the extraction was not running")
        let folder = (source as? VideoFrameSource)?.outputFolder
        await session.close()
        XCTAssertEqual(tools.runningPids(), [], "an ffmpeg is still running")
        let extracted = source.progress.extracted
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(source.progress.extracted, extracted, "nothing is extracted after the session is closed")
        let sidecar = FrameExtractionSidecar.read(inFolder: try XCTUnwrap(folder))
        XCTAssertFalse(source.progress.isComplete)
        XCTAssertEqual(sidecar?.complete, false, "a reopen carries on")
    }
#endif

    func testWithoutTheFlagTheOpenWaitsForEveryFrame() async throws {
        let session = try await open(try makeProRes(frames: 48), background: false)
        defer { Task { await session.close() } }
        XCTAssertNil(session.extractionSource)
        let count = await session.frameCount
        XCTAssertEqual(count, 48)
    }
}

#if !os(Windows)
/// An open that is cancelled or fails after its extraction started leaves no ffmpeg, no folder it made and no session.  The ffmpeg and
/// ffprobe here are `StubVideoTools`, so the extraction is always still running: ffmpeg writes one frame and then never ends.
final class AbandonedVideoOpenTests: XCTestCase {

    private var scratch: URL!
    private var previousOverride: String?
    private var stub: StubVideoTools!
    private var video: String { stub.video }

    override func setUpWithError() throws {
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("AbandonedOpen-\(UUID().uuidString)")
        stub = try StubVideoTools(in: scratch)
        setenv(ToolPaths.directoryOverrideVariable, stub.directory.path, 1)
    }

    override func tearDown() {
        stub?.killAll()
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private var framesFolder: String { scratch.appendingPathComponent("clip").path }
    private var sessionDir: String { scratch.appendingPathComponent("session").path }

    private func assertNoFFmpegIsLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(stub.ffmpegPids().isEmpty, "no extraction was started", file: file, line: line)
        for pid in stub.ffmpegPids() {
            XCTAssertNotEqual(kill(pid, 0), 0, "ffmpeg \(pid) is still running", file: file, line: line)
        }
    }

    private func open() async throws -> Session {
        try await Session.openVideo(
          sessionID: "s", scratchSessionDir: sessionDir, videoPath: video, protoConfig: Star_V1_Config(),
          extractInBackground: true)
    }

    func testCancellingAfterExtractionStartedLeavesNoChildAndNoFolder() async throws {
        let task = Task { [sessionDir = sessionDir, video = video] in
            try await Session.openVideo(
              sessionID: "s", scratchSessionDir: sessionDir, videoPath: video, protoConfig: Star_V1_Config(),
              extractInBackground: true
            ) { event in
                if case .stage(let stage) = event.kind, stage.stage == .loadingFrames {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await boundedValue(of: task, seconds: 60, what: "the cancelled open")
            XCTFail("a cancelled open returned a session")
        } catch is CancellationError {}
        assertNoFFmpegIsLeft()
        XCTAssertFalse(FileManager.default.fileExists(atPath: framesFolder))
    }

    func testAFailureAfterExtractionStartedStopsItAndRemovesWhatTheOpenMade() async throws {
        let output = scratch.appendingPathComponent("output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // A file where the config.json's folder goes, so the config cannot be written.
        try Data().write(to: output.appendingPathComponent("star_temp_clip"))
        var request = Star_V1_OpenVideoRequest()
        request.videoPath = video
        request.initialConfig.outputPath = output.path
        request.extractInBackground = true
        let root = scratch.appendingPathComponent("sessions")
        let sessions = SessionManager(scratchRoot: root.path)

        await SessionHandlers.openVideo(id: 1, payload: try request.serializedData(), transport: StdioTransport(), sessions: sessions)

        assertNoFFmpegIsLeft()
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("clip").path))
        let left = await sessions.all
        XCTAssertTrue(left.isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [], [], "the scratch folder stayed")
    }

    func testAFailureWhileResumingKeepsTheFramesAnEarlierOpenExtracted() async throws {
        let first = try await open()
        await first.close()
        let frame = "\(framesFolder)/image_0001.tiff"
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame))
        stub.forgetPids()
        // The second open cannot write its config: a file is where its output folder goes.
        try? FileManager.default.removeItem(atPath: sessionDir)
        try FileManager.default.createDirectory(atPath: sessionDir, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: "\(sessionDir)/output"))

        do {
            _ = try await open()
            XCTFail("the config was written under a file")
        } catch {}
        // It fails as soon as frame 0, already there, is loaded: the resumed sweep may not have got as far as saying its pid.
        for pid in stub.ffmpegPids() { XCTAssertNotEqual(kill(pid, 0), 0, "ffmpeg \(pid) is still running") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame))
    }

    func testACancelDuringDidOpenLeavesNoSession() async throws {
        let session = try await open()
        let sessions = SessionManager(scratchRoot: scratch.appendingPathComponent("sessions").path)
        let task = Task {
            await SessionHandlers.publish(session, sessions: sessions) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let info = await task.value
        XCTAssertNil(info)
        let left = await sessions.all
        XCTAssertTrue(left.isEmpty)
        assertNoFFmpegIsLeft()
        XCTAssertFalse(FileManager.default.fileExists(atPath: framesFolder))
    }
}
#endif
