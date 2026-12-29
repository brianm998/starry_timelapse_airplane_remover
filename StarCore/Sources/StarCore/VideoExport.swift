import Foundation
import logging

// What `Export.Video` hands to ffmpeg, kept apart from the handler so the file naming and the
// command line can be tested without running an encode.
//
// Processing writes each final frame to `<Config.outputSequenceDirname>/<source file name>`:
// the source frame's own name and extension, in a directory named after the sequence
// (`<outputPath>/seq-star-v-0_12_1/LRT_00080.tif`).  A video import decodes to
// `<video dir>/<name>/image_%04d.tiff`, and its output frames keep those names the same way.
// The names are whatever the camera or the decoder made, and the numbers in them need not start
// at 1 or be contiguous, so there is no `%04d` pattern that fits them all; and ffmpeg's `glob`
// pattern type, which the macOS gui uses, is not built into the Windows ffmpeg.  The frames
// therefore reach ffmpeg as a concat list of exactly the files the session expects, in frame
// order.
public enum VideoExport {

    /// The final frames of a session, split by whether processing has written them.
    public struct FinalFrames {
        /// Full paths of the frames on disk, in frame order.
        public let files: [String]
        /// File names the session expects in the output directory but did not find there.
        public let missing: [String]
    }

    /// Looks for each of the session's frames in `outputDir`.
    ///
    /// `sourceFilenames` are the sequence's file names or paths, in frame order; only the last
    /// path component of each is used, because that is the name the output frame carries.
    public static func finalFrames(
        outputDir: String,
        sourceFilenames: [String],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> FinalFrames {
        var files: [String] = []
        var missing: [String] = []
        for source in sourceFilenames {
            let name = source.pathLastComponent
            let path = "\(outputDir)/\(name)"
            if fileExists(path) {
                files.append(path)
            } else {
                missing.append(name)
            }
        }
        return FinalFrames(files: files, missing: missing)
    }

    /// The contents of an ffmpeg concat-demuxer list for `files`, one frame each.
    ///
    /// Each entry says how long its frame lasts twice over, and both are needed.  `duration`
    /// spaces the frames' timestamps `1/frameRate` apart.  `option framerate` goes to the image
    /// demuxer that reads the file, which otherwise stamps every frame with a default 25 fps
    /// length of its own, and ffmpeg's constant-frame-rate output trusts that length over the
    /// spacing: at 24 and 25 fps that is harmless, but from 29.97 up it duplicates frames, up to
    /// one at the start and one at the end (a 40-frame list made 41 frames at 30 fps and 42 at
    /// 60).  With both, the output has exactly one frame per entry at every rate.
    ///
    /// The list is a line to a directive, so a name with a line break in it cannot be written: it
    /// is refused, not written as two lines that mean something else.
    public static func concatList(files: [String], frameRate: FrameRate) throws -> String {
        let rate = frameRate.rawString
        let duration = String(format: "%.9f", 1.0 / frameRate.rawValue)
        var list = "ffconcat version 1.0\n"
        for file in files {
            if file.contains("\n") || file.contains("\r") { throw UnlistableName(path: file) }
            list += "file \(quoted(file))\noption framerate \(rate)\nduration \(duration)\n"
        }
        return list
    }

    /// A name that cannot be written in a list, because the list is one directive to a line.
    public struct UnlistableName: Error, CustomStringConvertible {
        public let path: String
        public var description: String { "the frame file name \(path.debugDescription) contains a line break" }
    }

    /// `path` as a single-quoted concat-list token.  Inside the quotes ffmpeg reads every
    /// character literally — backslashes in a Windows path included — except the quote itself,
    /// which is closed, escaped and reopened.
    public static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `values` with the entries named in `preferred` moved to the front, in that order; the
    /// rest keep their relative order.  The Render Video dialog opens on the first entry of
    /// each list, and the capability graph is generated alphabetically, so an unordered list
    /// opens on `3g2` rather than `mp4` for h264 and on whichever
    /// pixel format sorts first, which ffmpeg then cannot write a header for.
    public static func prioritized(_ values: [String], preferred: [String]) -> [String] {
        preferred.filter(values.contains) + values.filter { !preferred.contains($0) }
    }

    public static let preferredMuxers = ["mp4", "mov", "matroska", "webm", "avi"]
    public static let preferredPixelFormats = ["yuv420p", "yuv420p10le", "yuv422p", "yuv444p"]

    /// The video's path when the client did not choose one: next to the output sequence's
    /// directory, named after it, in the chosen container.  The macOS gui's render sheet
    /// defaults to the same name.  The extension is the container's own, not its muxer name:
    /// Matroska's muxer is called `matroska` and its files are `.mkv`, and a file named
    /// `.matroska` opens in nothing.
    public static func defaultOutputPath(config: Config, muxer: FFmpegMuxer) -> String {
        "\(config.outputPath)/\(config.basename).\(muxer.defaultFileExtension ?? muxer.rawValue)"
    }

    /// The message that refuses `target` when it is the source video or one of the `inputs`
    /// (every file the encode reads: input frames, output frames, the config file), else nil.
    /// ffmpeg is always run with `-y`, so such a render would overwrite its own source.  A
    /// target that does not exist yet is never refused.
    public static func targetRefusal(target: String, sourceVideoPath: String?, inputs: [String]) -> String? {
        guard FileManager.default.fileExists(atPath: target) else { return nil }
        for candidate in [sourceVideoPath].compactMap({ $0 }) + inputs where isSameFileSystemItem(target, candidate) {
            return localized("error.render_target_is_input", target)
        }
        return nil
    }

    /// The ffmpeg command line that encodes the frames listed in `listPath` — plus the video's
    /// own sound, as `audio` plans it — to `outputVideoPath`, in the container `videoInfo` names.
    ///
    /// The colours are converted and tagged as `videoInfo.color` says (`VideoColor`).
    ///
    /// `-r` follows the inputs, so it is the output frame rate: with the list's per-frame
    /// durations it gives exactly one output frame per image in constant-frame-rate
    /// containers, and sets the stream's rate in the others.
    public static func arguments(
        listPath: String,
        audio: AudioPlan,
        videoInfo: VideoInfo,
        outputVideoPath: String
    ) -> [String] {
        let encoderName = videoInfo.encoder?.rawValue ?? videoInfo.codec.rawValue

        var args = ["-f", "concat", "-safe", "0", "-i", listPath]
        args += audio.inputArguments
        args += [
            "-r", videoInfo.frameRate.rawString,
        ]
        args += videoInfo.color.encodeArguments(pixelFormat: videoInfo.pixelFormat.rawValue,
                                                size: videoInfo.resolution.ffmpegScaleSize, lines: videoInfo.lines)
        args += [
            "-c:v", encoderName,
            "-pix_fmt", videoInfo.pixelFormat.rawValue,
        ]
        // for the GPU encoders whose own default quality is poor (see FFmpegHardware.swift)
        args += videoInfo.encoder?.defaultQualityArguments ?? []
        args += audio.codecArguments
        args += ["-f", videoInfo.muxer.rawValue, "-y", outputVideoPath]
        return args
    }

    /// Muxers that write more files than the one named, or name other files after it.  Renaming only the named file
    /// would leave the rest behind under the partial name, so these are written straight to the target.
    static let multiFileMuxers: Set<FFmpegMuxer> = [
        .dash, .hds, .hls, .image2, .segment, .smoothstreaming, .ssegment, .stream_segment, .tee, .webm_chunk,
    ]

    /// Runs `encode` so that a video already at `target` is replaced only by a finished one.
    ///
    /// `encode` is handed a hidden file beside the target (`partialPath`) to write, which is renamed over the target
    /// when it returns.  When it throws, a cancel included, only that file is removed.  A `multiFileMuxers` encode is
    /// handed the target itself.
    public static func encodeReplacing(
        _ target: String,
        muxer: FFmpegMuxer,
        encode: @Sendable (_ outputPath: String) async throws -> Void
    ) async throws {
        if multiFileMuxers.contains(muxer) {
            let before = outputFileState(at: target)
            do {
                try await encode(target)
            } catch {
                removePartialOutput(at: target, before: before)
                throw error
            }
            return
        }
        // a link is followed, as ffmpeg writing to it would: the video stays where the link points
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: target)) != nil
        let destination = isLink ? URL(fileURLWithPath: target).resolvingSymlinksInPath().path : target
        removeStalePartials(in: destination.pathDeletingLastComponent)
        let partial = partialPath(for: destination)
        // gone already after a rename
        defer {
            if FileManager.default.fileExists(atPath: partial) {
                do {
                    try FileManager.default.removeItem(atPath: partial)
                    Log.i("removed the partial video \(partial)")
                } catch {
                    Log.w("could not remove the partial video \(partial): \(error)")
                }
            }
        }
        try await encode(partial)
        try renameReplacingDestination(from: partial, to: destination)
    }

    /// `<dir>/.<name>.<uuid>.partial.<ext>`: hidden, unique, and with the target's extension.
    static func partialPath(for target: String) -> String {
        var name = target.pathLastComponent.pathDeletingExtension
        // the whole file name has to fit in 255 bytes
        while name.utf8.count > 150 { name.removeLast() }
        let ext = target.pathFileExtension
        let file = ".\(name).\(UUID().uuidString).partial" + (ext.isEmpty ? "" : ".\(ext)")
        return (target.pathDeletingLastComponent as NSString).appendingPathComponent(file)
    }

    static func isPartialName(_ name: String) -> Bool {
        name.range(of: #"^\..*\.[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\.partial(\.[^.]+)?$"#,
                   options: .regularExpression) != nil
    }

    /// Removes the partial videos a killed render left in `directory`.  One written to in the last `minimumAge` is
    /// kept: it may be another render's, still going.
    static func removeStalePartials(in directory: String, minimumAge: TimeInterval = 15 * 60) {
        let directory = directory.isEmpty ? "." : directory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        let cutoff = Date().addingTimeInterval(-minimumAge)
        for name in names where isPartialName(name) {
            let path = (directory as NSString).appendingPathComponent(name)
            guard let modified = outputFileState(at: path)?.modified, modified < cutoff else { continue }
            do {
                try FileManager.default.removeItem(atPath: path)
                Log.i("removed a partial video left by an earlier render: \(path)")
            } catch {
                Log.w("could not remove the partial video \(path): \(error)")
            }
        }
    }

    /// What was at an output path, so a failed encode can tell a file it wrote from one that was already there.
    public struct OutputFileState: Equatable {
        public let fileNumber: UInt64?
        public let size: UInt64
        public let modified: Date?
        public init(fileNumber: UInt64?, size: UInt64, modified: Date?) {
            self.fileNumber = fileNumber; self.size = size; self.modified = modified
        }
    }

    /// nil when nothing is at `path`.
    public static func outputFileState(at path: String) -> OutputFileState? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return OutputFileState(fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
                               size: (attrs[.size] as? NSNumber)?.uint64Value ?? 0,
                               modified: attrs[.modificationDate] as? Date)
    }

    /// Removes the file a failed or cancelled encode left at `path`, unless it is exactly what was there before
    /// the encode began (ffmpeg failed before it opened its output, so a good earlier video must stay).
    public static func removePartialOutput(at path: String, before: OutputFileState?) {
        guard let now = outputFileState(at: path) else { return }
        if let before, before == now {
            Log.i("kept \(path): the failed encode did not change it")
            return
        }
        do {
            try FileManager.default.removeItem(atPath: path)
            Log.i("removed the partial video \(path)")
        } catch {
            Log.w("could not remove the partial video \(path): \(error)")
        }
    }
}
