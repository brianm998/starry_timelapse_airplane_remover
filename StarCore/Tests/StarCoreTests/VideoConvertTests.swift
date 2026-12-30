import XCTest
@testable import StarCore

/// star's video path run against the ffmpeg and ffprobe it actually ships: the pair
/// `ffmpeg/build.sh --install` leaves in the repository's external_binaries/bin.
///
/// Skipped when that pair has not been built, which is a fresh checkout's normal state; a
/// machine that has built it (or CI that has fetched it) gets the real thing, so a build of
/// ffmpeg that cannot run here, or that lost an encoder star offers, fails these.
final class VideoConvertTests: XCTestCase {

    /// <repo>/external_binaries/bin, found from this file's own location.
    private var shippedToolsDirectory: URL {
        URL(fileURLWithPath: #filePath)
          .deletingLastPathComponent()   // StarCoreTests
          .deletingLastPathComponent()   // Tests
          .deletingLastPathComponent()   // StarCore
          .deletingLastPathComponent()   // <repo>
          .appendingPathComponent("external_binaries")
          .appendingPathComponent("bin")
    }

    private var scratch: URL!
    private var previousOverride: String?

    override func setUpWithError() throws {
        let directory = shippedToolsDirectory
        let ffmpeg = directory.appendingPathComponent(ToolPaths.fileName(of: "ffmpeg")).path
        let ffprobe = directory.appendingPathComponent(ToolPaths.fileName(of: "ffprobe")).path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: ffmpeg) && FileManager.default.fileExists(atPath: ffprobe),
                          "ffmpeg is not built here; run ffmpeg/build.sh --install")

        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        setenv(ToolPaths.directoryOverrideVariable, directory.path, 1)

        scratch = FileManager.default.temporaryDirectory
          .appendingPathComponent("VideoConvertTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let previousOverride {
            setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1)
        } else {
            unsetenv(ToolPaths.directoryOverrideVariable)
        }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func ffmpeg(_ arguments: [String]) throws {
        var all = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"]
        all += arguments
        _ = try shellOut(to: ToolPaths.ffmpeg, arguments: all, timeout: nil)
    }

    /// 24 frames with a sine-wave audio track, the way a camera file has both.
    private func makeSourceVideo() throws -> String {
        let path = scratch.appendingPathComponent("source.mp4").path
        try ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
                    "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                    "-frames:v", "24", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-shortest", path])
        return path
    }

    // MARK: -

    /// NTSC rates are fractions; keeping only the numerator imported 29.97 fps as 30000 fps.
    func testAnNTSCVideoIsReadAtItsRealFrameRate() async throws {
        let path = scratch.appendingPathComponent("ntsc.mp4").path
        try ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=64x64:rate=30000/1001",
                    "-frames:v", "12", "-c:v", "libx264", "-pix_fmt", "yuv420p", path])

        let info = try await readVideoInfo(named: path, outputFolder: scratch.path)
        XCTAssertEqual(info.frameRate, .fps_29_97)
    }

    /// The regression this whole directory exists for: the shipped tools can be started on
    /// this machine.  An x86_64-only ffmpeg on an Apple silicon Mac without Rosetta fails here
    /// with a message that says so.
    func testTheShippedToolsCanBeRunOnThisMachine() throws {
        XCTAssertTrue(ToolPaths.isAvailable, "tools not found at \(ToolPaths.ffmpeg)")
        for tool in [ToolPaths.ffmpeg, ToolPaths.ffprobe] {
            XCTAssertNil(ToolPaths.problem(with: tool))
            let version = try shellOut(to: tool, arguments: ["-hide_banner", "-version"])
            XCTAssertTrue(version.contains("-star"), "\(tool) is not star's own build: \(version.prefix(80))")
        }
    }

    func testDecodingAVideoProducesTheFramesTheAudioAndTheDescription() async throws {
        let video = try makeSourceVideo()

        let progressed = ProgressCounter()
        let (directory, info) = try await decodeVideo(named: video) { frame, _, _ in
            progressed.note(frame)
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
        XCTAssertEqual(files.filter { $0.hasPrefix("image_") && $0.hasSuffix(".tiff") }.count, 24)
        XCTAssertTrue(files.contains("audio.aac"))

        XCTAssertEqual(info.codec, .h264)
        XCTAssertEqual(info.pixelFormat, .yuv420p)
        XCTAssertEqual(info.frameRate.rawValue, 24)
        XCTAssertTrue(info.hasAudio)
        XCTAssertEqual(info.muxer, .mp4)
        XCTAssertGreaterThan(progressed.highest, 0, "no progress was reported")
    }

    private func startWithGatedSound(_ gate: AudioGate) async throws -> (source: VideoFrameSource, videoInfo: VideoInfo) {
        try await startVideoExtraction(named: try makeSourceVideo(), format: .tiff16, settings: .default,
                                       framesParentFolder: nil, audioTools: gate.tools)
    }

    func testABackgroundExtractionDoesNotWaitForTheSound() async throws {
        let gate = AudioGate()
        let (source, info) = try await startWithGatedSound(gate)
        XCTAssertTrue(info.hasAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path(forFrame: 0)))
        try await gate.waitUntilStarted()
        XCTAssertFalse(gate.ended, "the sound is still being kept")
        XCTAssertNil(AudioSidecar.path(in: source.outputFolder))
        // the frames being done does not stop it
        try await source.waitUntilFinished()
        XCTAssertFalse(gate.ended)
        gate.open()
        try await AudioSidecar.waitForPending(in: source.outputFolder)
        XCTAssertNotNil(AudioSidecar.path(in: source.outputFolder))
    }

    func testStoppingTheSourceStopsItsSound() async throws {
        let gate = AudioGate()
        let (source, _) = try await startWithGatedSound(gate)
        try await gate.waitUntilStarted()
        await source.stopAndWaitForTheWriters()
        XCTAssertTrue(gate.ended, "returned before the audio job had ended")
        let left = try FileManager.default.contentsOfDirectory(atPath: source.outputFolder)
        XCTAssertEqual(left.filter { $0.hasPrefix("audio.") }, [])
    }

    /// Each format the importer offers writes its own files, and the jpeg is smaller than the 8 bit tiff, which is
    /// smaller than the 16 bit one.
    func testDecodingInEachFrameFormat() async throws {
        let video = try makeSourceVideo()
        var sizes: [FrameDecodeFormat.Kind: Int] = [:]
        for format in [FrameDecodeFormat.tiff16, .tiff8, .jpeg] {
            let (directory, _) = try await decodeVideo(named: video, format: format) { _, _, _ in }
            let files = try FileManager.default.contentsOfDirectory(atPath: directory)
                .filter { $0.hasPrefix("image_") }
            XCTAssertEqual(files.count, 24, "\(format)")
            XCTAssertTrue(files.allSatisfy { $0.hasSuffix(".\(format.fileExtension)") }, "\(format) \(files.prefix(2))")
            let size = try FileManager.default.attributesOfItem(atPath: "\(directory)/\(files.sorted()[0])")[.size] as! Int
            sizes[format.kind] = size
            try FileManager.default.removeItem(atPath: directory)
        }
        XCTAssertLessThan(sizes[.tiff8]!, sizes[.tiff16]!)
        XCTAssertLessThan(sizes[.jpeg]!, sizes[.tiff8]!)
    }

    // MARK: - colours

    /// Four flat colour blocks, converted with `matrix` and tagged BT.709, or left untagged.
    private func makeColourVideo(size: String, matrix: String = "bt709", tagged: Bool) throws -> String {
        let path = scratch.appendingPathComponent("colour-\(UUID().uuidString).mp4").path
        let blocks = ["0xC83214", "0x1E9632", "0x2846C8", "0xB4A03C"]
        var arguments: [String] = []
        for colour in blocks { arguments += ["-f", "lavfi", "-i", "color=c=\(colour):size=\(size):rate=24,format=rgb24"] }
        let tags = tagged ? "colorspace=bt709:color_primaries=bt709:color_trc=bt709:range=tv"
            : "colorspace=unknown:color_primaries=unknown:color_trc=unknown:range=unknown"
        arguments += ["-filter_complex",
                      "hstack=inputs=4,scale=out_color_matrix=\(matrix):out_range=tv:flags=accurate_rnd+full_chroma_int,"
                        + "format=yuv420p,setparams=\(tags)",
                      "-frames:v", "4", "-c:v", "libx264", "-qp", "0", path]
        try ffmpeg(arguments)
        return path
    }

    /// The 8 bit values in the middle of each of the four blocks of a decoded frame.
    private func blockColours(of frame: String) throws -> [Int] {
        let raw = scratch.appendingPathComponent("\(UUID().uuidString).rgb").path
        try ffmpeg(["-i", frame, "-f", "rawvideo", "-pix_fmt", "rgb24", raw])
        let probe = try XCTUnwrap(VideoProbe.probe(videoAt: frame))
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: raw)))
        return (0..<4).flatMap { block -> [Int] in
            let x = probe.width * (2 * block + 1) / 8
            let start = (probe.height / 2 * probe.width + x) * 3
            return (start..<(start + 3)).map { Int(bytes[$0]) }
        }
    }

    private func assertColours(_ actual: [Int], _ expected: [Int], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        XCTAssertTrue(zip(actual, expected).allSatisfy { abs($0 - $1) <= 2 },
                      "\(actual) is not \(expected)", file: file, line: line)
    }

    private let blockValues = [200, 50, 20, 30, 150, 50, 40, 70, 200, 180, 160, 60]

    func testABT709VideoKeepsItsColoursThroughImportAndRender() async throws {
        let video = try makeColourVideo(size: "64x64", tagged: true)
        let (directory, info) = try await decodeVideo(named: video) { _, _, _ in }
        let frames = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.hasPrefix("image_") }.sorted()
        let imported = try blockColours(of: "\(directory)/\(frames[0])")
        assertColours(imported, blockValues)

        var config = Config(outputPath: scratch.appendingPathComponent("out").path,
                            imageSequenceName: directory.pathLastComponent,
                            imageSequencePath: directory.pathDeletingLastComponent,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.set(videoInfo: info)
        config.imageWidth = 256
        config.imageHeight = 64
        try FileManager.default.createDirectory(atPath: config.outputSequenceDirname, withIntermediateDirectories: true)
        for frame in frames {
            try FileManager.default.copyItem(atPath: "\(directory)/\(frame)",
                                             toPath: "\(config.outputSequenceDirname)/\(frame)")
        }
        // beside neither folder: decoding it again makes a folder named after it
        let rendered = try await renderOutputVideo(config: config,
                                                   sourceFilenames: frames.map { "\(directory)/\($0)" },
                                                   videoPath: scratch.appendingPathComponent("rendered.mp4").path)

        let renderedInfo = try await probeVideoInfo(named: rendered.path)
        XCTAssertEqual(renderedInfo.color, VideoColor(space: "bt709", primaries: "bt709", transfer: "bt709", range: "tv"))
        XCTAssertEqual(renderedInfo.color, info.color)

        let (again, _) = try await decodeVideo(named: rendered.path) { _, _, _ in }
        assertColours(try blockColours(of: "\(again)/\(frames[0])"), imported)
    }

    /// The decode assumes what the render will: BT.709 for an untagged HD video, where ffmpeg alone would take BT.601.
    func testAnUntaggedVideoIsDecodedWithTheMatrixAssumedForItsSize() async throws {
        for (size, matrix) in [("320x720", "bt709"), ("64x64", "smpte170m")] {
            let video = try makeColourVideo(size: size, matrix: matrix, tagged: false)
            let probed = try await probeVideoInfo(named: video)
            XCTAssertNil(probed.color.space)
            let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }
            assertColours(try blockColours(of: "\(directory)/image_0001.tiff"), blockValues)
            try FileManager.default.removeItem(atPath: directory)
        }
    }

    /// Frames of an HLG video hold its own values: the decode converts the matrix, never the transfer or primaries.
    func testAnHLGVideoIsDecodedWithoutToneConversion() async throws {
        let video = try makeColourVideo(size: "64x64", matrix: "bt2020", tagged: false)
        let tagged = scratch.appendingPathComponent("hlg.mp4").path
        try ffmpeg(["-i", video, "-vf", "setparams=colorspace=bt2020nc:color_primaries=bt2020:color_trc=arib-std-b67:range=tv",
                    "-c:v", "libx264", "-qp", "0", tagged])
        let probed = try await probeVideoInfo(named: tagged)
        XCTAssertEqual(probed.color.transfer, "arib-std-b67")
        let (directory, _) = try await decodeVideo(named: tagged) { _, _, _ in }
        assertColours(try blockColours(of: "\(directory)/image_0001.tiff"), blockValues)
    }

    func testProbingAVideoGivesItsSizeAndFrameCount() throws {
        let video = try makeSourceVideo()
        let probe = try XCTUnwrap(VideoProbe.probe(videoAt: video))
        XCTAssertEqual(probe.width, 640)
        XCTAssertEqual(probe.height, 360)
        XCTAssertEqual(probe.frameCount, 24)
    }

    /// The export direction: the decoded frames back into a video, as the daemon's export does.
    func testEncodingTheFramesBackIntoAVideo() async throws {
        let video = try makeSourceVideo()
        let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }

        let output = scratch.appendingPathComponent("out.mov").path
        let progressed = ProgressCounter()
        try runFFmpegWithProgress(
          arguments: ["-framerate", "24", "-start_number", "1",
                      "-i", "\(directory)/image_%04d.tiff",
                      "-c:v", "prores_ks", "-pix_fmt", "yuv422p10le", "-y", output],
          totalFrames: 24,
          outputFolder: directory
        ) { frame, _, _ in progressed.note(frame) }

        XCTAssertTrue(FileManager.default.fileExists(atPath: output))
        XCTAssertEqual(progressed.highest, 24)

        let counted = try shellOut(to: ToolPaths.ffprobe, arguments: [
            "-v", "error", "-count_frames", "-select_streams", "v:0",
            "-show_entries", "stream=nb_read_frames,codec_name", "-of", "default=noprint_wrappers=1",
            output])
        XCTAssertTrue(counted.contains("nb_read_frames=24"), counted)
        XCTAssertTrue(counted.contains("codec_name=prores"), counted)
    }

    func testAnEncoderThatDoesNotExistFailsWithFFmpegsOwnMessageAndNoBanner() throws {
        let video = try makeSourceVideo()
        do {
            try runFFmpegWithProgress(
              arguments: ["-i", video, "-c:v", "no_such_encoder", "-y", scratch.appendingPathComponent("x.mp4").path],
              totalFrames: 24,
              outputFolder: scratch.path
            ) { _, _, _ in }
            XCTFail("an unknown encoder should fail")
        } catch let error as NSError {
            let stderr = error.userInfo["stderr"] as? String ?? ""
            XCTAssertTrue(stderr.contains("no_such_encoder"), stderr)
            XCTAssertFalse(stderr.contains("configuration:"), "the build banner should be hidden: \(stderr.prefix(200))")
        }
    }

    /// ffmpeg polls stdin for keypresses, `q` among them, so a child that inherits a terminal or
    /// a pipe would take input meant for whoever else reads it and end its own encode on a stray
    /// `q`.  This feeds this process a stdin full of them and checks the encode still completes.
    func testFFmpegDoesNotReadThisProcessesStdin() async throws {
        let video = try makeSourceVideo()
        let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }

        var pipeFds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&pipeFds), 0)
        let originalStdin = dup(STDIN_FILENO)
        defer {
            dup2(originalStdin, STDIN_FILENO)
            close(originalStdin)
            close(pipeFds[0])
            close(pipeFds[1])
        }
        dup2(pipeFds[0], STDIN_FILENO)
        let quits = [UInt8](repeating: UInt8(ascii: "q"), count: 64)
        _ = quits.withUnsafeBytes { write(pipeFds[1], $0.baseAddress, $0.count) }

        let output = scratch.appendingPathComponent("stdin.mp4").path
        try runFFmpegWithProgress(
          arguments: ["-framerate", "24", "-start_number", "1", "-i", "\(directory)/image_%04d.tiff",
                      "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", output],
          totalFrames: 24,
          outputFolder: directory
        ) { _, _, _ in }

        let counted = try shellOut(to: ToolPaths.ffprobe, arguments: [
            "-v", "error", "-count_frames", "-select_streams", "v:0",
            "-show_entries", "stream=nb_read_frames", "-of", "default=noprint_wrappers=1:nokey=1", output])
        XCTAssertEqual(counted.trimmingCharacters(in: .whitespacesAndNewlines), "24")
    }

    // MARK: - sound of any kind

    /// 24 frames and a second of sound in `audioCodec`, in a file of the kind that carries it: what a
    /// camera or an editor produces.  Plain mpeg4 video, which every container here takes.
    private func makeVideo(_ name: String, audioCodec: String, sampleRate: Int = 48000,
                           audioOptions: [String] = []) throws -> String
    {
        let path = scratch.appendingPathComponent(name).path
        var arguments = ["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24",
                         "-f", "lavfi", "-i", "sine=frequency=440:duration=1:sample_rate=\(sampleRate)",
                         "-frames:v", "24", "-c:v", "mpeg4", "-pix_fmt", "yuv420p",
                         "-c:a", audioCodec]
        arguments += audioOptions
        arguments += ["-shortest", path]
        try ffmpeg(arguments)
        return path
    }

    /// The codec of the first stream of `kind` (`a` or `v`) in a file, or nil if it has none.
    private func codec(ofFirst kind: String, in path: String) throws -> String? {
        let output = try shellOut(to: ToolPaths.ffprobe, arguments: [
            "-v", "error", "-select_streams", "\(kind):0",
            "-show_entries", "stream=codec_name", "-of", "default=noprint_wrappers=1:nokey=1", path])
        let name = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func duration(of path: String) throws -> Double {
        let output = try shellOut(to: ToolPaths.ffprobe, arguments: [
            "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", path])
        return Double(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// The reported failure: a video whose sound was not AAC could not be imported at all, because
    /// the sound was always copied into an `.aac` file, which holds nothing but AAC.  Now every
    /// kind comes in, and its sound is kept untouched, in its own codec.
    func testAVideoWithAnyKindOfSoundImportsAndKeepsItsSoundUntouched() async throws {
        // (file, audio codec, options, the file the sound is kept in)
        let sources: [(String, String, [String], String)] = [
          ("aac.mp4",     "aac",       [], "audio.aac"),
          ("pcm16le.mov", "pcm_s16le", [], "audio.mka"),   // what editors and many cameras write
          ("pcm16be.mov", "pcm_s16be", [], "audio.mka"),
          ("pcm24le.mov", "pcm_s24le", [], "audio.mka"),
          ("ac3.mp4",     "ac3",       [], "audio.mka"),
          ("eac3.mp4",    "eac3",      [], "audio.mka"),
          ("alac.mov",    "alac",      [], "audio.mka"),
          ("flac.mkv",    "flac",      [], "audio.mka"),
          ("opus.mkv",    "opus",      ["-strict", "-2"], "audio.mka"),
        ]
        for (file, audioCodec, options, keptIn) in sources {
            let video = try makeVideo(file, audioCodec: audioCodec, audioOptions: options)
            let (directory, info) = try await decodeVideo(named: video) { _, _, _ in }

            XCTAssertTrue(info.hasAudio, file)
            let kept = try XCTUnwrap(AudioSidecar.path(in: directory), file)
            XCTAssertEqual(URL(fileURLWithPath: kept).lastPathComponent, keptIn, file)
            XCTAssertEqual(try codec(ofFirst: "a", in: kept), audioCodec,
                           "\(file): the sound should be kept as it is, not re-encoded")
            XCTAssertEqual(try duration(of: kept), 1.0, accuracy: 0.15, file)

            let frames = try FileManager.default.contentsOfDirectory(atPath: directory)
              .filter { $0.hasPrefix("image_") }
            XCTAssertEqual(frames.count, 24, "\(file): the frames came in too")
        }
    }

    func testAVideoWithNoSoundImportsWithoutAnySoundFile() async throws {
        let path = scratch.appendingPathComponent("silent.mp4").path
        try ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24", "-frames:v", "24",
                    "-c:v", "mpeg4", "-pix_fmt", "yuv420p", path])
        let (directory, info) = try await decodeVideo(named: path) { _, _, _ in }
        XCTAssertFalse(info.hasAudio)
        XCTAssertNil(AudioSidecar.path(in: directory))
        XCTAssertFalse(AudioSidecar.plan(in: directory, formatArguments: ["-f", "mov"], outputExtension: "").hasAudio)
    }

    /// What a render of each kind of sound into each common container comes out with.  The
    /// expectations are ffmpeg's own answers, found by running them (see AudioSidecar): QuickTime
    /// refuses FLAC and Opus, WebM takes only Opus, and an MP4 is given AAC rather than PCM,
    /// FLAC or Opus, which ffmpeg will write there but little will play.
    func testRenderingPutsTheSoundBackInEveryCommonContainer() async throws {
        // (file, audio codec, sample rate, options): 44.1 kHz on purpose, which Opus does not have
        let sources: [(String, String, Int, [String])] = [
          ("aac.mp4",  "aac",       44100, []),
          ("pcm.mov",  "pcm_s16le", 48000, []),
          ("ac3.mp4",  "ac3",       48000, []),
          ("flac.mkv", "flac",      48000, []),
          ("opus.mkv", "opus",      48000, ["-strict", "-2"]),
        ]
        // (muxer for -f, file extension, video options)
        let h264 = ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p"]
        let containers: [(String, String, [String])] = [
          ("mov", "mov", h264), ("mp4", "mp4", h264), ("matroska", "mkv", h264),
          ("webm", "webm", ["-c:v", "libvpx", "-b:v", "1M", "-pix_fmt", "yuv420p"]),
        ]
        // the audio codec each (source, container) should come out with
        let expected: [String: [String: String]] = [
          "aac.mp4":  ["mov": "aac",       "mp4": "aac", "matroska": "aac",       "webm": "opus"],
          "pcm.mov":  ["mov": "pcm_s16le", "mp4": "aac", "matroska": "pcm_s16le", "webm": "opus"],
          "ac3.mp4":  ["mov": "ac3",       "mp4": "ac3", "matroska": "ac3",       "webm": "opus"],
          "flac.mkv": ["mov": "aac",       "mp4": "aac", "matroska": "flac",      "webm": "opus"],
          "opus.mkv": ["mov": "aac",       "mp4": "aac", "matroska": "opus",      "webm": "opus"],
        ]

        for (file, audioCodec, rate, options) in sources {
            let video = try makeVideo(file, audioCodec: audioCodec, sampleRate: rate, audioOptions: options)
            let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }

            for (muxer, ext, videoOptions) in containers {
                let label = "\(file) -> \(muxer)"
                let plan = AudioSidecar.plan(in: directory, formatArguments: ["-f", muxer], outputExtension: "")

                // assembled the way the gui does it
                var arguments = ["-framerate", "24", "-start_number", "1", "-i", "\(directory)/image_%04d.tiff"]
                arguments += plan.inputArguments
                arguments += videoOptions
                arguments += plan.codecArguments
                let output = scratch.appendingPathComponent("render_\(file)_\(muxer).\(ext)").path
                arguments += ["-f", muxer, "-y", output]
                try runFFmpegWithProgress(arguments: arguments, totalFrames: 24, outputFolder: directory) { _, _, _ in }

                XCTAssertNotNil(try codec(ofFirst: "v", in: output), "\(label): there is no video")
                XCTAssertEqual(try codec(ofFirst: "a", in: output), expected[file]?[muxer], label)
                XCTAssertEqual(try duration(of: output), 1.0, accuracy: 0.2, label)
            }
        }
    }

    /// The daemon does not pass `-f`: the muxer comes from the output file's extension, and the
    /// plan has to be right for that too.
    func testTheDaemonsWayOfChoosingTheContainerGetsTheSameAnswers() async throws {
        let video = try makeVideo("pcm.mov", audioCodec: "pcm_s16le")
        let (directory, _) = try await decodeVideo(named: video) { _, _, _ in }

        let plans = ["mov": ["-c:a", "copy"], "mkv": ["-c:a", "copy"]]
        for (ext, codecArguments) in plans {
            let plan = AudioSidecar.plan(in: directory, formatArguments: [], outputExtension: ext)
            XCTAssertEqual(plan.codecArguments, codecArguments, ext)
        }
        let mp4 = AudioSidecar.plan(in: directory, formatArguments: [], outputExtension: "mp4")
        XCTAssertEqual(mp4.codecArguments.prefix(2), ["-c:a", "aac"], "PCM goes to AAC in an MP4")
        XCTAssertEqual(mp4.inputArguments, ["-i", "\(directory)/audio.mka"])
    }

    // MARK: - variable frame rate

    /// 80 pictures over 3.8 s: two seconds at 30 fps, then every third picture of that.  ffprobe calls it 30 fps.
    private func makeVariableRateVideo() throws -> String {
        let path = scratch.appendingPathComponent("variable.mp4").path
        try ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=64x64:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440:duration=4",
                    "-vf", "select='lt(n,60)+not(mod(n,3))'", "-fps_mode", "vfr", "-frames:v", "80",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", path])
        return path
    }

    private func videoSeconds(_ path: String) throws -> Double {
        let output = try shellOut(to: ToolPaths.ffprobe,
                                  arguments: ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=duration",
                                              "-of", "default=noprint_wrappers=1:nokey=1", path])
        return try XCTUnwrap(Double(output.trimmingCharacters(in: .whitespacesAndNewlines)), output)
    }

    func testAVariableRateVideoRendersAtItsOwnLength() async throws {
        let video = try makeVariableRateVideo()
        let (directory, info) = try await decodeVideo(named: video) { _, _, _ in }

        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
          .filter { $0.hasSuffix(".tiff") }.sorted().map { "\(directory)/\($0)" }
        XCTAssertEqual(files.count, 80)
        let list = scratch.appendingPathComponent("frames.txt").path
        try VideoExport.concatList(files: files, frameRate: info.frameRate)
          .write(toFile: list, atomically: true, encoding: .utf8)
        let rendered = scratch.appendingPathComponent("rendered.mp4").path
        try ffmpeg(VideoExport.arguments(listPath: list, audio: .none("not under test"), videoInfo: info, outputVideoPath: rendered))

        XCTAssertEqual(try videoSeconds(rendered), try videoSeconds(video), accuracy: 1 / info.frameRate.rawValue)
    }

    private func warningsFromImporting(_ video: String) async throws -> [StarWarning] {
        let delivered = WarningCollector()
        await StarWarnings.shared.reset()
        // no dedup, so a second post would be seen
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set { delivered.add($0) }
        var failure: Error?
        do { _ = try await readVideoInfo(named: video, outputFolder: scratch.path) } catch { failure = error }
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.setMinimumInterval(30)
        await StarWarnings.shared.reset()
        if let failure { throw failure }
        return delivered.values.filter { $0.kind == .videoTimingEvened }
    }

    func testImportingAVariableRateVideoWarnsOnce() async throws {
        let warnings = try await warningsFromImporting(try makeVariableRateVideo())
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings.first?.message.contains("variable.mp4") == true, "\(warnings)")
    }

    func testImportingAConstantRateVideoDoesNotWarn() async throws {
        let warnings = try await warningsFromImporting(try makeSourceVideo())
        XCTAssertEqual(warnings, [])
    }

    /// Every codec star offers first, and the encoders behind them, has to be in this build:
    /// the Render Video dialog lists them, so one that is missing is a button that fails.
    func testTheEncodersTheDialogLeadsWithAreBuiltIn() throws {
        let listing = try shellOut(to: ToolPaths.ffmpeg, arguments: ["-hide_banner", "-encoders"])
        for encoder in ["libx264", "libx265", "prores_ks", "dnxhd"] {
            XCTAssertTrue(listing.contains(" \(encoder) "), "\(encoder) is not in this ffmpeg")
        }
    }
}

private final class WarningCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [StarWarning] = []

    func add(_ warning: StarWarning) {
        lock.lock(); defer { lock.unlock() }
        storage.append(warning)
    }

    var values: [StarWarning] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

/// Progress callbacks arrive on ffmpeg's pipe-reading thread.
private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var maximum = 0

    func note(_ frame: Int) {
        lock.lock()
        maximum = max(maximum, frame)
        lock.unlock()
    }

    var highest: Int {
        lock.lock()
        defer { lock.unlock() }
        return maximum
    }
}

/// The render settings an import starts with.  Needs no ffmpeg; named so that `--filter VideoConvertTests` runs it too.
final class ImportedVideoConvertTests: XCTestCase {

    private func imported(_ name: String, codec: FFmpegCodec = .h264,
                          pixelFormat: FFmpegPixelFormat = .yuv420p) -> VideoInfo
    {
        VideoInfo.imported(from: "/videos/\(name)", frameRate: .fps_24, codec: codec,
                           pixelFormat: pixelFormat, hasAudio: false)
    }

    func testTheContainerFollowsTheExtensionInAnyCase() {
        let table: [(String, FFmpegMuxer)] = [
          ("C0001.MP4", .mp4), ("c0001.mp4", .mp4), ("clip.mkv", .matroska), ("clip.MKV", .matroska),
          ("clip.m4v", .mp4), ("clip.M4V", .mp4), ("clip.MOV", .mov), ("clip.avi", .avi),
          ("take.2.mp4", .mp4),
        ]
        for (name, muxer) in table {
            XCTAssertEqual(imported(name).muxer, muxer, name)
        }
        XCTAssertEqual(imported("clip.webm", codec: .vp9).muxer, .webm)
        XCTAssertEqual(VideoInfo.importedMuxer(for: "/videos/clip.mpeg"), .mpeg)
        XCTAssertEqual(VideoInfo.importedMuxer(for: "/videos/clip.mpg"), .mov)
        XCTAssertEqual(VideoInfo.importedMuxer(for: "/videos.mp4/clip"), .mov)
    }

    func testASetThatGoesTogetherKeepsTheSourcesOwn() {
        let info = imported("C0001.MP4")
        XCTAssertEqual(info.codec, .h264)
        XCTAssertEqual(info.pixelFormat, .yuv420p)
        XCTAssertEqual(info.sourcePath, "/videos/C0001.MP4")
    }

    func testASourceCodecWithNoEncoderGivesAMatchingSet() throws {
        XCTAssertTrue(FFmpegCodec.vc1.availableEncoders.isEmpty, "this needs a codec star cannot encode")
        let info = imported("clip.mkv", codec: .vc1)
        let encoder = try XCTUnwrap(info.encoder)
        XCTAssertNotEqual(info.codec, .vc1)
        XCTAssertTrue(info.codec.availableEncoders.contains(encoder), "\(info.codec) with \(encoder)")
        XCTAssertTrue(encoder.usablePixelFormats.contains(info.pixelFormat))
        XCTAssertTrue(encoder.supportedMuxers.contains(info.muxer))

        var config = Config()
        config.set(videoInfo: info)
        XCTAssertTrue(config.codec.availableEncoders.contains(config.encoder), "\(config.codec) with \(config.encoder)")
    }

    /// A codec that can be encoded, from a pixel format its encoders cannot write, keeps the codec.
    func testAPixelFormatNoEncoderTakesIsReplacedAndTheCodecKept() throws {
        let info = imported("clip.mov", codec: .prores, pixelFormat: .yuv420p)
        XCTAssertEqual(info.codec, .prores)
        let encoder = try XCTUnwrap(info.encoder)
        XCTAssertTrue(FFmpegCodec.prores.availableEncoders.contains(encoder))
        XCTAssertTrue(encoder.usablePixelFormats.contains(info.pixelFormat))
    }
}

/// Needs no ffmpeg, so it is apart from the tests above, which skip without one.
final class FrameRateParsingTests: XCTestCase {

    func testTheRatesFfprobePrints() {
        let table: [(String, FrameRate?)] = [
            ("24/1", .fps_24),
            ("25/1", .fps_25),
            ("30/1", .fps_30),
            ("30000/1001", .fps_29_97),
            ("24000/1001", .fps_23_976),
            ("60000/1001", .fps_59_94),
            ("30000/1001\n30000/1001", .fps_29_97),
            ("15/1", .custom(15)),
            ("12.5", .custom(12.5)),
            ("0/0", nil),
            ("30/0", nil),
            ("0/1", nil),
            ("N/A", nil),
            ("", nil),
        ]
        for (text, expected) in table {
            let rate = FrameRate.framesPerSecond(parsing: text).map { FrameRate(measured: $0) }
            XCTAssertEqual(rate, expected, "\(text)")
        }
    }

    func testAnUnknownRateFallsBackToTheAverageForTheFrameCount() {
        let probe = VideoProbe.parse(ffprobeOutput: "width=640\nheight=360\nr_frame_rate=0/0\navg_frame_rate=30000/1001\nduration=10.0\n")
        XCTAssertEqual(probe?.frameCount, 300)
    }
}

/// Which of ffprobe's two rates a video is imported at.  Needs no ffmpeg.
final class VariableFrameRateVideoConvertTests: XCTestCase {

    func testAVariableRateIsImportedAtItsAverage() {
        let imported = FrameRate.imported(rFrameRate: "30/1", avgFrameRate: "59/2")
        XCTAssertEqual(imported.rate, .custom(29.5))
        XCTAssertTrue(imported.evenedOut)
    }

    func testAnNTSCRateInBothIsKept() {
        let imported = FrameRate.imported(rFrameRate: "30000/1001", avgFrameRate: "30000/1001")
        XCTAssertEqual(imported.rate, .fps_29_97)
        XCTAssertFalse(imported.evenedOut)
    }

    func testRatesCloserThanHalfAPercentKeepTheRealRate() {
        for average in ["2999/100", "30000/1001", "3014/100", "2986/100"] {
            let imported = FrameRate.imported(rFrameRate: "30/1", avgFrameRate: average)
            XCTAssertEqual(imported.rate, .fps_30, average)
            XCTAssertFalse(imported.evenedOut, average)
        }
        XCTAssertTrue(FrameRate.imported(rFrameRate: "30/1", avgFrameRate: "2984/100").evenedOut)
    }

    func testAMissingRateLeavesTheOtherAndNeitherGives24() {
        let noAverage = FrameRate.imported(rFrameRate: "25/1", avgFrameRate: "0/0")
        XCTAssertEqual(noAverage.rate, .fps_25)
        XCTAssertFalse(noAverage.evenedOut)
        let noReal = FrameRate.imported(rFrameRate: "0/0", avgFrameRate: "25/1")
        XCTAssertEqual(noReal.rate, .fps_25)
        XCTAssertFalse(noReal.evenedOut)
        XCTAssertEqual(FrameRate.imported(rFrameRate: "N/A", avgFrameRate: "").rate, .fps_24)
    }
}
