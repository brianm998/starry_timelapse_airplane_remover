import Foundation
import logging

/// The sound of an imported video, kept beside its frames so that a render can put it back.
///
/// `decodeVideo` takes a video apart into frames and a sound file, and rendering joins them again.
/// Two things used to go wrong, both over audio that was not AAC (PCM, which is what editors and
/// many cameras write, AC-3, FLAC, Opus, ...):
///
///  1. The file was always `audio.aac`, written with `-acodec copy`, and an `.aac` file holds
///     nothing but AAC.  ffmpeg refused, `decodeVideo` threw, and the whole import failed over
///     the sound track.
///  2. Whatever the file held was then copied into the render, which only works in a container
///     that accepts that codec.  WebM takes Opus and Vorbis only (so AAC failed there), QuickTime
///     refuses FLAC and Opus, and ffmpeg will write PCM into an MP4 that almost nothing can play.
///
/// So now:
///
///  - the sound is kept in its own codec, untouched, wherever that is possible: AAC as
///    `audio.aac`, as before, and anything else in `audio.mka`, a Matroska audio file, which takes
///    every codec.  If even that fails it is re-encoded to AAC, and if that fails too the import
///    carries on without sound: the frames are what the import is for.
///  - a render asks ffmpeg what its output container accepts and takes the first of: the sound as
///    it is, AAC, Opus (which is what WebM wants), or no sound.  A render never fails over its audio.
public enum AudioSidecar {

    /// AAC as it came (ADTS, which is all a `.aac` file can hold), and where audio is re-encoded
    /// to when its own codec cannot be kept.
    public static let aacFilename = "audio.aac"

    /// Any other codec, copied untouched into a Matroska audio file.
    public static let losslessFilename = "audio.mka"

    /// What an extraction writes into until it has succeeded, so that no render takes a half-written file for the sound.
    /// The extension is what tells ffmpeg which container to write.
    static let aacPartialFilename = "audio.partial.aac"
    static let losslessPartialFilename = "audio.partial.mka"
    static let partialFilenames = [aacPartialFilename, losslessPartialFilename]

    // MARK: - ffmpeg, as closures so tests need none

    /// What this file needs from ffmpeg and ffprobe.
    struct Tools: Sendable {
        /// The codec of the first audio stream in a file (`aac`, `pcm_s16le`, ...), or nil if it has
        /// none or ffprobe could not say.
        var audioCodec: @Sendable (_ path: String) -> String?

        /// Runs ffmpeg with these arguments; true if it succeeded.  Blocking: for a render's short trials.
        var ffmpeg: @Sendable (_ arguments: [String]) -> Bool

        /// Runs ffmpeg for an import's extraction: off the cooperative pool, stopped when the calling task is
        /// cancelled, and killed on quit (it is an `FFmpegRun`).  False if it failed or was cancelled.
        var extractFFmpeg: @Sendable (_ arguments: [String]) async -> Bool

        init(audioCodec: @escaping @Sendable (_ path: String) -> String?,
             ffmpeg: @escaping @Sendable (_ arguments: [String]) -> Bool,
             extractFFmpeg: (@Sendable (_ arguments: [String]) async -> Bool)? = nil)
        {
            self.audioCodec = audioCodec
            self.ffmpeg = ffmpeg
            let fallback: @Sendable ([String]) async -> Bool = { arguments in ffmpeg(arguments) }
            self.extractFFmpeg = extractFFmpeg ?? fallback
        }

        static func bundled(ffmpegPath: String = ToolPaths.ffmpeg,
                            ffprobePath: String = ToolPaths.ffprobe) -> Tools
        {
            Tools(
              audioCodec: { path in
                  let output = try? shellOut(to: ffprobePath, arguments: [
                      "-v", "error", "-select_streams", "a:0",
                      "-show_entries", "stream=codec_name",
                      "-of", "default=noprint_wrappers=1:nokey=1",
                      path,
                  ])
                  let name = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                  return name.isEmpty ? nil : name
              },
              ffmpeg: { arguments in
                  var all = ["-hide_banner", "-nostdin", "-loglevel", "error"]
                  all += arguments
                  do {
                      _ = try shellOut(to: ffmpegPath, arguments: all, timeout: nil)   // an encode
                      return true
                  } catch {
                      Log.d("ffmpeg \(arguments.joined(separator: " ")) failed: \(error)")
                      return false
                  }
              },
              extractFFmpeg: { arguments in
                  let run: FFmpegRun
                  do {
                      run = try FFmpegRun(arguments: ["-loglevel", "error"] + arguments,
                                          totalFrames: nil,
                                          ffmpegPath: ffmpegPath,
                                          outputFolder: "") { _, _, _ in }
                  } catch {
                      Log.d("ffmpeg \(arguments.joined(separator: " ")) could not start: \(error)")
                      return false
                  }
                  await withTaskCancellationHandler {
                      await run.exit()
                  } onCancel: {
                      run.cancel()
                  }
                  run.stopListening()
                  // Not `finish()`: an attempt that fails on purpose is not an error to log.
                  let ok = !run.wasCancelled && run.process.terminationStatus == 0
                  if !ok { Log.d("ffmpeg \(arguments.joined(separator: " ")) failed or was stopped") }
                  return ok
              })
        }
    }

    // MARK: - finding it

    /// The sound file `decodeVideo` left in a decoded folder, or nil if there is none.  An empty file
    /// is not one: a failed run of ffmpeg leaves those.
    public static func path(in directory: String) -> String? {
        for name in [losslessFilename, aacFilename] {
            let path = "\(directory)/\(name)"
            if isUsable(path) { return path }
        }
        return nil
    }

    private static func isUsable(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey])
        return (values?.fileSize ?? 0) > 0
    }

    // MARK: - importing

    /// Keeps the first audio stream of `input` in `directory`, and returns the name of the file, or
    /// nil if it could not be kept.  Never throws: see the type's comment.
    static func extract(from input: String, into directory: String, tools: Tools = .bundled()) async -> String? {
        let fileManager = FileManager.default

        // A sound file left by an earlier import of something else into this folder must not be
        // mistaken for this one's.
        for name in [losslessFilename, aacFilename] + partialFilenames {
            try? fileManager.removeItem(atPath: "\(directory)/\(name)")
        }

        // ffprobe blocks: not on the cooperative pool.
        let codec: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: tools.audioCodec(input)) }
        }

        // In order of preference: untouched, then re-encoded.
        var attempts: [(file: String, codecArguments: [String], what: String)] = []
        if codec == "aac" {
            attempts.append((aacFilename, ["-c:a", "copy"], "AAC as it is"))
        }
        attempts.append((losslessFilename, ["-c:a", "copy"], "\(codec ?? "its own codec") as it is, in Matroska"))
        attempts.append((aacFilename, ["-c:a", "aac", "-b:a", "320k"], "re-encoded to AAC"))

        for attempt in attempts {
            if Task.isCancelled { return nil }
            let path = "\(directory)/\(attempt.file)"
            let partial = "\(directory)/\(attempt.file == aacFilename ? aacPartialFilename : losslessPartialFilename)"
            var arguments = ["-y", "-i", input, "-map", "0:a:0", "-vn"]
            arguments += attempt.codecArguments
            arguments.append(partial)

            let ok = await tools.extractFFmpeg(arguments)
            if ok, !Task.isCancelled, isUsable(partial) {
                do {
                    try fileManager.moveItem(atPath: partial, toPath: path)
                    Log.i("kept the audio of \(input) as \(attempt.file): \(attempt.what)")
                    return attempt.file
                } catch {
                    Log.w("could not move the audio of \(input) into place: \(error)")
                }
            }
            // a run that failed leaves an empty or half-written file
            try? fileManager.removeItem(atPath: partial)
            if Task.isCancelled { return nil }
        }

        Log.w("could not keep the audio of \(input); importing it without sound")
        return nil
    }

    // MARK: - keeping it in the background

    private struct Job {
        let id: UUID
        let task: Task<Void, Never>
    }

    /// The extractions under way, by the resolved path of the folder each writes into.
    private static let jobs = LockedBox<[String: Job]>([:])

    /// Starts keeping the sound of `input` in `directory` and returns at once.  An extraction already under way into that folder is
    /// stopped and waited for first, so two never write the same files.  Cancelling the returned task stops ffmpeg.
    @discardableResult
    static func start(from input: String, into directory: String, tools: Tools = .bundled()) -> Task<Void, Never> {
        let key = resolvedPath(directory)
        let id = UUID()
        return jobs.withValue { jobs in
            let earlier = jobs[key]?.task
            earlier?.cancel()
            // the entry is removed by the task itself, which cannot happen before it is made: that takes this lock
            let task = Task {
                await earlier?.value
                if !Task.isCancelled { _ = await extract(from: input, into: directory, tools: tools) }
                Self.jobs.withValue { if $0[key]?.id == id { $0[key] = nil } }
            }
            jobs[key] = Job(id: id, task: task)
            return task
        }
    }

    /// Returns once no extraction into `directory` is under way.  Cancelling the caller throws `CancellationError` at once and
    /// leaves the extraction running: it belongs to the video's frame source, not to whoever waits for it.
    public static func waitForPending(in directory: String) async throws {
        let key = resolvedPath(directory)
        try Task.checkCancellation()
        // a job that replaced the one waited for is waited for too
        while let job = jobs.get()[key] {
            try await wait(for: job.task)
        }
    }

    private static func wait(for task: Task<Void, Never>) async throws {
        let waiter = LockedBox<(continuation: CheckedContinuation<Void, Never>?, resumed: Bool)>((nil, false))
        let resume: @Sendable () -> Void = {
            let continuation = waiter.withValue { state -> CheckedContinuation<Void, Never>? in
                defer { state = (nil, true) }
                return state.continuation
            }
            continuation?.resume()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let alreadyOver = waiter.withValue { state -> Bool in
                    if state.resumed { return true }
                    state.continuation = continuation
                    return false
                }
                if alreadyOver { continuation.resume(); return }
                Task {
                    await task.value
                    resume()
                }
            }
        } onCancel: {
            resume()
        }
        try Task.checkCancellation()
    }

    // MARK: - rendering

    /// `plan`, once the sound is there: waits for an extraction under way into `directory`, and if the sound is then missing (the
    /// sequence was closed, or star quit, before it was kept) extracts it again from `sourceVideoPath`.  Only into a folder whose
    /// extraction record names that video.  Cancelling the caller stops the wait, not the extraction.
    public static func planWhenReady(in directory: String,
                                     sourceVideoPath: String?,
                                     formatArguments: [String],
                                     outputExtension: String) async throws -> AudioPlan
    {
        try await planWhenReady(in: directory, sourceVideoPath: sourceVideoPath, formatArguments: formatArguments,
                                outputExtension: outputExtension, tools: .bundled())
    }

    static func planWhenReady(in directory: String,
                              sourceVideoPath: String?,
                              formatArguments: [String],
                              outputExtension: String,
                              tools: Tools) async throws -> AudioPlan
    {
        try await waitForPending(in: directory)
        if path(in: directory) == nil, let sourceVideoPath,
           FileManager.default.fileExists(atPath: sourceVideoPath),
           FrameExtractionSidecar.read(inFolder: directory)?.videoPath == sourceVideoPath
        {
            start(from: sourceVideoPath, into: directory, tools: tools)
            try await waitForPending(in: directory)
        }
        return plan(in: directory, formatArguments: formatArguments, outputExtension: outputExtension, tools: tools)
    }

    /// How to put the sound in `directory` into a render, for the output ffmpeg will be given:
    /// `formatArguments` is its `-f <muxer>` if it will be told one, and `outputExtension` is the
    /// output file's extension if the muxer is to be chosen by that instead.
    public static func plan(in directory: String,
                            formatArguments: [String],
                            outputExtension: String) -> AudioPlan
    {
        plan(in: directory, formatArguments: formatArguments, outputExtension: outputExtension, tools: .bundled())
    }

    static func plan(in directory: String,
                     formatArguments: [String],
                     outputExtension: String,
                     tools: Tools) -> AudioPlan
    {
        guard let sidecar = path(in: directory) else {
            return .none("there is no sound file beside the frames")
        }
        let codec = tools.audioCodec(sidecar)
        let container = Container(formatArguments: formatArguments, outputExtension: outputExtension)

        // In order of preference.  AAC and Opus are skipped when the sound already is that, as
        // re-encoding it would be pointless and, if the copy was refused, so would be the result.
        var candidates: [(codecArguments: [String], what: String)] = []
        if container.playsCopied(codec) {
            candidates.append((["-c:a", "copy"], "the original \(codec ?? "audio"), copied as it is"))
        }
        if codec != "aac" {
            candidates.append((["-c:a", "aac", "-b:a", "320k"], "re-encoded to AAC"))
        }
        if codec != "opus" {
            // the encoder ffmpeg has built in, which it still calls experimental
            candidates.append((["-c:a", "opus", "-strict", "-2", "-b:a", "192k"], "re-encoded to Opus"))
        }

        for candidate in candidates {
            if accepts(candidate.codecArguments, sidecar: sidecar,
                       formatArguments: formatArguments, outputExtension: outputExtension, tools: tools)
            {
                let plan = AudioPlan(inputArguments: ["-i", sidecar],
                                     codecArguments: candidate.codecArguments,
                                     summary: candidate.what)
                Log.i("audio for the render: \(plan.summary)")
                return plan
            }
        }

        let plan = AudioPlan.none("this container takes neither \(codec ?? "the audio"), AAC nor Opus")
        Log.w("audio for the render: \(plan.summary); rendering without sound")
        return plan
    }

    /// Whether ffmpeg can write half a second of the sound with these options into the output it
    /// will be asked for.  A container that cannot hold a codec says so when it writes the header,
    /// before any frame is encoded, so this is quick and costs a render nothing.
    private static func accepts(_ codecArguments: [String],
                                sidecar: String,
                                formatArguments: [String],
                                outputExtension: String,
                                tools: Tools) -> Bool
    {
        let ext = outputExtension.isEmpty ? "tmp" : outputExtension
        let trial = FileManager.default.temporaryDirectory
          .appendingPathComponent("star-audio-trial-\(UUID().uuidString).\(ext)")
          .path
        defer { try? FileManager.default.removeItem(atPath: trial) }

        var arguments = ["-y", "-i", sidecar, "-map", "0:a:0", "-t", "0.5"]
        arguments += codecArguments
        arguments += formatArguments
        arguments.append(trial)
        return tools.ffmpeg(arguments)
    }

    // MARK: - containers

    /// The one family of containers where what ffmpeg will write is wider than what plays.
    enum Container: Equatable {
        case mp4Family
        case other

        private static let mp4Formats: Set<String> = ["mp4", "ipod", "psp", "3gp", "3g2", "f4v", "ismv"]
        private static let mp4Extensions: Set<String> = ["mp4", "m4v", "m4a", "3gp", "3g2", "f4v"]

        init(formatArguments: [String], outputExtension: String) {
            if let flag = formatArguments.firstIndex(of: "-f"), flag + 1 < formatArguments.count {
                self = Self.mp4Formats.contains(formatArguments[flag + 1]) ? .mp4Family : .other
            } else {
                self = Self.mp4Extensions.contains(outputExtension.lowercased()) ? .mp4Family : .other
            }
        }

        /// Whether copying `codec` into this container is a good idea, as opposed to merely
        /// possible.  ffmpeg writes PCM, FLAC, Opus and MP2 into an MP4, but QuickTime, browsers and
        /// phones mostly do not play the result, so there only what does play is copied.  Elsewhere
        /// ffmpeg's own answer is enough, and `nil`, a codec that could not be identified, gets
        /// the benefit of the doubt.
        func playsCopied(_ codec: String?) -> Bool {
            guard self == .mp4Family, let codec else { return true }
            return ["aac", "mp3", "ac3", "eac3", "alac"].contains(codec)
        }
    }
}

/// What a render does about the sound of the video it was made from.
public struct AudioPlan: Equatable, Sendable {
    /// The ffmpeg arguments that add the sound as an input (`-i <file>`), or nothing.
    public let inputArguments: [String]

    /// The ffmpeg output arguments for the sound stream (`-c:a copy`, ...), or nothing.
    public let codecArguments: [String]

    /// One line on what happens and why, for the log.
    public let summary: String

    public init(inputArguments: [String], codecArguments: [String], summary: String) {
        self.inputArguments = inputArguments
        self.codecArguments = codecArguments
        self.summary = summary
    }

    /// False if the render goes without sound.
    public var hasAudio: Bool { !inputArguments.isEmpty }

    /// A render without sound, and why.
    public static func none(_ reason: String) -> AudioPlan {
        AudioPlan(inputArguments: [], codecArguments: [], summary: "no sound: \(reason)")
    }
}
