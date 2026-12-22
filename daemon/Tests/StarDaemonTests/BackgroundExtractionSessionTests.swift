import XCTest
import StarCore
import StarDaemonMessages
@testable import stard

/// A session opened on a video whose frames are still being extracted: it opens once the first frame is out, tells its progress
/// subscribers which frames are there, moves the extractor when asked, and stops it when it closes.
final class BackgroundExtractionSessionTests: XCTestCase {

    private var scratch: URL!
    private var previousOverride: String?

    private var shippedToolsDirectory: URL {
        URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("external_binaries").appendingPathComponent("bin")
    }

    override func setUpWithError() throws {
        let directory = shippedToolsDirectory
        for tool in ["ffmpeg", "ffprobe"] {
            try XCTSkipUnless(FileManager.default.fileExists(atPath: directory.appendingPathComponent(tool).path),
                              "ffmpeg is not built here; run ffmpeg/build.sh --install")
        }
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        setenv(ToolPaths.directoryOverrideVariable, directory.path, 1)
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("BackgroundExtraction-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// A ProRes video, which any frame can be had from on its own: long enough that its frames are still arriving when the session is up.
    private func makeProRes(frames: Int = 900) throws -> String {
        let folder = scratch.appendingPathComponent("video")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("clip.mov").path
        let process = Process()
        process.executableURL = shippedToolsDirectory.appendingPathComponent("ffmpeg")
        process.arguments = [
          "-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24",
          "-frames:v", "\(frames)", "-c:v", "prores_ks", "-profile:v", "0", "-pix_fmt", "yuv422p10le", path]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        waitUntilExit(process, what: "ffmpeg making the test ProRes video")
        XCTAssertEqual(process.terminationStatus, 0)
        return path
    }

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

    func testTheSessionIsOpenWhileFramesAreStillBeingExtracted() async throws {
        let session = try await open(try makeProRes())
        defer { Task { await session.close() } }
        let source = try XCTUnwrap(session.extractionSource, "the frames were all there already")
        XCTAssertEqual(source.frameCount, 900)
        let count = await session.frameCount
        XCTAssertEqual(count, 900)
        XCTAssertTrue(source.isAvailable(0))

        let config = await session.configManager.config()
        let info = Mapping.sessionInfo(session: session, config: config, imageInfo: await session.imageInfo, frameCount: 900, sourceJPEGQuality: nil)
        XCTAssertEqual(info.frameCount, 900)
        XCTAssertTrue(info.extraction.active)
        XCTAssertTrue(info.extraction.seekable)
        XCTAssertEqual(info.extraction.total, 900)
        XCTAssertFalse(info.extraction.available.isEmpty, "the snapshot lists what is there")
    }

    func testASubscriberIsSeededWithAFullSnapshotThenGetsDeltas() async throws {
        let session = try await open(try makeProRes())
        defer { Task { await session.close() } }
        await session.didOpen()
        let (stream, continuation) = AsyncStream<Star_V1_ProgressEvent>.makeStream()
        _ = await session.addProgressSubscriber(continuation)
        await session.seedFrameStates(to: continuation)

        var first: Star_V1_FrameExtraction?
        var sawAvailable = false
        let deadline = Date().addingTimeInterval(30)
        for await event in boundedStream(stream, seconds: 120, what: "the subscriber's first extraction events") {
            switch event.kind {
            case .frameExtraction(let extraction)? where first == nil: first = extraction
            case .framesAvailable? : sawAvailable = true
            default: break
            }
            if first != nil && sawAvailable { break }
            if Date() > deadline { break }
        }
        XCTAssertNotNil(first, "the first thing a subscriber learns is how far the extraction has got")
        XCTAssertTrue(first?.active ?? false)
        XCTAssertFalse(first?.available.isEmpty ?? true)
        XCTAssertTrue(sawAvailable, "frames that arrive afterwards are announced")
    }

    func testPrioritizingMovesTheExtractorAndAPendingFrameIsMarkedNotExtracted() async throws {
        let session = try await open(try makeProRes())
        defer { Task { await session.close() } }
        let source = try XCTUnwrap(session.extractionSource)

        let late = 880
        let pending = await session.frame(at: late)
        let frame = try XCTUnwrap(pending)
        let before = await Mapping.frameInfo(frame: frame, outlierGroups: nil)
        XCTAssertTrue(before.notExtracted)
        let eta = await session.frameEta(late)
        XCTAssertFalse(eta.available)

        await session.prioritizeFrames(viewing: late, nearby: Array((late - 4)..<late))
        let arrived = await waitUntil { source.isAvailable(late) }
        XCTAssertTrue(arrived)
        XCTAssertLessThan(source.progress.extracted, 850, "the frame came from a jump, not from the sweep reaching it")
        let after = await Mapping.frameInfo(frame: frame, outlierGroups: nil)
        XCTAssertFalse(after.notExtracted)
        let done = await session.frameEta(late)
        XCTAssertTrue(done.available)
    }

    func testClosingStopsTheExtractionAndKeepsWhatIsThere() async throws {
        let session = try await open(try makeProRes())
        let source = try XCTUnwrap(session.extractionSource)
        let folder = (source as? VideoFrameSource)?.outputFolder
        await session.close()
        let extracted = source.progress.extracted
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(source.progress.extracted, extracted, "nothing is extracted after the session is closed")
        let sidecar = FrameExtractionSidecar.read(inFolder: try XCTUnwrap(folder))
        if !source.progress.isComplete { XCTAssertEqual(sidecar?.complete, false, "a reopen carries on") }
    }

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
/// ffprobe here are shell scripts, so the extraction is always still running: ffmpeg writes one frame and then never ends.
final class AbandonedVideoOpenTests: XCTestCase {

    private var scratch: URL!
    private var previousOverride: String?
    private var video: String!

    override func setUpWithError() throws {
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("AbandonedOpen-\(UUID().uuidString)")
        let tools = scratch.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let frame = scratch.appendingPathComponent("frame.tiff")
        try tiff(width: 8, height: 8).write(to: frame)
        video = scratch.appendingPathComponent("clip.mov").path
        try Data("not really a video".utf8).write(to: URL(fileURLWithPath: video))

        // Anything that is not an extraction goes to the shipped ffmpeg where there is one: StarCore remembers what it says it can
        // encode for the life of the process.
        let shipped = URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("external_binaries/bin/ffmpeg").path
        try writeTool("ffmpeg", in: tools, """
          start=
          previous=
          for argument in "$@"; do
              [ "$previous" = "-start_number" ] && start=$argument
              previous=$argument
          done
          if [ -z "$start" ]; then
              [ -x '\(shipped)' ] && exec '\(shipped)' "$@"
              exit 1
          fi
          echo $$ >> '\(pidFile)'
          name=$(printf "$(basename "$previous")" "$start")
          cp '\(frame.path)' "$(dirname "$previous")/$name"
          echo "frame=    1" >&2
          exec sleep 600
          """)
        try writeTool("ffprobe", in: tools, """
          case "$*" in
              *stream=width*)     printf 'width=8\\nheight=8\\nnb_frames=5\\ncodec_name=prores\\n' ;;
              *packet=flags*)     printf 'K_\\nK_\\n' ;;
              *packet=pts_time*)  printf '0.0\\n0.04\\n0.08\\n0.12\\n0.16\\n' ;;
              *r_frame_rate*)     echo 24/1 ;;
              *stream=codec_name*) echo prores ;;
              *stream=pix_fmt*)   echo yuv422p10le ;;
          esac
          """)
        setenv(ToolPaths.directoryOverrideVariable, tools.path, 1)
    }

    override func tearDown() {
        for pid in ffmpegPids() { kill(pid, SIGKILL) }
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private var pidFile: String { scratch.appendingPathComponent("pids").path }
    private var framesFolder: String { scratch.appendingPathComponent("clip").path }
    private var sessionDir: String { scratch.appendingPathComponent("session").path }

    private func writeTool(_ name: String, in directory: URL, _ body: String) throws {
        let path = directory.appendingPathComponent(name).path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// An uncompressed, black, 16 bit RGB tiff.
    private func tiff(width: Int, height: Int) -> Data {
        var data = Data()
        func u16(_ value: Int) { data.append(contentsOf: [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) }
        func u32(_ value: Int) { u16(value & 0xffff); u16(value >> 16) }
        let entries = 9
        let bitsOffset = 8 + 2 + entries * 12 + 4
        let pixelsOffset = bitsOffset + 6
        let bytes = width * height * 6
        data.append(contentsOf: Array("II".utf8)); u16(42); u32(8)
        u16(entries)
        for (tag, type, count, value) in [(256, 3, 1, width), (257, 3, 1, height), (258, 3, 3, bitsOffset), (259, 3, 1, 1),
                                          (262, 3, 1, 2), (273, 4, 1, pixelsOffset), (277, 3, 1, 3), (278, 3, 1, height),
                                          (279, 4, 1, bytes)] {
            u16(tag); u16(type); u32(count); u32(value)
        }
        u32(0)
        u16(16); u16(16); u16(16)
        data.append(Data(count: bytes))
        return data
    }

    private func ffmpegPids() -> [pid_t] {
        let text = (try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
    }

    private func assertNoFFmpegIsLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(ffmpegPids().isEmpty, "no extraction was started", file: file, line: line)
        for pid in ffmpegPids() {
            XCTAssertNotEqual(kill(pid, 0), 0, "ffmpeg \(pid) is still running", file: file, line: line)
        }
    }

    private func open() async throws -> Session {
        try await Session.openVideo(
          sessionID: "s", scratchSessionDir: sessionDir, videoPath: video, protoConfig: Star_V1_Config(),
          extractInBackground: true)
    }

    func testCancellingAfterExtractionStartedLeavesNoChildAndNoFolder() async throws {
        let task = Task { [sessionDir = sessionDir, video = video!] in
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
        try FileManager.default.removeItem(atPath: pidFile)
        // The second open cannot write its config: a file is where its output folder goes.
        try? FileManager.default.removeItem(atPath: sessionDir)
        try FileManager.default.createDirectory(atPath: sessionDir, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: "\(sessionDir)/output"))

        do {
            _ = try await open()
            XCTFail("the config was written under a file")
        } catch {}
        // It fails as soon as frame 0, already there, is loaded: the resumed sweep may not have got as far as saying its pid.
        for pid in ffmpegPids() { XCTAssertNotEqual(kill(pid, 0), 0, "ffmpeg \(pid) is still running") }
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
