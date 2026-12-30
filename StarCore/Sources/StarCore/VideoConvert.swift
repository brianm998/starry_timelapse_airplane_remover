import Foundation
import logging

public typealias ProgressCallback =
  @Sendable
  (
    _ currentFrame: Int,
    _ totalFrames: Int,
    _ outputDir: String
  ) -> Void

public struct VideoInfo: Sendable {
    public let frameRate: FrameRate
    public let codec: FFmpegCodec
    public let encoder: FFmpegEncoder?
    public let pixelFormat: FFmpegPixelFormat
    public let muxer: FFmpegMuxer
    public let hasAudio: Bool
    /// What a render scales to; the source video's own info never sets it.
    public let resolution: OutputResolution
    /// The video this describes, when it was read from one (`readVideoInfo`).
    public let sourcePath: String?
    /// The colour description of the video, for a render to carry.
    public let color: VideoColor
    /// The shorter side of the frames, which says what to assume where `color` does not; nil where not known.
    public let lines: Int?

    public init(frameRate: FrameRate, codec: FFmpegCodec, encoder: FFmpegEncoder?,
                pixelFormat: FFmpegPixelFormat, muxer: FFmpegMuxer, hasAudio: Bool,
                resolution: OutputResolution = .original, sourcePath: String? = nil,
                color: VideoColor = VideoColor(), lines: Int? = nil) {
        self.frameRate = frameRate
        self.codec = codec
        self.encoder = encoder
        self.pixelFormat = pixelFormat
        self.muxer = muxer
        self.hasAudio = hasAudio
        self.resolution = resolution
        self.sourcePath = sourcePath
        self.color = color
        self.lines = lines
    }
}


/// What describes a video apart from its pictures: frame rate, codec, pixel format, container, and whether its sound was kept.
/// The sound, if there is any, goes beside the frames (`AudioSidecar`) in its own codec where that is possible; keeping it never
/// fails the import, so a video whose sound cannot be kept comes in without it.
public func readVideoInfo(named inputPath: String, outputFolder: String) async throws -> VideoInfo {
    let info = try await probeVideoInfo(named: inputPath)
    // The sound goes beside the frames, for a render to put back.
    var keptAudio: String?
    if info.hasAudio { keptAudio = await AudioSidecar.extract(from: inputPath, into: outputFolder) }
    return info.with(hasAudio: keptAudio != nil)
}

extension VideoInfo {
    func with(hasAudio: Bool) -> VideoInfo {
        VideoInfo(frameRate: frameRate, codec: codec, encoder: encoder, pixelFormat: pixelFormat, muxer: muxer,
                  hasAudio: hasAudio, resolution: resolution, sourcePath: sourcePath, color: color, lines: lines)
    }
}

/// `readVideoInfo` without keeping the sound, which takes a read of the whole file: `hasAudio` says the video has some.
func probeVideoInfo(named inputPath: String) async throws -> VideoInfo {
    let ffprobePath = ToolPaths.ffprobe

    func probe(_ entry: String, stream: String = "v:0") -> Task<String, Error> {
        Task {
            try await shellOutOffPool(
              to: ffprobePath,
              arguments: [
                "-v", "error", "-select_streams", stream,
                "-show_entries", entry,
                "-of", "default=noprint_wrappers=1:nokey=1",
                inputPath
              ]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    let hasAudioTask = Task {
        (try? await shellOutOffPool(
           to: ffprobePath,
           arguments: [
             "-v", "error", "-select_streams", "a:0",
             "-show_entries", "stream=codec_type",
             "-of", "default=noprint_wrappers=1:nokey=1",
             inputPath
           ]
         ).trimmingCharacters(in: .whitespacesAndNewlines)) == "audio"
    }
    let frameRateTask = probe("stream=r_frame_rate")
    let averageRateTask = probe("stream=avg_frame_rate")
    let codecTask = probe("stream=codec_name")
    // the pixel format and the colour description, `key=value`, in one probe
    let pixelsTask = Task {
        try await shellOutOffPool(
          to: ffprobePath,
          arguments: [
            "-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=pix_fmt,color_space,color_primaries,color_transfer,color_range",
            "-of", "default=noprint_wrappers=1",
            inputPath
          ]
        )
    }

    let hasAudio = await hasAudioTask.value

    let (frameRate, evenedOut) = FrameRate.imported(rFrameRate: try await frameRateTask.value,
                                                    avgFrameRate: try await averageRateTask.value)
    if evenedOut {
        await StarWarnings.shared.post(.videoTimingEvened(video: inputPath.pathLastComponent, frameRate: frameRate))
    }

    var codec: FFmpegCodec = .prores
    if let value = FFmpegCodec(rawValue: try await codecTask.value) {
        codec = value
    }

    var pixFmt: FFmpegPixelFormat = .yuv444p10le
    let pixelValues = VideoProbe.keyValues(try await pixelsTask.value)
    if let value = pixelValues["pix_fmt"].flatMap(FFmpegPixelFormat.init(rawValue:)) {
        pixFmt = value
    }

    return VideoInfo.imported(from: inputPath, frameRate: frameRate, codec: codec, pixelFormat: pixFmt, hasAudio: hasAudio,
                              color: VideoColor(ffprobeValues: pixelValues))
}

extension VideoInfo {
    /// What an imported video's render starts with: its own codec, pixel format and container where they go together, and
    /// otherwise the nearest set that does (`FFmpegCodec.consistentSettings`), since a render uses these as they are.
    static func imported(from path: String, frameRate: FrameRate, codec: FFmpegCodec,
                         pixelFormat: FFmpegPixelFormat, hasAudio: Bool, color: VideoColor = VideoColor()) -> VideoInfo
    {
        let muxer = importedMuxer(for: path)
        // A codec nothing takes this pixel format to still has its own first encoder, with another pixel format.
        let wanted = codec.encoder(for: pixelFormat) ?? codec.availableEncoders.first
        // The placeholder is only for a codec with no encoder at all, which is replaced along with it.
        let settings = FFmpegCodec.consistentSettings(codec: codec, encoder: wanted ?? .prores_ks,
                                                      pixelFormat: pixelFormat, muxer: muxer)
        return VideoInfo(
          frameRate: frameRate,
          codec: settings?.codec ?? codec,
          encoder: settings?.encoder ?? wanted,
          pixelFormat: settings?.pixelFormat ?? pixelFormat,
          muxer: settings?.muxer ?? muxer,
          hasAudio: hasAudio,
          sourcePath: path,
          color: color
        )
    }

    /// The container a video file's extension means, in any case.  Not always the muxer of that name: ffmpeg's `m4v` is
    /// a raw MPEG-4 stream, and it has no `mkv`.
    static func importedMuxer(for path: String) -> FFmpegMuxer {
        let ext = path.pathFileExtension.lowercased()
        switch ext {
        case "mp4", "m4v": return .mp4
        case "mov":        return .mov
        case "mkv":        return .matroska
        case "webm":       return .webm
        case "avi":        return .avi
        default:           return FFmpegMuxer(rawValue: ext) ?? .mov
        }
    }
}

/// Process a video: extract frames and audio and video information, and return once all of it is on disk.
/// The audio, if it has any, is kept beside the frames by `AudioSidecar`, in its own codec where that is possible.
///
/// This is the in-order extraction of `VideoFrameSource` run to the end; a client that wants to start before that, or to say which
/// frames it needs first, starts a source with `startVideoExtraction` instead.
public func decodeVideo(
    named inputPath: String,
    format: FrameDecodeFormat = .tiff16,
    framesParentFolder: String? = nil,
    progress progressCallback: @escaping ProgressCallback
) async throws -> (outputDirectory: String, videoInfo: VideoInfo) {
    let ffmpegPath = ToolPaths.ffmpeg
    Log.i("decoding \(inputPath) with ffmpeg at \(ffmpegPath)")

    // The frame count is only the denominator of the extraction progress here, so it is not worth a packet count: the header's
    // (an estimate when the container has no count) will do, and a bar past its end is clamped.
    let source = try await VideoFrameSource.make(videoPath: inputPath, format: format, settings: .sweepOnly, requireExactCount: false, framesParentFolder: framesParentFolder)
    let outputFolder = source.outputFolder

    // A decode that is given up on takes back what it made, and only that: frames left half written would make the next attempt at
    // the same video find a folder it did not make.
    func giveUp() async {
        // Not before ffmpeg has exited: one still finishing a frame writes into the folder while it is being removed, and the removal
        // gives up on a folder that is not empty, leaving the half-extracted frames behind.
        await source.stopAndWaitForTheWriters()
        for _ in 0..<10 {
            if source.takeBackOutputFolder() { return }
            // not Task.sleep, which returns at once in a cancelled task, and this runs in one
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) { continuation.resume() }
            }
        }
    }

    let reporting = Task {
        var highest = 0
        for await event in source.events() {
            switch event {
            case .snapshot(_, _, let state), .progress(let state):
                if state.extracted > highest {
                    highest = state.extracted
                    progressCallback(highest, max(state.total, highest), outputFolder)
                }
            default: break
            }
        }
    }
    defer { reporting.cancel() }

    do {
        // Made before the handler so that `onCancel` can stop it: an unstructured task does not inherit the caller's cancellation,
        // and a cancel that arrives while the frames are done but the audio is still being kept must reach that ffmpeg.
        let infoTask = Task { try await readVideoInfo(named: inputPath, outputFolder: outputFolder) }
        return try await withTaskCancellationHandler {
            do {
                try await source.waitUntilFinished()
                guard source.progress.isComplete else { throw CancellationError() }
                // The events are delivered on their own task, which a short video can be finished before it has seen.
                let final = source.progress
                progressCallback(final.extracted, max(final.total, final.extracted), outputFolder)
            } catch {
                infoTask.cancel()
                throw error
            }
            let info = try await infoTask.value
            // A cancel while the audio was being kept stops it and returns without sound: that is a cancelled import, not a finished one.
            try Task.checkCancellation()
            return (outputFolder, info)
        } onCancel: {
            infoTask.cancel()
            source.stop()
        }
    } catch is CancellationError {
        await giveUp()
        throw CancellationError()
    } catch let error as FrameSourceError {
        // ffmpeg's own message, as it always was.
        throw error
    }
}

/// Starts extracting a video's frames in the background and returns once the first frame is on disk, with the video's
/// description.  The rest of the frames arrive while the caller goes on; ask the returned source which are there and which it
/// wants first.  Throws `CancellationError`, taking back the folder this made, if the caller gives up before that.
///
/// The sound is not waited for: keeping it takes a read of the whole video.  `videoInfo.hasAudio` says the video has some, which
/// is kept beside the frames in the background; a render waits for it (`AudioSidecar.planWhenReady`), and stopping the source
/// stops it.
public func startVideoExtraction(
    named inputPath: String,
    format: FrameDecodeFormat = .tiff16,
    settings: FrameExtractionSettings = .default,
    framesParentFolder: String? = nil
) async throws -> (source: VideoFrameSource, videoInfo: VideoInfo) {
    try await startVideoExtraction(named: inputPath, format: format, settings: settings,
                                   framesParentFolder: framesParentFolder, audioTools: .bundled())
}

func startVideoExtraction(
    named inputPath: String,
    format: FrameDecodeFormat,
    settings: FrameExtractionSettings,
    framesParentFolder: String?,
    audioTools: AudioSidecar.Tools
) async throws -> (source: VideoFrameSource, videoInfo: VideoInfo) {
    let source = try await VideoFrameSource.make(videoPath: inputPath, format: format, settings: settings, framesParentFolder: framesParentFolder)
    func giveUp() {
        source.stop()
        source.takeBackOutputFolder()
    }
    do {
        let infoTask = Task { try await probeVideoInfo(named: inputPath) }
        return try await withTaskCancellationHandler {
            do {
                try await source.waitUntilAvailable(0)
            } catch {
                infoTask.cancel()
                throw error
            }
            let info = try await infoTask.value
            try Task.checkCancellation()
            // Only now, so that no way of giving up above has a job to stop.
            if info.hasAudio {
                source.attachAudioJob(AudioSidecar.start(from: inputPath, into: source.outputFolder, tools: audioTools))
            }
            return (source, info)
        } onCancel: {
            infoTask.cancel()
            source.stop()
        }
    } catch is CancellationError {
        giveUp()
        throw CancellationError()
    }
}

public func runFFmpegWithProgress(
  arguments: [String],
  totalFrames: Int?,
  ffmpegPath: String = ToolPaths.ffmpeg,
  outputFolder: String, 
  progress: @escaping ProgressCallback
) throws {
    let run = try FFmpegRun(arguments: arguments,
                            totalFrames: totalFrames,
                            ffmpegPath: ffmpegPath,
                            outputFolder: outputFolder,
                            progress: progress)
    run.process.waitUntilExit()
    try run.finish()
}

/// The same run, as a task that can be cancelled: cancelling it terminates ffmpeg, which stops
/// writing the video, and the call throws `CancellationError`.  (The plain version above blocks its
/// thread until ffmpeg exits whatever happens to the task that called it, so a render the user
/// gave up on ran to the end.)  Whatever ffmpeg had written by then is left where it was written.
public func runCancellableFFmpegWithProgress(
  arguments: [String],
  totalFrames: Int?,
  ffmpegPath: String = ToolPaths.ffmpeg,
  outputFolder: String,
  progress: @escaping ProgressCallback
) async throws {
    try Task.checkCancellation()
    let run = try FFmpegRun(arguments: arguments,
                            totalFrames: totalFrames,
                            ffmpegPath: ffmpegPath,
                            outputFolder: outputFolder,
                            progress: progress)
    await withTaskCancellationHandler {
        await run.exit()
    } onCancel: {
        run.cancel()
    }
    if run.wasCancelled {
        run.closePipe()
        throw CancellationError()
    }
    try run.finish()
}

/// One ffmpeg process, started: the progress it prints on stderr is passed on as it arrives, and
/// all of it is kept for the error message if it fails.
final class FFmpegRun: @unchecked Sendable {
    let process = Process()
    private let output: FFmpegOutputReader
    private let stderrCollector = StderrCollector()
    private let lock = NSLock()
    private var cancelled = false
    private let errorLines = FFmpegErrorLines()

    /// Whether ffmpeg has reported an error so far, whatever its exit status: it exits 0 after decoding what it can of a damaged
    /// file.  Only a run given `-loglevel level+info` (which tags each line with its level) can say.
    var reportedErrors: Bool { errorLines.seen }

    var wasCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    init(arguments: [String],
         totalFrames: Int?,
         ffmpegPath: String,
         outputFolder: String,
         progress: @escaping ProgressCallback) throws
    {
        Log.d("starting ffmpeg run with arguments \(arguments)")
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        // -hide_banner: the banner is the build's whole configure line, which would otherwise
        //   head every error message shown to the user.
        // -nostdin and a null stdin: ffmpeg polls stdin for keypresses ('q' quits), so a child that
        //   inherits a terminal or a pipe takes input meant for whoever else reads it.
        process.arguments = ["-hide_banner", "-nostdin"] + arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = nil

        let collector = stderrCollector
        let errors = errorLines
        // What ffmpeg prints on stderr: kept for the error message, and the frame count in it is the progress.
        let handle: @Sendable (Data) -> Void = { data in
            collector.append(data)
            errors.append(data)

            if let line = String(data: data, encoding: .utf8) {
                // Match "frame=   123"
                if let range = line.range(of: #"frame=\s*\d+"#, options: .regularExpression) {
                    let numberStr = line[range]
                        .replacingOccurrences(of: "frame=", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    if let frameNum = Int(numberStr) {
                        progress(frameNum, totalFrames ?? 0, outputFolder)
                    }
                }
            }
        }
        output = FFmpegOutputReader(pipe, handle)

        do {
            try process.run()
        } catch {
            output.discard()
            throw ToolLaunchError(path: ffmpegPath, underlying: error)
        }
        output.start()
        if Self.register(self) { killNow() }
    }

    // MARK: live-run registry

    private final class Weak { weak var run: FFmpegRun?; init(_ r: FFmpegRun) { run = r } }
    private struct Registry {
        var killed = false
        var runs: [ObjectIdentifier: Weak] = [:]
    }
    private static let live = LockedBox<Registry>(Registry())

    /// Record a started run; true if a kill-all has already happened, so the caller must kill it.
    private static func register(_ run: FFmpegRun) -> Bool {
        live.withValue { reg in
            reg.runs = reg.runs.filter { $0.value.run != nil }
            reg.runs[ObjectIdentifier(run)] = Weak(run)
            return reg.killed
        }
    }

    /// SIGKILL every live run, and any started later.  Callable from any thread; never waits.
    static func killAllLive() {
        let runs: [FFmpegRun] = live.withValue { reg in
            reg.killed = true
            return reg.runs.values.compactMap { $0.run }
        }
        for run in runs { run.killNow() }
    }

    /// Test seam: undo `killAllLive()`'s mark so later runs are not killed at birth.
    static func resetAfterTerminateForTesting() {
        live.withValue { $0.killed = false }
    }

    /// Return when the process has exited.
    func exit() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            process.terminationHandler = { _ in once.resume() }
            // Already gone before the handler was set: it will not be called, so do what it would have.
            if !process.isRunning { once.resume() }
        }
    }

    /// Stop ffmpeg now.  It finishes the file it was writing and exits.
    ///
    /// Asked politely first (SIGTERM), then not: measured, a decode of a big ProRes file that has been told to stop this way goes
    /// on decoding and writing frames for as long as it is left (a stopped sweep kept running for 37 minutes, writing frames nobody
    /// collected), where the short runs a jump makes do exit on it.  So a process that is still there `killGrace` seconds later is
    /// killed.
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        guard process.isRunning else { return }
        process.terminate()
        #if !os(Windows)
        let process = self.process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGrace) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        #endif
    }

    /// Seconds a stopped ffmpeg is given to exit by itself.
    static let killGrace: TimeInterval = 2

    /// Kill ffmpeg now, without asking: for a process that is exiting and cannot wait.
    func killNow() {
        lock.lock()
        cancelled = true
        lock.unlock()
        #if !os(Windows)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        #else
        if process.isRunning { process.terminate() }
        #endif
    }

    /// Stop listening and close the read end, which deallocation does not do on Linux (see `ChildOutput.stop`).
    func closePipe() {
        output.close()
    }

    /// Throw if ffmpeg did not end well; call once it has exited.
    func finish() throws {
        // A short run exits having printed all its progress at the very end, which may not have been read yet.
        output.finish()
        errorLines.finish()

        if process.terminationStatus != 0 {
            let stderrMessage = String(data: stderrCollector.collectedData(), encoding: .utf8) ?? "<unreadable stderr>"
            Log.e("video render failed: \(stderrMessage)")
            throw NSError(
                domain: "ffmpeg",
                code: Int(process.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: "ffmpeg exited with code \(process.terminationStatus)",
                    "stderr": stderrMessage
                ]
            )
        }
        Log.d("ending ffmpeg run")
    }
}

#if os(Windows)
/// Passes on what ffmpeg writes to its pipe, as it arrives.  Windows has no `poll`, so it is a `readabilityHandler`.
private final class FFmpegOutputReader: @unchecked Sendable {
    private let pipe: Pipe
    private let handle: @Sendable (Data) -> Void
    /// Set once the pipe is closed; held while it is read, so a handler still in flight never reads a closed handle.
    private let pipeClosed = LockedBox(false)

    init(_ pipe: Pipe, _ handle: @escaping @Sendable (Data) -> Void) {
        self.pipe = pipe
        self.handle = handle
        // Typed as @Sendable here rather than left to be inferred from the assignment: Swift 6.0 did not
        // infer it for a closure assigned to this optional property inside an initializer, and rejects the assignment as converting a
        // non-sendable function value.  Newer compilers accept either.
        let onReadable: @Sendable (FileHandle) -> Void = { [pipeClosed] fileHandle in
            guard let data = pipeClosed.withValue({ closed in closed ? nil : fileHandle.availableData }) else { return }
            // Empty data is end of file: ffmpeg has closed its end.  A pipe at end of file stays readable for ever, so a handler that
            // merely returns is called again at once, in a loop, until someone removes it.  That someone is `finish()`, which only runs
            // once `exit()` has been resumed on the cooperative pool; if the pool is busy (see `shellOutOffPool`) the loop starves the
            // dispatch workers the probes need and the whole import stops, with a core at 100% (hosted 3-CPU macOS runners, BUG-006).
            guard !data.isEmpty else { fileHandle.readabilityHandler = nil; return }
            handle(data)
        }
        pipe.fileHandleForReading.readabilityHandler = onReadable
    }

    func start() {}

    /// For a child that could not be launched.
    func discard() {
        pipe.fileHandleForReading.readabilityHandler = nil
    }

    /// Pass on what is left, then close.
    func finish() {
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty { handle(rest) }
        close()
    }

    /// Stop listening and close the read end.
    func close() {
        pipe.fileHandleForReading.readabilityHandler = nil
        pipeClosed.withValue { closed in
            if !closed { try? pipe.fileHandleForReading.close() }
            closed = true
        }
    }
}
#else
/// Passes on what ffmpeg writes to its pipe, as it arrives, from a thread of its own.  Not with a `readabilityHandler`: on
/// Linux that is a libdispatch source on the descriptor, cancelled and closed under it from another thread, a suspect for
/// crashes inside libdispatch.  A thread rather than a queue or a task, so that a busy pool cannot stop the pipe being
/// drained.  Once started, only that thread reads or closes the descriptor.
private final class FFmpegOutputReader: @unchecked Sendable {
    /// How long `finish()` reads on for, when a grandchild of ffmpeg holds the pipe open.
    private static let drainLimit: TimeInterval = 5

    private let pipe: Pipe          // kept open while its descriptor is read
    private let handle: @Sendable (Data) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var drainDeadline: DispatchTime?
    /// Left once the thread has closed the pipe; any number of callers can wait for it.
    private let done = DispatchGroup()

    init(_ pipe: Pipe, _ handle: @escaping @Sendable (Data) -> Void) {
        self.pipe = pipe
        self.handle = handle
    }

    /// Call once the child is running.  `finish()` and `close()` wait for the thread this starts.
    func start() {
        done.enter()
        let thread = Thread {
            self.readToEndOfFile()
            try? self.pipe.fileHandleForReading.close()
            self.done.leave()
        }
        thread.name = "ffmpeg output"
        thread.start()
    }

    /// For a child that could not be launched, so `start()` is never called.
    func discard() {
        try? pipe.fileHandleForReading.close()
    }

    /// Pass on what is left, then close.  Every call of `handle` has returned when this does.
    func finish() {
        lock.lock()
        if drainDeadline == nil { drainDeadline = .now() + Self.drainLimit }
        lock.unlock()
        done.wait()
    }

    /// Stop listening without reading the rest; the read end is closed when this returns.
    func close() {
        lock.lock()
        stopped = true
        lock.unlock()
        done.wait()
    }

    private var isOver: Bool {
        lock.lock(); defer { lock.unlock() }
        if stopped { return true }
        guard let drainDeadline else { return false }
        return DispatchTime.now() >= drainDeadline
    }

    private func readToEndOfFile() {
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65536)
        // Asked before every read, so a grandchild that keeps writing cannot hold `finish()` either.
        while !isOver {
            var polled = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&polled, 1, 50)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else {
                Log.e("could not wait for ffmpeg's output, the rest is lost: errno \(errno)")
                return
            }
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                handle(Data(buffer[0..<count]))
            } else if count == 0 {
                return
            } else if errno != EINTR && errno != EAGAIN {
                Log.e("could not read ffmpeg's output, the rest is lost: errno \(errno)")
                return
            }
        }
    }
}
#endif

/// Resumes a continuation the first time it is asked to and never again, so two things that can both
/// say "the process is done" cannot resume it twice.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func resume() {
        lock.lock()
        let taken = continuation
        continuation = nil
        lock.unlock()
        taken?.resume()
    }
}

/// Watches ffmpeg's stderr, a chunk at a time, for lines tagged as errors.  Holds no more than the unfinished last line.
final class FFmpegErrorLines: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = Data()
    private var found = false

    /// Longest unfinished line kept.
    private static let maxPartial = 4096

    var seen: Bool {
        lock.lock(); defer { lock.unlock() }
        return found
    }

    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        for byte in data {
            // the progress line ends in a carriage return alone
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                check()
            } else if partial.count < Self.maxPartial {
                partial.append(byte)
            }
        }
    }

    /// The end of the output: an unterminated last line is a line.
    func finish() {
        lock.lock(); defer { lock.unlock() }
        check()
    }

    private func check() {
        if !found, Self.isError(String(decoding: partial, as: UTF8.self)) { found = true }
        partial.removeAll(keepingCapacity: true)
    }

    static func isError(_ line: String) -> Bool {
        guard line.contains("[error]") || line.contains("[fatal]") || line.contains("[panic]") else { return false }
        // a hardware decoder that is not there falls back to software, which decodes every picture
        return !line.contains("hwaccel")
    }
}

/// The last of what ffmpeg printed, for the message of a run that failed.
final class StderrCollector: @unchecked Sendable {
    /// Kept to between this and twice this, so that a long run's progress lines do not pile up.
    static let limit = 64 * 1024

    private var data = Data()
    private let lock = NSLock()

    func append(_ newData: Data) {
        lock.lock()
        data.append(newData)
        if data.count > 2 * Self.limit { data = Data(data.suffix(Self.limit)) }
        lock.unlock()
    }

    func collectedData() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}


/// `shellOut` without holding a thread of Swift's cooperative pool while the child runs.  The pool is as wide as the machine has cores,
/// and `shellOut` blocks its thread until the child exits; a few of those at once on a 3-CPU machine take the whole pool, so nothing
/// that has to be resumed on it (the end of an ffmpeg run, say) can run, and a probe that is waiting for that blocks for ever.
func shellOutOffPool(to executable: String, arguments: [String]) async throws -> String {
    try await offPoolCancellable { try shellOut(to: executable, arguments: arguments) }
}

/// Runs blocking work that shells out, off the cooperative pool.  Cancelling the caller kills the child that is running and starts
/// no more, and the call throws `CancellationError`, as it does when the process is quitting: work that swallows a child's failure
/// must not have its answer taken for one.
func offPoolCancellable<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let cancellation = ChildCancellation()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try ChildCancellation.$current.withValue(cancellation) { try work() } }
                if cancellation.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { continuation.resume(with: result) }
            }
        }
    } onCancel: {
        cancellation.cancel()
    }
}

/// How many frames the first video stream has, or 0 if it cannot be told.  Tries the header first (instant; an estimate from duration
/// and rate when the container has no count), then counts packets (no decoding), and only then decodes the whole video.
func videoFrameCount(of path: String, ffprobePath: String) -> Int {
    if let count = VideoProbe.probe(videoAt: path)?.frameCount, count > 0 {
        Log.i("frame count from header: \(count)")
        return count
    }
    return videoPacketCount(of: path, ffprobePath: ffprobePath) ?? 0
}

/// The video stream's frame count the exact ways: a packet count, which demuxes without decoding, and only then a decode of
/// everything.  nil if neither says.
func videoPacketCount(of path: String, ffprobePath: String) -> Int? {
    for (flag, key) in [("-count_packets", "nb_read_packets"), ("-count_frames", "nb_read_frames")] {
        let output: String
        do {
            output = try shellOut(
              to: ffprobePath,
              arguments: [
                "-v", "error", flag, "-select_streams", "v:0",
                "-show_entries", "stream=\(key)",
                "-of", "default=noprint_wrappers=1:nokey=1",
                path
              ],
              timeout: ShellOutLimit.wholeFile(path))
        } catch is ShellOutTimeout {
            return nil          // decoding everything would only take longer
        } catch {
            continue
        }
        if let count = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)), count > 0 {
            Log.i("frame count from \(flag): \(count)")
            return count
        }
    }
    return nil
}


/// Every ffmpeg star started, and every cancellable ffprobe, killed at once: for a process that is exiting.
public enum FFmpegProcesses {
    /// Kills the ffmpegs of live `VideoFrameSource`s first (so a source reads the kill as a stop,
    /// not a failure), then every other live `FFmpegRun` and `ChildCancellation` child.  Callable from any thread.
    public static func terminateAllNow() {
        VideoFrameSource.terminateAllNow()
        FFmpegRun.killAllLive()
        ChildCancellation.killAllLive()
    }
}
