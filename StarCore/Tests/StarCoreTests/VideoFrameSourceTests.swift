import XCTest
@testable import StarCore

/// `VideoFrameSource` against the ffmpeg star ships, on small synthetic videos.  Skipped when that pair is not built.
final class VideoFrameSourceTests: XCTestCase {

    private var scratch: URL!
    private var previousOverride: String?

    /// Each distinct clip is encoded once for the class, into this folder, and copied to each test that asks for it.
    private static let clipFolder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoFrameSourceTests-clips-\(UUID().uuidString)")
    /// The encoded clips, by what was asked of ffmpeg.
    private static let clips = LockedBox<[[String]: String]>([:])

    override class func tearDown() {
        try? FileManager.default.removeItem(at: clipFolder)
        clips.set([:])
        super.tearDown()
    }

    private var shippedToolsDirectory: URL {
        URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("external_binaries").appendingPathComponent("bin")
    }

    override func setUpWithError() throws {
        let directory = shippedToolsDirectory
        let ffmpeg = directory.appendingPathComponent(ToolPaths.fileName(of: "ffmpeg")).path
        let ffprobe = directory.appendingPathComponent(ToolPaths.fileName(of: "ffprobe")).path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: ffmpeg) && FileManager.default.fileExists(atPath: ffprobe),
                          "ffmpeg is not built here; run ffmpeg/build.sh --install")
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        setenv(ToolPaths.directoryOverrideVariable, directory.path, 1)
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("VideoFrameSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: fixtures

    private func ffmpeg(_ arguments: [String]) throws {
        _ = try shellOut(to: ToolPaths.ffmpeg, arguments: ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + arguments, timeout: nil)
    }

    /// A video in its own folder (so its frames folder is its own too): a copy of the class's clip of these settings, so a test
    /// may change it.
    private func makeVideo(_ name: String, frames: Int, size: String = "640x360", filter: String? = nil,
                           container: String? = nil, codec: [String]) throws -> String {
        let folder = scratch.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = container ?? (codec.contains("libx264") || codec.contains("libx265") ? "mp4" : "mov")
        let path = folder.appendingPathComponent("clip.\(ext)").path
        var arguments = ["-f", "lavfi", "-i", "testsrc2=size=\(size):rate=24", "-frames:v", "\(frames)"]
        if let filter { arguments += ["-vf", filter] }
        try FileManager.default.copyItem(atPath: try clip(arguments + codec, extension: ext), toPath: path)
        return path
    }

    private func clip(_ arguments: [String], extension ext: String) throws -> String {
        let key = arguments + [ext]
        if let path = Self.clips.get()[key] { return path }
        try FileManager.default.createDirectory(at: Self.clipFolder, withIntermediateDirectories: true)
        let path = Self.clipFolder.appendingPathComponent("\(UUID().uuidString).\(ext)").path
        try ffmpeg(arguments + [path])
        Self.clips.withValue { $0[key] = path }
        return path
    }

    private func proRes(_ name: String, frames: Int, size: String = "640x360", filter: String? = nil) throws -> String {
        try makeVideo(name, frames: frames, size: size, filter: filter,
                      codec: ["-c:v", "prores_ks", "-profile:v", "0", "-pix_fmt", "yuv422p10le"])
    }

    private func h264(_ name: String, frames: Int, size: String = "640x360", gop: Int = 1000) throws -> String {
        try makeVideo(name, frames: frames, size: size, codec: ["-c:v", "libx264", "-g", "\(gop)", "-pix_fmt", "yuv420p"])
    }

    private func files(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("image_") }.sorted()
    }

    private func waitUntil(_ timeout: TimeInterval = 60, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    /// A fresh full extraction of the same video content, in order, for comparing frames with.
    private func reference(of video: String, copyAs name: String, format: FrameDecodeFormat = .tiff16) async throws -> [String: Data] {
        let folder = scratch.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent((video as NSString).lastPathComponent).path
        try FileManager.default.copyItem(atPath: video, toPath: copy)
        let (directory, _) = try await decodeVideo(named: copy, format: format) { _, _, _ in }
        var result: [String: Data] = [:]
        for file in files(in: directory) { result[file] = FileManager.default.contents(atPath: "\(directory)/\(file)") }
        return result
    }

    /// A matching process whose parent also matches is not counted: a fake ffmpeg's shell has children that look like it.
    private func processCount(containing marker: String) -> Int {
        let output = (try? shellOut(to: "/bin/ps", arguments: ["-axo", "pid=,ppid=,command="])) ?? ""
        let matches = output.split(separator: "\n").compactMap { line -> (pid: String, parent: String)? in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, fields[2].contains("ffmpeg"), fields[2].contains(marker) else { return nil }
            return (String(fields[0]), String(fields[1]))
        }
        let pids = Set(matches.map(\.pid))
        return matches.filter { !pids.contains($0.parent) }.count
    }

    func testAVideoInAFolderWithAPercentSignExtracts() async throws {
        let video = try proRes("100% x", frames: 12)
        let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }
        XCTAssertEqual(files(in: directory).count, 12)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(directory)/.extracting"))
    }

    func testOpeningLeavesALiveStarsStagingFolderAndRemovesADeadOnes() async throws {
        let video = try proRes("shared", frames: 12)
        let staging = VideoFrameSource.outputFolder(forVideoAt: video, in: nil) + "/.extracting"
        // another process that is certainly running, and a pid that is certainly not
        let live = "\(staging)/\(getppid())-abcd1234-0"
        let dead = "\(staging)/2000000000-abcd1234-0"
        let unowned = "\(staging)/abcd1234-0"
        for folder in [live, dead, unowned] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try "x".write(toFile: folder + "/image_0001.tiff", atomically: true, encoding: .utf8)
        }
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await source.waitUntilFinished()
        XCTAssertTrue(FileManager.default.fileExists(atPath: live + "/image_0001.tiff"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dead))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unowned))
        XCTAssertEqual(files(in: source.outputFolder).count, 12)
    }

    // MARK: classification

    func testProResAndAllIntraH264AreSeekableAndLongGOPH264IsNot() throws {
        XCTAssertEqual(VideoAccess.isIntraOnly(videoAt: try proRes("a", frames: 30)), true)
        XCTAssertEqual(VideoAccess.isIntraOnly(videoAt: try h264("b", frames: 60, gop: 1)), true,
                       "all-intra H.264 is seekable by the packet probe though its codec name says otherwise")
        XCTAssertEqual(VideoAccess.isIntraOnly(videoAt: try h264("c", frames: 60, gop: 1000)), false)
        XCTAssertLessThanOrEqual(VideoAccess.packetsToExamine, 60)
        XCTAssertEqual(VideoAccess.isIntraOnly(videoAt: try h264("g", frames: 120, gop: 60)), false)
        XCTAssertEqual(VideoAccess.accessKind(videoAt: try h264("d", frames: 60), codecName: "h264"), .longGOP)
        XCTAssertEqual(VideoAccess.guess(fromCodecName: "prores"), .seekable)
        XCTAssertEqual(VideoAccess.guess(fromCodecName: "hevc"), .longGOP)
        XCTAssertEqual(VideoAccess.guess(fromCodecName: nil), .longGOP)
        let probe = try XCTUnwrap(VideoProbe.probe(videoAt: try proRes("e", frames: 24)))
        XCTAssertEqual(probe.seekable, true)
        XCTAssertTrue(probe.extractInBackgroundByDefault)
        let long = try XCTUnwrap(VideoProbe.probe(videoAt: try h264("f", frames: 24)))
        XCTAssertFalse(long.extractInBackgroundByDefault)
    }

    func testTheFrameTimesAreReadFromThePacketsAndSeekBetweenFrames() throws {
        let video = try proRes("t", frames: 24)
        let times = try XCTUnwrap(VideoFrameTimes.read(videoAt: video, expectedFrames: 24))
        XCTAssertEqual(times.count, 24)
        XCTAssertEqual(times.times[1] - times.times[0], 1.0 / 24, accuracy: 0.001)
        let seek = times.seekTime(forFrame: 10)
        XCTAssertGreaterThan(seek, times.times[9] - times.startTime)
        XCTAssertLessThan(seek, times.times[10] - times.startTime)
        XCTAssertNil(VideoFrameTimes.read(videoAt: video, expectedFrames: 99), "a table that does not match the count is not used")
    }

    // MARK: sweep

    func testTheSweepExtractsEveryFrameInOrderAndWaitingReturnsOnlyOnceTheFileIsComplete() async throws {
        let video = try h264("sweep", frames: 48)
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        XCTAssertEqual(source.frameCount, 48)
        XCTAssertEqual(source.accessKind, .longGOP)

        var seen = IndexSet()
        let consumer = Task { () -> [IndexSet] in
            var batches: [IndexSet] = []
            for await event in source.events() {
                if case .framesAvailable(let set) = event { batches.append(set) }
            }
            return batches
        }
        try await source.waitUntilAvailable(47)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: source.path(forFrame: 47))[.size] as? Int)
        XCTAssertGreaterThan(size, 1000, "a frame that is available is not half written")
        XCTAssertTrue(source.isAvailable(47))
        try await source.waitUntilFinished()
        XCTAssertTrue(source.progress.isComplete)
        let batches = await consumer.value
        for batch in batches { seen.formUnion(batch) }
        XCTAssertEqual(seen, IndexSet(0..<48))
        XCTAssertEqual(files(in: source.outputFolder).count, 48)
        XCTAssertEqual(FrameExtractionSidecar.read(inFolder: source.outputFolder)?.complete, true)
        // no staging left behind
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(source.outputFolder)/.extracting"))
    }

    func testFramesFromTheHoldFileOnWaitUntilItIsRemoved() async throws {
        let video = try h264("hold", frames: 12)
        try "2".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let original = VideoFrameSource.holdReader
        defer { VideoFrameSource.holdReader = original }
        let reads = LockedBox(0)
        VideoFrameSource.holdReader = { path in
            reads.withValue { $0 += 1 }
            return VideoFrameSource.heldFromFrame(forVideo: path)
        }
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await source.waitUntilAvailable(1)
        // The held frames would have arrived if they were going to: all are staged, ffmpeg has exited, and the folder
        // has been looked through since (a second read of the hold follows the scan of the first).
        let staging = "\(source.outputFolder)/\(VideoFrameSource.stagingFolderName)"
        let allStaged = await waitUntil(20) {
            ((try? FileManager.default.subpathsOfDirectory(atPath: staging)) ?? []).contains { $0.hasSuffix("image_0012.tiff") }
              && self.processCount(containing: source.outputFolder) == 0
        }
        XCTAssertTrue(allStaged)
        let seen = reads.get()
        let looked = await waitUntil(20) { reads.get() >= seen + 2 }
        XCTAssertTrue(looked)
        XCTAssertFalse(source.isAvailable(2), "a held frame is not moved into the frames folder")
        XCTAssertEqual(files(in: source.outputFolder).count, 2)
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await source.waitUntilAvailable(11)
        try await source.waitUntilFinished()
        XCTAssertEqual(files(in: source.outputFolder).count, 12, "the held frames arrive once the hold is gone, though ffmpeg had exited")
    }

    /// The hold vanishes right after it is first read (as if removed between scan's read and the wait check):
    /// the staged frames must still arrive and the count must not settle at the held frame.
    func testHoldRemovedRightAfterItIsReadDoesNotDropStagedFrames() async throws {
        let video = try h264("holdrace", frames: 12)
        let holdPath = video + ".hold"
        try "2".write(toFile: holdPath, atomically: true, encoding: .utf8)
        let original = VideoFrameSource.holdReader
        defer { VideoFrameSource.holdReader = original }
        VideoFrameSource.holdReader = { path in
            let held = VideoFrameSource.heldFromFrame(forVideo: path)
            if held != nil { try? FileManager.default.removeItem(atPath: holdPath) }
            return held
        }
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await source.waitUntilAvailable(11)
        try await source.waitUntilFinished()
        XCTAssertEqual(files(in: source.outputFolder).count, 12)
    }

    func testMoveWithRetryMovesAndGivesUpOnAMissingSource() throws {
        let dir = NSTemporaryDirectory() + "move-retry-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "x".write(toFile: dir + "/a", atomically: true, encoding: .utf8)
        try VideoFrameSource.moveWithRetry(staged: dir + "/a", destination: dir + "/b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/b"))
        XCTAssertThrowsError(try VideoFrameSource.moveWithRetry(staged: dir + "/none", destination: dir + "/c", attempts: 3, pause: 0.01))
    }

    func testTheNonWaitingCallIsFalseBeforeAndTrueAfter() async throws {
        let video = try h264("nonwait", frames: 24)
        try "12".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await source.waitUntilAvailable(11)
        XCTAssertFalse(source.isAvailable(23), "a frame that is held has not arrived")
        XCTAssertEqual(source.availability(23), .pending)
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await source.waitUntilFinished()
        XCTAssertTrue(source.isAvailable(23))
        XCTAssertEqual(source.availability(23), .available)
    }

    func testCancellingAWaiterLeavesTheExtractionAlone() async throws {
        let video = try h264("cancelwait", frames: 24)
        try "12".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        let task = Task { try await source.waitUntilAvailable(23) }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do { try await task.value; XCTFail("the frame is held") } catch { XCTAssertTrue(error is CancellationError) }
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await source.waitUntilFinished()
        XCTAssertTrue(source.progress.isComplete)
    }

    func testAnFFmpegFailureFailsEveryWaiterInsteadOfHangingThem() async throws {
        let folder = scratch.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let missing = folder.appendingPathComponent("nothing.mov").path
        let source = VideoFrameSource(videoPath: missing, outputFolder: folder.path, format: .tiff16, frameCount: 10,
                                      countIsExact: true, accessKind: .longGOP, times: nil, settings: .sweepOnly, digits: 4,
                                      existingFrames: IndexSet(), createdOutputFolder: false)
        source.start()
        do { try await source.waitUntilAvailable(5); XCTFail("should have failed") } catch {
            XCTAssertFalse(error is CancellationError)
        }
        XCTAssertNotNil(source.progress.error)
        do { try await source.waitUntilAvailable(7); XCTFail("should have failed") } catch {}
    }

    func testACountThatWasTooHighSettlesToTheRealOneAndFailsTheFramesBeyondIt() async throws {
        let video = try h264("short", frames: 24)
        let folder = scratch.appendingPathComponent("short").path
        let source = VideoFrameSource(videoPath: video, outputFolder: folder, format: .tiff16, frameCount: 30, countIsExact: false,
                                      accessKind: .longGOP, times: nil, settings: .sweepOnly, digits: 4,
                                      existingFrames: IndexSet(), createdOutputFolder: false)
        let beyond = Task { try await source.waitUntilAvailable(28) }
        source.start()
        do { try await beyond.value; XCTFail("a frame the video does not have cannot arrive") } catch {
            XCTAssertFalse(error is CancellationError)
        }
        try await source.waitUntilFinished()
        XCTAssertEqual(source.frameCount, 24)
        XCTAssertTrue(source.progress.isComplete)
    }

    func testACountThatWasTooLowGrowsToTheRealOne() async throws {
        let video = try h264("long", frames: 24)
        let folder = scratch.appendingPathComponent("long").path
        let source = VideoFrameSource(videoPath: video, outputFolder: folder, format: .tiff16, frameCount: 20, countIsExact: false,
                                      accessKind: .longGOP, times: nil, settings: .sweepOnly, digits: 4,
                                      existingFrames: IndexSet(), createdOutputFolder: false)
        source.start()
        try await source.waitUntilFinished()
        XCTAssertEqual(source.frameCount, 24)
        XCTAssertEqual(files(in: folder).count, 24)
    }

    // MARK: damaged videos

    private final class Posted: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [StarWarning] = []
        func add(_ warning: StarWarning) { lock.lock(); list.append(warning); lock.unlock() }
        var imports: [StarWarning] {
            lock.lock(); defer { lock.unlock() }
            return list.filter { $0.kind == .videoImportedShort }
        }
    }

    private func collectWarnings() async -> Posted {
        let posted = Posted()
        await StarWarnings.shared.reset()
        await StarWarnings.shared.set { posted.add($0) }
        return posted
    }

    private func stopCollectingWarnings() async {
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.reset()
    }

    func testATruncatedClipWarnsWithBothCountsAndAReopenDoesNotRepeatIt() async throws {
        // the header (with its frame count) first, so that half a file still opens
        let video = try makeVideo("cut", frames: 60, codec: ["-c:v", "prores_ks", "-profile:v", "0", "-pix_fmt", "yuv422p10le",
                                                             "-movflags", "+faststart"])
        let whole = try XCTUnwrap(FileManager.default.contents(atPath: video))
        try whole.prefix(whole.count / 2).write(to: URL(fileURLWithPath: video))

        let posted = await collectWarnings()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        XCTAssertEqual(source.frameCount, 60)
        try await source.waitUntilFinished()
        let imported = source.frameCount
        XCTAssertLessThan(imported, 60)
        XCTAssertEqual(files(in: source.outputFolder).count, imported, "what was decoded is kept")
        XCTAssertEqual(posted.imports.map(\.message),
                       [localized("warning.video_imported_short.message", "clip.mov", imported, 60)])
        let sidecar = FrameExtractionSidecar.read(inFolder: source.outputFolder)
        XCTAssertEqual(sidecar?.complete, true)
        XCTAssertEqual(sidecar?.countIsExact, false)

        await StarWarnings.shared.reset()
        let opened = try await FrameSourceFactory.open(directory: source.outputFolder, supportedImageFileTypes: [".tiff"])
        XCTAssertTrue(opened is DirectoryFrameSource)
        let again = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await again.waitUntilFinished()
        XCTAssertEqual(again.frameCount, imported)
        XCTAssertEqual(posted.imports.count, 1, "a finished folder does not warn again")
        await stopCollectingWarnings()
    }

    func testAWholeClipAndAnEstimatedCountDoNotWarn() async throws {
        let posted = await collectWarnings()
        let whole = try await VideoFrameSource.make(videoPath: try proRes("whole", frames: 24), settings: .sweepOnly)
        try await whole.waitUntilFinished()
        XCTAssertEqual(whole.frameCount, 24)

        let video = try h264("estimate", frames: 24)
        let folder = scratch.appendingPathComponent("estimate_frames").path
        let source = VideoFrameSource(videoPath: video, outputFolder: folder, format: .tiff16, frameCount: 30, countIsExact: false,
                                      accessKind: .longGOP, times: nil, settings: .sweepOnly, digits: 4,
                                      existingFrames: IndexSet(), createdOutputFolder: false)
        source.start()
        try await source.waitUntilFinished()
        XCTAssertEqual(source.frameCount, 24)
        XCTAssertEqual(posted.imports.map(\.message), [])
        await stopCollectingWarnings()
    }

    func testOnlyLinesTaggedAsErrorsCountAsDecodeErrors() {
        let lines = FFmpegErrorLines()
        lines.append(Data("[info] Input #0\nframe=    1\r[prores @ 0x1] [warning] odd\n".utf8))
        lines.append(Data("[h264 @ 0x1] [error] Failed setup for hwaccel\n[prores @ 0x1] [err".utf8))
        XCTAssertFalse(lines.seen)
        lines.append(Data("or] ac tex damaged".utf8))
        lines.finish()
        XCTAssertTrue(lines.seen, "a line split across reads is still one line")
    }

    // MARK: jumps

    /// The command lines a held fake ffmpeg has logged for extractions that seek: the jumps, until the sweep is released.
    private func seeks(in log: String) -> [String] {
        ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n")
          .map(String.init).filter { $0.contains(" -ss ") }
    }

    func testASeekableJumpGetsALaterFrameLongBeforeTheSweepCouldAndItIsBitIdentical() async throws {
        let video = try proRes("jump", frames: 60)
        let fake = try useHeldFFmpeg()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        XCTAssertEqual(source.accessKind, .seekable)
        source.prioritize([50], reason: .userViewing)
        try await source.waitUntilAvailable(50)
        XCTAssertFalse(source.isAvailable(0), "the jump did not run ahead of the sweep (\(source.progress.extracted) frames)")
        XCTAssertLessThanOrEqual(source.progress.extracted, VideoFrameSource.userForwardFrames + 1)
        // Read before the release: the sweep seeks too when it starts again past the jumped frames.
        let jumps = seeks(in: fake.log)
        XCTAssertEqual(jumps.count, 1, "one jump: \(jumps)")
        XCTAssertTrue(jumps.first?.contains("-start_number 51 ") == true, "\(jumps)")
        let inode = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: source.path(forFrame: 50))[.systemFileNumber] as? Int)
        XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
        try await source.waitUntilFinished()
        XCTAssertEqual(files(in: source.outputFolder).count, 60)
        // the sweep ran into the jumped frames and left them as they were
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path(forFrame: 50))[.systemFileNumber] as? Int, inode)

        let expected = try await reference(of: video, copyAs: "jump_reference")
        for file in files(in: source.outputFolder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(source.outputFolder)/\(file)"), expected[file], file)
        }
        XCTAssertEqual(expected.count, 60)
    }

    func testEveryJumpedFrameMatchesAFullExtractionOnVariableFrameRateAndOffsetStartClips() async throws {
        // frames shown at uneven times, and the first one not at zero
        let filter = "setpts='(N/24+2.5+sin(N*1.7)*0.012)/TB'"
        let video = try makeVideo("vfr", frames: 120, filter: filter, container: "mkv",
                                  codec: ["-c:v", "mjpeg", "-q:v", "3", "-pix_fmt", "yuvj422p", "-fps_mode", "vfr"])
        let fake = try useHeldFFmpeg()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        XCTAssertEqual(source.frameCount, 120)
        let wanted = [119, 100, 77, 53, 31, 9]
        for index in wanted { source.prioritize([index], reason: .pipelineSample) }
        // With the sweep held, these can only come by jumps.
        for index in wanted { try await source.waitUntilAvailable(index) }
        XCTAssertFalse(source.isAvailable(0))
        XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
        try await source.waitUntilFinished()
        let expected = try await reference(of: video, copyAs: "vfr_reference")
        XCTAssertEqual(expected.count, 120)
        for file in files(in: source.outputFolder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(source.outputFolder)/\(file)"), expected[file], file)
        }
    }

    func testALongGOPVideoJumpsOnlyForTheUsersFrameAndNotForThePipeline() async throws {
        let video = try h264("gop", frames: 60)
        // Windows cannot run the fake ffmpeg: the rest of the test runs there without it.
        let fake: (log: String, release: String)?
        #if os(Windows)
        fake = nil
        #else
        fake = try useHeldFFmpeg()
        #endif
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        XCTAssertEqual(source.accessKind, .longGOP)
        source.prioritize([50], reason: .pipeline)
        source.prioritize([51], reason: .pipelineSample)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(source.isBeingJumpedTo(50))
        XCTAssertFalse(source.isBeingJumpedTo(51))
        XCTAssertLessThanOrEqual(processCount(containing: source.outputFolder), 1, "only the sweep runs for pipeline requests")

        source.prioritize([45], reason: .userViewing)
        try await source.waitUntilAvailable(45)
        if let fake {
            XCTAssertFalse(source.isAvailable(0), "the jump did not run ahead of the sweep")
            XCTAssertLessThanOrEqual(source.progress.extracted, VideoFrameSource.userForwardFrames + 1)
            // Read before the release: the sweep seeks too when it starts again past the jumped frames.
            let jumps = seeks(in: fake.log)
            XCTAssertEqual(jumps.count, 1, "one jump, for the user's frame: \(jumps)")
            XCTAssertTrue(jumps.first?.contains("-start_number 46 ") == true, "\(jumps)")
            XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
        }
        try await source.waitUntilFinished()
        let expected = try await reference(of: video, copyAs: "gop_reference")
        for file in files(in: source.outputFolder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(source.outputFolder)/\(file)"), expected[file], file)
        }
    }

    func testAnOpenGOPHEVCJumpIsBitIdenticalToTheSweep() async throws {
        let hasX265 = ((try? shellOut(to: ToolPaths.ffmpeg, arguments: ["-hide_banner", "-encoders"])) ?? "").contains("libx265")
        try XCTSkipUnless(hasX265, "this ffmpeg has no x265")
        let video = try makeVideo("hevc", frames: 144, codec: [
          "-c:v", "libx265", "-pix_fmt", "yuv420p", "-x265-params", "open-gop=1:keyint=48:min-keyint=24:log-level=none"])
        let fake = try useHeldFFmpeg()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        source.prioritize([108], reason: .userViewing)
        try await source.waitUntilAvailable(108)
        XCTAssertFalse(source.isAvailable(0), "the frame came by a jump")
        XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
        try await source.waitUntilFinished()
        let expected = try await reference(of: video, copyAs: "hevc_reference")
        var different: [String] = []
        for file in files(in: source.outputFolder) where FileManager.default.contents(atPath: "\(source.outputFolder)/\(file)") != expected[file] {
            different.append(file)
        }
        XCTAssertEqual(different, [], "a jumped frame must be bit-identical to the sweep's")
    }

    func testASecondViewingFrameCancelsAJumpForTheOneTheUserLeft() async throws {
        let video = try h264("replace", frames: 60)
        // no frame from 10 on can arrive, so a jump past it is still running when the user moves on
        try "10".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        try await source.waitUntilAvailable(9)
        source.prioritize([50], reason: .userViewing)
        let started = await waitUntil(20) { source.isBeingJumpedTo(50) }
        XCTAssertTrue(started)
        source.prioritize([30], reason: .userViewing)
        let moved = await waitUntil(20) { source.isBeingJumpedTo(30) }
        XCTAssertTrue(moved)
        XCTAssertFalse(source.isBeingJumpedTo(50), "the jump for the frame the user left was replaced")
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await source.waitUntilFinished()
    }

    func testTheNumberOfFFmpegProcessesNeverExceedsTheSweepPlusTheLimit() async throws {
        let video = try proRes("limit", frames: 96)
        let fake = try useHeldFFmpeg(holdingJumps: true)
        for limit in [0, 2] {
            try? FileManager.default.removeItem(atPath: fake.release)
            let copy = scratch.appendingPathComponent("limit\(limit)")
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            let path = copy.appendingPathComponent("clip.mov").path
            try FileManager.default.copyItem(atPath: video, toPath: path)
            let source = try await VideoFrameSource.make(
              videoPath: path, settings: FrameExtractionSettings(maxJumpWorkers: limit, maxLongGOPJumpWorkers: 1))
            for index in stride(from: 90, to: 10, by: -10) { source.prioritize([index], reason: .pipelineSample) }
            // held, so every ffmpeg that is started is still there to be counted
            let full = await waitUntil(20) { self.processCount(containing: source.outputFolder) == 1 + limit }
            XCTAssertTrue(full, "limit \(limit): \(processCount(containing: source.outputFolder)) processes")
            var peak = processCount(containing: source.outputFolder)
            XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
            while !source.progress.isComplete && source.progress.error == nil {
                peak = max(peak, processCount(containing: source.outputFolder))
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try await source.waitUntilFinished()
            XCTAssertLessThanOrEqual(peak, 1 + limit, "limit \(limit)")
            let idle = await waitUntil(10) { self.processCount(containing: source.outputFolder) == 0 }
            XCTAssertTrue(idle, "an idle source has no ffmpeg")
        }
    }

    // MARK: a slow timestamp table

    /// Points the tools at a folder of the shipped pair, linked, with `name` replaced by a shell `script`.
    private func useFake(_ name: String, script: String) throws {
        let tools = scratch.appendingPathComponent("tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for tool in ["ffmpeg", "ffprobe"] where !FileManager.default.fileExists(atPath: tools.appendingPathComponent(tool).path) {
            try FileManager.default.createSymbolicLink(
              at: tools.appendingPathComponent(tool), withDestinationURL: shippedToolsDirectory.appendingPathComponent(tool))
        }
        let fake = tools.appendingPathComponent(name).path
        // the link goes first, so that the script is not written through it
        try FileManager.default.removeItem(atPath: fake)
        try script.write(toFile: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
        setenv(ToolPaths.directoryOverrideVariable, tools.path, 1)
    }

    /// Points the tools at a folder whose ffprobe, asked for the timestamp table, writes its pid and then waits until `release`
    /// exists (30 s at most) before answering as the real one would.  Everything else it answers at once.
    private func useSlowTableFFprobe() throws -> (pidFile: String, release: String) {
        #if os(Windows)
        throw XCTSkip("the fake ffprobe is a shell script")
        #else
        let pidFile = scratch.appendingPathComponent("ffprobe.pid").path
        let release = scratch.appendingPathComponent("ffprobe.release").path
        let real = shippedToolsDirectory.appendingPathComponent("ffprobe").path
        try useFake("ffprobe", script: """
          #!/bin/sh
          case "$*" in
          *packet=pts_time*)
              echo $$ > '\(pidFile).tmp' && mv '\(pidFile).tmp' '\(pidFile)'
              i=0
              while [ ! -e '\(release)' ] && [ $i -lt 600 ]; do sleep 0.05; i=$((i+1)); done
              ;;
          esac
          exec '\(real)' "$@"
          """)
        return (pidFile, release)
        #endif
    }

    private func pid(in file: String) async throws -> Int32 {
        let written = await waitUntil(20) { FileManager.default.fileExists(atPath: file) }
        XCTAssertTrue(written, "the timestamp table was not asked for")
        return try XCTUnwrap(Int32(String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func isAlive(_ pid: Int32) -> Bool {
        #if os(Windows)
        return false
        #else
        return kill(pid, 0) == 0
        #endif
    }

    func testTheFirstFrameArrivesBeforeTheTimestampTableAndJumpsWorkOnceItIsThere() async throws {
        let video = try proRes("slowtable", frames: 60)
        let fake = try useSlowTableFFprobe()
        let sweep = try useHeldFFmpeg(afterFirstFrame: true)
        let started = Date()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        try await source.waitUntilAvailable(0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "waited for the timestamp table")
        let ffprobe = try await pid(in: fake.pidFile)
        source.prioritize([50], reason: .userViewing)
        XCTAssertTrue(isAlive(ffprobe), "the table is still being read")
        XCTAssertFalse(source.isBeingJumpedTo(50), "no jump without a table")

        XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
        try await source.waitUntilAvailable(50)
        XCTAssertFalse(source.isAvailable(1), "the jump did not run ahead of the sweep")
        XCTAssertLessThanOrEqual(source.progress.extracted, VideoFrameSource.userForwardFrames + 2, "frame 0 and the jump")
        let jumps = seeks(in: sweep.log)
        XCTAssertEqual(jumps.count, 1, "one jump: \(jumps)")
        XCTAssertTrue(jumps.first?.contains("-start_number 51 ") == true, "\(jumps)")
        XCTAssertTrue(FileManager.default.createFile(atPath: sweep.release, contents: nil))
        try await source.waitUntilFinished()
        let expected = try await reference(of: video, copyAs: "slowtable_reference")
        XCTAssertEqual(expected.count, 60)
        for file in files(in: source.outputFolder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(source.outputFolder)/\(file)"), expected[file], file)
        }
    }

    /// An mkv has no frame count in its header, so `make` has to wait for the table.
    func testCancellingWhileTheTimestampTableIsReadReturnsAtOnceAndEndsTheChild() async throws {
        let video = try makeVideo("cancel", frames: 24, container: "mkv",
                                  codec: ["-c:v", "mjpeg", "-q:v", "3", "-pix_fmt", "yuvj422p"])
        let fake = try useSlowTableFFprobe()
        let making = Task { try await VideoFrameSource.make(videoPath: video, settings: .default) }
        let ffprobe = try await pid(in: fake.pidFile)
        let cancelled = Date()
        making.cancel()
        do {
            _ = try await making.value
            XCTFail("a cancelled make returns no source")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 1)
        // Waited for: a killed child answers `kill(pid, 0)` until it has been reaped, which on Linux can be after `make` has
        // returned.  Under the 30 s after which the fake ends by itself, so a child that was not killed still fails this.
        let ended = await waitUntil(20) { !self.isAlive(ffprobe) }
        XCTAssertTrue(ended, "the cancel left the ffprobe running")
        XCTAssertFalse(FileManager.default.fileExists(atPath: VideoFrameSource.outputFolder(forVideoAt: video)))
    }

    func testStoppingAndQuittingEndTheBackgroundTableRead() async throws {
        let video = try proRes("stoptable", frames: 24)
        // held, so that no extraction can finish: finishing ends the table read by itself
        try "1".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let fake = try useSlowTableFFprobe()
        defer {
            FFmpegRun.resetAfterTerminateForTesting()
            ChildCancellation.resetAfterTerminateForTesting()
        }
        // For each read that has ended, whether it came back with no table: the fake answers by itself after 30 s, so only a
        // read that was cut short has none.
        let reads = LockedBox([Bool]())
        let original = VideoFrameSource.timesReader
        defer { VideoFrameSource.timesReader = original }
        VideoFrameSource.timesReader = { path, expected in
            let table = original(path, expected)
            reads.withValue { $0.append(table == nil) }
            return table
        }
        let ends: [(String, (VideoFrameSource) -> Void)] = [
          ("stop", { $0.stop() }),
          ("quit", { _ in FFmpegProcesses.terminateAllNow() }),
        ]
        for (number, (name, end)) in ends.enumerated() {
            try? FileManager.default.removeItem(atPath: fake.pidFile)
            let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
            let ffprobe = try await pid(in: fake.pidFile)
            // Ended with a frame already in the folder, however slow the machine.
            try await source.waitUntilAvailable(0)
            XCTAssertTrue(isAlive(ffprobe), "the table is still being read")
            end(source)
            // Not by the pid: a killed child answers `kill(pid, 0)` until it has been reaped.
            let ended = await waitUntil { reads.get().count > number }
            XCTAssertTrue(ended, "\(name) did not end the table read")
            XCTAssertEqual(reads.get().last, true, "\(name) left the ffprobe to answer")
            await source.stopAndWaitForTheWriters()
            // Frames left behind would make the next `make` a resume, which waits for the table before it returns.
            try FileManager.default.removeItem(atPath: source.outputFolder)
        }
    }

    /// A caller takes the folder back as soon as this returns, so no worker may still be about to remove its staging folder
    /// from it: on Linux a recursive removal that has an entry go from underneath it throws.
    func testStopAndWaitReturnsOnlyOnceTheWorkersHaveLeftTheFolder() async throws {
        let video = try proRes("stopwait", frames: 24)
        _ = try useHeldFFmpeg()
        let original = VideoFrameSource.workerExitGate
        defer { VideoFrameSource.workerExitGate = original }
        VideoFrameSource.workerExitGate = { try? await Task.sleep(nanoseconds: 500_000_000) }
        let source = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        let staging = "\(source.outputFolder)/\(VideoFrameSource.stagingFolderName)"
        let folders = { (try? FileManager.default.contentsOfDirectory(atPath: staging)) ?? [] }
        let launched = await waitUntil(20) { !folders().isEmpty }
        XCTAssertTrue(launched, "no worker was launched")

        await source.stopAndWaitForTheWriters()
        XCTAssertEqual(folders(), [], "a worker had yet to remove its staging folder")
        try FileManager.default.removeItem(atPath: source.outputFolder)
    }

    /// Points the tools at a folder whose ffmpeg logs each command line.  A sweep (an extraction with no `-ss`) then waits
    /// until `release` exists (30 s at most), so whatever is decided while it is held is decided before any frame arrives,
    /// or, with `afterFirstFrame`, any frame but the first.  `holdingJumps` makes an extraction with `-ss` wait too.
    private func useHeldFFmpeg(afterFirstFrame: Bool = false,
                               holdingJumps: Bool = false) throws -> (log: String, release: String) {
        #if os(Windows)
        throw XCTSkip("the fake ffmpeg is a shell script")
        #else
        let log = scratch.appendingPathComponent("ffmpeg.log").path
        let release = scratch.appendingPathComponent("ffmpeg.release").path
        let real = shippedToolsDirectory.appendingPathComponent("ffmpeg").path
        // the same command line with `-frames:v 1` put before the output
        let firstFrame = """
          (   n=$#; k=1
              for a do
                  shift
                  [ $k -eq $n ] && set -- "$@" -frames:v 1
                  set -- "$@" "$a"
                  k=$((k+1))
              done
              '\(real)' "$@" )
          """
        try useFake("ffmpeg", script: """
          #!/bin/sh
          echo "$*" >> '\(log)'
          held() {
              i=0
              while [ ! -e '\(release)' ] && [ $i -lt 600 ]; do sleep 0.05; i=$((i+1)); done
          }
          case "$*" in
          *' -ss '*) \(holdingJumps ? "held" : ":") ;;
          *-fps_mode*)
              \(afterFirstFrame ? firstFrame : ":")
              held
              ;;
          esac
          exec '\(real)' "$@"
          """)
        return (log, release)
        #endif
    }

    /// The wrong table is long enough to seek to the frame asked for, five frames off, so using it would start a jump.  The
    /// right table goes first, to show that a jump is seen here when a table is used.
    func testATimestampTableThatDisagreesWithTheCountIsIgnored() async throws {
        let right = try proRes("agree", frames: 48)
        let wrong = try proRes("disagree", frames: 48)
        let table = try XCTUnwrap(VideoFrameTimes.read(videoAt: right, expectedFrames: 48))
        let short = VideoFrameTimes(times: Array(table.times.dropFirst(5)), startTime: table.startTime)
        XCTAssertEqual(short.count, 43)
        let fake = try useHeldFFmpeg()
        let original = VideoFrameSource.timesReader
        defer { VideoFrameSource.timesReader = original }

        for (video, answer, used) in [(right, table, true), (wrong, short, false)] {
            try? FileManager.default.removeItem(atPath: fake.log)
            try? FileManager.default.removeItem(atPath: fake.release)
            let asked = LockedBox(false)
            VideoFrameSource.timesReader = { _, _ in
                asked.set(true)
                return answer
            }
            let jumped: () -> Bool = { (try? String(contentsOfFile: fake.log, encoding: .utf8))?.contains(" -ss ") == true }
            let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
            let wasAsked = await waitUntil(20) { asked.get() }
            XCTAssertTrue(wasAsked)
            source.prioritize([30], reason: .userViewing)
            // With the sweep held, only the table decides whether there is a jump.
            let sawJump = await waitUntil(used ? 20 : 2, jumped)
            XCTAssertEqual(sawJump, used, used ? "the jump was not seen" : "jumped by a table of another length")

            XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil))
            try await source.waitUntilFinished()
            XCTAssertEqual(source.frameCount, 48)
            XCTAssertEqual(files(in: source.outputFolder).count, 48)
            XCTAssertNil(source.progress.error)
            XCTAssertEqual(jumped(), used)
        }
        let expected = try await reference(of: wrong, copyAs: "disagree_reference")
        let folder = VideoFrameSource.outputFolder(forVideoAt: wrong)
        for file in files(in: folder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/\(file)"), expected[file], file)
        }
    }

    // MARK: resume and tiff compression

    /// An extraction stopped with exactly 41 frames in place, returning the frames folder it left behind.  ffmpeg can finish
    /// the whole clip before a `stop()` takes effect, so the frames from 41 on are held (see `heldFromFrame`).  The hold file
    /// is left in place, for the caller to remove once it has looked at what is there.
    private func stoppedExtraction(of video: String) async throws -> String {
        try "41".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let first = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly, requireExactCount: false)
        try await first.waitUntilAvailable(40)
        await first.stopAndWaitForTheWriters()
        return first.outputFolder
    }

    func testAStoppedExtractionResumesFromTheFramesThatAreThere() async throws {
        try await checkResume("resume", settings: .default, requireExactCount: true)
    }

    /// What `decodeVideo` uses: no jumps and no exact count asked for, so the first probe reads no timestamp table.
    func testAStoppedSweepOnlyExtractionResumesWithTheRightPictures() async throws {
        try await checkResume("resume_sweep", settings: .sweepOnly, requireExactCount: false)
    }

    private func checkResume(_ name: String, settings: FrameExtractionSettings, requireExactCount: Bool) async throws {
        let video = try h264(name, frames: 60)
        let folder = try await stoppedExtraction(of: video)
        let before = files(in: folder)
        XCTAssertEqual(before.count, 41)
        XCTAssertEqual(FrameExtractionSidecar.read(inFolder: folder)?.complete, false)
        let stamps = Dictionary(uniqueKeysWithValues: before.map { name in
            (name, (try? FileManager.default.attributesOfItem(atPath: "\(folder)/\(name)")[.systemFileNumber] as? Int) ?? -1)
        })

        let second = try await VideoFrameSource.make(videoPath: video, settings: settings, requireExactCount: requireExactCount)
        XCTAssertEqual(second.availableFrames.count, before.count, "what is on disk is trusted")
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await second.waitUntilFinished()
        XCTAssertEqual(files(in: folder).count, 60)
        for (name, inode) in stamps {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: "\(folder)/\(name)")[.systemFileNumber] as? Int, inode,
                           "\(name) was rewritten")
        }
        let expected = try await reference(of: video, copyAs: "\(name)_reference")
        XCTAssertEqual(expected.count, 60)
        for file in files(in: folder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/\(file)"), expected[file], file)
        }
        // and the factory sees a complete folder as an ordinary image sequence
        let opened = try await FrameSourceFactory.open(directory: folder, supportedImageFileTypes: [".tiff"])
        XCTAssertTrue(opened is DirectoryFrameSource)
    }

    func testAResumeWithoutATimestampTableStartsOver() async throws {
        let video = try h264("notable", frames: 60)
        let folder = try await stoppedExtraction(of: video)
        XCTAssertEqual(files(in: folder).count, 41)
        XCTAssertTrue(FileManager.default.createFile(atPath: "\(folder)/notes.txt", contents: Data([1, 2, 3])))

        let original = VideoFrameSource.timesReader
        defer { VideoFrameSource.timesReader = original }
        VideoFrameSource.timesReader = { _, _ in nil }
        // held from the first frame, so none of the new ones can be in place when they are counted
        try "0".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let second = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly, requireExactCount: false)
        XCTAssertEqual(second.availableFrames.count, 0, "frames that cannot be carried on from are made again")
        try FileManager.default.removeItem(atPath: video + ".hold")
        try await second.waitUntilFinished()

        let expected = try await reference(of: video, copyAs: "notable_reference")
        XCTAssertEqual(expected.count, 60)
        XCTAssertEqual(files(in: folder).count, 60)
        for file in files(in: folder) {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/\(file)"), expected[file], file)
        }
        XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/notes.txt"), Data([1, 2, 3]))
    }

    func testAStartPartWayWithNoSeekTimeFailsInsteadOfSeekingToTheStart() async throws {
        let video = try h264("noseek", frames: 24)
        let folder = scratch.appendingPathComponent("noseek_frames").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let source = VideoFrameSource(videoPath: video, outputFolder: folder, format: .tiff16, frameCount: 24, countIsExact: true,
                                      accessKind: .longGOP, times: nil, settings: .sweepOnly, digits: 4,
                                      existingFrames: IndexSet(0..<12), createdOutputFolder: false)
        source.start()
        do { try await source.waitUntilAvailable(12); XCTFail("should have failed") } catch {
            XCTAssertFalse(error is CancellationError)
        }
        XCTAssertEqual(files(in: folder), [], "nothing is written under a later frame number")
    }

    func testAnotherFormatReExtractsInsteadOfReusingTheOldFrames() async throws {
        let video = try proRes("reformat", frames: 6)
        let first = try await VideoFrameSource.make(videoPath: video, format: .jpeg, settings: .sweepOnly)
        try await first.waitUntilFinished()
        let folder = first.outputFolder
        XCTAssertEqual(files(in: folder).filter { $0.hasSuffix(".jpg") }.count, 6)

        let second = try await VideoFrameSource.make(videoPath: video, format: .tiff16, settings: .sweepOnly)
        XCTAssertEqual(second.availableFrames.count, 0, "nothing of the old format is reused")
        try await second.waitUntilFinished()
        XCTAssertEqual(files(in: folder).filter { $0.hasSuffix(".jpg") }.count, 0)
        XCTAssertEqual(files(in: folder).filter { $0.hasSuffix(".tiff") }.count, 6)
        XCTAssertEqual(FrameExtractionSidecar.read(inFolder: folder)?.format.kind, .tiff16)
    }

    func testTheSameFormatStillResumes() async throws {
        let video = try proRes("sameformat", frames: 6)
        let first = try await VideoFrameSource.make(videoPath: video, format: .jpeg, settings: .sweepOnly)
        try await first.waitUntilFinished()
        let second = try await VideoFrameSource.make(videoPath: video, format: .jpeg, settings: .sweepOnly)
        XCTAssertEqual(second.availableFrames.count, 6)
        try await second.waitUntilFinished()
    }

    func testADifferentQualityOrCompressionIsADifferentFormat() {
        XCTAssertTrue(FrameDecodeFormat.jpeg.producesSameFrames(as: .jpeg))
        XCTAssertFalse(FrameDecodeFormat.jpeg.producesSameFrames(as: FrameDecodeFormat(kind: .jpeg, jpegQuality: 90)))
        XCTAssertFalse(FrameDecodeFormat.jpeg.producesSameFrames(as: .tiff8))
        XCTAssertFalse(FrameDecodeFormat.tiff16.producesSameFrames(as: .tiff8))
        XCTAssertTrue(FrameDecodeFormat.tiff16.producesSameFrames(as: FrameDecodeFormat(kind: .tiff16, jpegQuality: 10)))
        XCTAssertFalse(FrameDecodeFormat.tiff16.producesSameFrames(as: FrameDecodeFormat(kind: .tiff16, tiffCompression: .none)))
    }

    func testTheFactoryResumesAnIncompleteFolderAndOpensAGoneVideoAsItIs() async throws {
        let video = try h264("factory", frames: 60)
        // held for the whole test, so that neither extraction can complete the folder
        try "21".write(toFile: video + ".hold", atomically: true, encoding: .utf8)
        let first = try await VideoFrameSource.make(videoPath: video, settings: .sweepOnly)
        try await first.waitUntilAvailable(20)
        await first.stopAndWaitForTheWriters()
        let folder = first.outputFolder
        XCTAssertFalse(FrameSourceFactory.isIncompleteAndUnresumable(directory: folder))
        let resumed = try await FrameSourceFactory.open(directory: folder, supportedImageFileTypes: [".tiff"])
        let resumedVideo = try XCTUnwrap(resumed as? VideoFrameSource)
        await resumedVideo.stopAndWaitForTheWriters()

        try FileManager.default.removeItem(atPath: video)
        XCTAssertTrue(FrameSourceFactory.isIncompleteAndUnresumable(directory: folder))
        let asIs = try await FrameSourceFactory.open(directory: folder, supportedImageFileTypes: [".tiff"])
        XCTAssertTrue(asIs is DirectoryFrameSource)
        XCTAssertGreaterThan(asIs.frameCount, 0)
    }

    func testFramesGoUnderTheChosenParentFolderWhenOneIsGiven() {
        XCTAssertEqual(VideoFrameSource.outputFolder(forVideoAt: "/videos/night.mov"), "/videos/night")
        XCTAssertEqual(VideoFrameSource.outputFolder(forVideoAt: "/videos/night.mov", in: "/Volumes/big/work"), "/Volumes/big/work/night")
    }

    func testAFolderOfOtherImagesIsNotOverwrittenByAnImport() async throws {
        let video = try h264("clash", frames: 24)
        let folder = VideoFrameSource.outputFolder(forVideoAt: video)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: "\(folder)/image_0001.tiff", contents: Data([1, 2, 3])))
        do { _ = try await VideoFrameSource.make(videoPath: video); XCTFail("should refuse") } catch {}
        XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/image_0001.tiff"), Data([1, 2, 3]))
    }

    /// The TIFF compression tag (259) of a file's first directory.
    private func tiffCompressionTag(of path: String) throws -> Int {
        let data = try XCTUnwrap(FileManager.default.contents(atPath: path))
        let little = data[0] == 0x49
        func u16(_ o: Int) -> Int { little ? Int(data[o]) | Int(data[o + 1]) << 8 : Int(data[o]) << 8 | Int(data[o + 1]) }
        func u32(_ o: Int) -> Int { little ? u16(o) | u16(o + 2) << 16 : u16(o) << 16 | u16(o + 2) }
        let directory = u32(4)
        for entry in 0..<u16(directory) {
            let offset = directory + 2 + entry * 12
            if u16(offset) == 259 { return u16(offset + 8) }
        }
        XCTFail("no compression tag")
        return -1
    }

    func testTIFFCompressionIsWhatTheImportAskedFor() async throws {
        let video = try h264("tiff", frames: 12)
        var sizes: [FrameDecodeFormat.TIFFCompression: Int] = [:]
        var pixels: [FrameDecodeFormat.TIFFCompression: Data] = [:]
        for compression in FrameDecodeFormat.TIFFCompression.allCases {
            let copy = scratch.appendingPathComponent("tiff_\(compression.rawValue)")
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            let path = copy.appendingPathComponent("clip.mp4").path
            try FileManager.default.copyItem(atPath: video, toPath: path)
            let (directory, _) = try await decodeVideo(
              named: path, format: FrameDecodeFormat(kind: .tiff16, tiffCompression: compression)) { _, _, _ in }
            let file = "\(directory)/image_0005.tiff"
            XCTAssertEqual(try tiffCompressionTag(of: file), compression == .none ? 1 : 32773, "\(compression)")
            sizes[compression] = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int)
            let image = try XCTUnwrap(PixelatedImage(filename: file))
            guard case .sixteenBit(let buffer) = image.imageData else { return XCTFail("16 bit expected") }
            pixels[compression] = Data(buffer: buffer)
        }
        XCTAssertEqual(sizes[.none], 640 * 360 * 6 + (sizes[.none]! - 640 * 360 * 6), "uncompressed is exactly the pixels plus a header")
        XCTAssertLessThan(sizes[.none]! - 640 * 360 * 6, 4096)
        XCTAssertLessThanOrEqual(sizes[.packBits]!, sizes[.none]! + sizes[.none]! / 50)
        XCTAssertEqual(pixels[.none], pixels[.packBits], "both decode to identical pixels")
    }

    /// A user who scrolls about while the video is extracted must not wedge it: whatever was asked for first, the rest still arrives.
    func testScrollingAboutDoesNotStopTheRestOfTheExtraction() async throws {
        let video = try proRes("scroll", frames: 240)
        let fake = try useHeldFFmpeg()
        let source = try await VideoFrameSource.make(videoPath: video, settings: .default)
        var generator = SystemRandomNumberGenerator()
        for scroll in 0..<30 {
            // the first half while the sweep has yet to produce anything, the rest with it running
            if scroll == 15 { XCTAssertTrue(FileManager.default.createFile(atPath: fake.release, contents: nil)) }
            let viewing = Int.random(in: 0..<240, using: &generator)
            source.prioritize([viewing], reason: .userViewing)
            source.prioritize(Array(max(0, viewing - 8)...min(239, viewing + 8)), reason: .userNearby)
            if Bool.random() { source.prioritize([Int.random(in: 0..<240)], reason: .pipeline) }
            try await Task.sleep(nanoseconds: UInt64.random(in: 20_000_000...400_000_000))
        }
        // now the user stops: everything has to come
        let finished = await waitUntil(120) { source.progress.isComplete }
        XCTAssertTrue(finished, "extraction stuck at \(source.progress.extracted) of 240 (sweep head \(String(describing: source.sweepHead)), ffmpeg processes: \(processCount(containing: source.outputFolder)))")
    }
}

/// Which ffmpegs the start-up cleanup kills, over a sample `ps -axo pid=,ppid=,command=` listing.  Pure: needs no ffmpeg.
final class OrphanedFFmpegDecisionTests: XCTestCase {

    private let marker = "/frames/.extracting/"
    private let me: Int32 = 500

    private func ffmpeg(_ pid: Int, parent: Int, folder: String = "/frames") -> String {
        "  \(pid)  \(parent) /opt/star/ffmpeg -i /v/a.mov \(folder)/.extracting/ab12cd34-0/image_%04d.tiff"
    }

    func testAnFFmpegWhoseParentIsAnotherLiveProcessIsNotAnOrphan() {
        let listing = [
            "    1     0 /sbin/launchd",
            "  700     1 /Applications/star.app/Contents/MacOS/star",
            ffmpeg(701, parent: 700),
            "  500     1 /Applications/star.app/Contents/MacOS/star",
        ].joined(separator: "\n")
        XCTAssertEqual(VideoFrameSource.orphanedFFmpegPids(inListing: listing, stagingMarker: marker, ownPid: me), [])
    }

    func testAnOrphanInAFolderWithAPercentSignIsStillFound() {
        let listing = [
            "    1     0 /sbin/launchd",
            "  702     1 /opt/star/ffmpeg -i /v/100% x/a.mov /v/100%% x/.extracting/abc-0/image_%04d.tiff",
        ].joined(separator: "\n")
        XCTAssertEqual(VideoFrameSource.orphanedFFmpegPids(
            inListing: listing, stagingMarker: FrameDecodeFormat.image2Escaped("/v/100% x/.extracting/"), ownPid: me), [702])
    }

    func testAnFFmpegReparentedToInitOrWithADeadParentIsAnOrphan() {
        let listing = [
            "    1     0 /sbin/launchd",
            "  700     1 /Applications/star.app/Contents/MacOS/star",
            ffmpeg(701, parent: 700),     // another star's, alive: spared
            ffmpeg(702, parent: 1),       // reparented to launchd: its star is gone
            ffmpeg(703, parent: 999),     // 999 is not running
            ffmpeg(704, parent: 500),     // an earlier source of this process
            ffmpeg(500, parent: 700),     // our own pid is never a target
            ffmpeg(705, parent: 1, folder: "/other"),   // another folder
            "  706     1 /usr/bin/vi /frames/.extracting/notes",   // not an ffmpeg
        ].joined(separator: "\n")
        XCTAssertEqual(VideoFrameSource.orphanedFFmpegPids(inListing: listing, stagingMarker: marker, ownPid: me), [702, 703, 704])
    }
}

/// Which staging folders are taken for abandoned.  Needs no ffmpeg.
final class ExtractionStagingTests: XCTestCase {

    private var root: String!

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "staging-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func make(_ names: [String]) throws {
        for name in names {
            try FileManager.default.createDirectory(atPath: "\(root!)/\(name)", withIntermediateDirectories: true)
        }
    }

    private func left() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
    }

    func testOnlyOwnDeadAndUnwrittenFoldersAreRemoved() throws {
        let kept = ["700-aaaaaaaa-0",     // another live star
                    "500-bbbbbbbb-1",     // another source of this process
                    "cccccccc-0"]         // no owner, but being written
        try make(kept + ["500-mine-0", "900-dddddddd-0", "12345678-0"])
        var asked: [String] = []
        ExtractionStaging.removeAbandoned(inRoot: root, ownToken: "mine", ownPid: 500, isAlive: { $0 == 700 }) { names in
            asked = names
            return ["cccccccc-0"]
        }
        XCTAssertEqual(left(), Set(kept))
        XCTAssertEqual(Set(asked), ["cccccccc-0", "12345678-0"])
    }

    func testTheRootGoesOnceNothingIsLeftInIt() throws {
        try make(["900-dddddddd-0"])
        ExtractionStaging.removeAbandoned(inRoot: root, ownToken: "mine", ownPid: 500, isAlive: { _ in false }) { _ in [] }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root))
    }

    func testAnUnownedFolderIsInUseOnlyWhileALiveStarsFFmpegWritesThere() {
        let marker = "/frames/.extracting/cccccccc-0/"
        let command = "/opt/star/ffmpeg -i /v/a.mov \(marker)image_%04d.tiff"
        func written(_ lines: [String]) -> Bool {
            VideoFrameSource.isBeingWritten(inListing: lines.joined(separator: "\n"), stagingMarker: marker, ownPid: 500)
        }
        XCTAssertTrue(written(["700 1 /opt/star/star", "701 700 \(command)"]))
        XCTAssertFalse(written(["702 1 \(command)"]), "an orphan's star is gone")
        XCTAssertFalse(written(["700 1 /opt/star/star", "701 700 /opt/star/ffmpeg -i /v/a.mov /other/image_%04d.tiff"]))
    }

    func testALiveOwnerIsAnotherLiveProcessOrAnotherSourceOfThisOne() throws {
        func hasOwner(_ token: String?) -> Bool {
            ExtractionStaging.hasLiveOwner(inRoot: root, countingOwnProcessExcept: token, ownPid: 500, isAlive: { $0 == 700 })
        }
        XCTAssertFalse(hasOwner("mine"), "an empty root")
        try make(["900-dddddddd-0", "500-mine-0", "cccccccc-0", "12345678-0"])
        XCTAssertFalse(hasOwner("mine"), "a dead owner, its own token and unowned names")
        XCTAssertFalse(hasOwner(nil), "this process does not count without a token")
        try make(["500-bbbbbbbb-1"])
        XCTAssertTrue(hasOwner("mine"), "another source of this process")
        XCTAssertFalse(hasOwner(nil))
        try FileManager.default.removeItem(atPath: "\(root!)/500-bbbbbbbb-1")
        try make(["700-aaaaaaaa-0"])
        XCTAssertTrue(hasOwner("mine"), "another live process")
        XCTAssertTrue(hasOwner(nil))
    }

    func testAMissingRootHasNoLiveOwner() {
        XCTAssertFalse(ExtractionStaging.hasLiveOwner(inRoot: "\(root!)/nothing", countingOwnProcessExcept: "mine",
                                                      isAlive: { _ in true }))
    }

    #if !os(Windows)
    private func source(in folder: String, createdOutputFolder: Bool) -> VideoFrameSource {
        VideoFrameSource(videoPath: "\(folder).mov", outputFolder: folder, format: .tiff16, frameCount: 1,
                         countIsExact: true, accessKind: .seekable, times: nil, settings: .default, digits: 4,
                         existingFrames: IndexSet(), createdOutputFolder: createdOutputFolder)
    }

    func testTakingBackTheFramesFolderKeepsItWhileAnotherStarExtractsIntoIt() throws {
        let folder = "\(root!)/frames"
        let staging = "\(folder)/\(VideoFrameSource.stagingFolderName)"
        let frame = "\(folder)/image_0001.tiff"
        // the parent of the test run is a live process that is not this one
        let other = "\(staging)/\(ExtractionStaging.folderName(pid: getppid(), token: "aaaaaaaa", worker: 0))"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: frame))

        XCTAssertTrue(source(in: folder, createdOutputFolder: true).takeBackOutputFolder())
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other))

        try FileManager.default.removeItem(atPath: other)
        let dead = "\(staging)/\(ExtractionStaging.folderName(pid: Int32.max - 1, token: "bbbbbbbb", worker: 0))"
        try FileManager.default.createDirectory(atPath: dead, withIntermediateDirectories: true)

        XCTAssertTrue(source(in: folder, createdOutputFolder: false).takeBackOutputFolder())
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame), "a folder this source did not make stays")

        XCTAssertTrue(source(in: folder, createdOutputFolder: true).takeBackOutputFolder())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
    }
    #endif
}
