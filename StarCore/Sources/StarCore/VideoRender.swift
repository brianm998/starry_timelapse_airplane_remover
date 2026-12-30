import Foundation
import logging

/// Where a video was written, and how many of the sequence's frames are not in it for want of a finished image.
public struct RenderedVideo: Sendable, Equatable {
    public let path: String
    public let missingFrames: Int
    public let totalFrames: Int
}

/// Renders a finished sequence's output frames to a video with ffmpeg, the way the daemon's `Export.Video` does: a concat list of
/// exactly the frames processing wrote (see `VideoExport`), encoded with the config's video settings.  Those are the imported
/// video's when the sequence came from one, else `Config`'s defaults (30 fps, ProRes, `.mov`).
///
/// - Parameters:
///   - sourceFilenames: the sequence's input file names or paths in frame order; the output frames carry the same names.
///   - videoPath: where to write; nil is `VideoExport.defaultOutputPath`.
/// - Returns: the path written and the frames left out.  Throws when no output frame exists or ffmpeg fails.
@discardableResult
public func renderOutputVideo(
    config: Config,
    sourceFilenames: [String],
    videoPath: String? = nil,
    progress: @escaping ProgressCallback = { _, _, _ in }
) async throws -> RenderedVideo {
    let videoInfo = VideoInfo(frameRate: config.frameRate, codec: config.codec, encoder: config.encoder,
                              pixelFormat: config.pixelFormat, muxer: config.muxer, hasAudio: config.hasAudio,
                              color: config.videoColor, lines: config.videoLines)
    guard videoInfo.frameRate.rawValue > 0 else { throw localized("error.invalid_frame_rate", videoInfo.frameRate.rawString) }

    let target = videoPath ?? VideoExport.defaultOutputPath(config: config, muxer: videoInfo.muxer)
    let frameDir = config.outputSequenceDirname
    let found = VideoExport.finalFrames(outputDir: frameDir, sourceFilenames: sourceFilenames)
    if let refusal = VideoExport.targetRefusal(target: target, sourceVideoPath: config.sourceVideoPath,
                                               inputs: sourceFilenames + found.files) {
        throw refusal
    }
    guard ToolPaths.isAvailable else {
        throw "ffmpeg and ffprobe are needed to render a video, but none were found. Looked for them in $\(ToolPaths.directoryOverrideVariable), beside the executable, external_binaries/bin of a build tree, then on PATH."
    }
    guard !found.files.isEmpty else { throw "nothing to render: no processed frames found in \(frameDir)" }
    if !found.missing.isEmpty {
        Log.w("render video: \(found.missing.count) of \(sourceFilenames.count) frames have no output in \(frameDir) and are left out")
    }

    let decodedDir = (sourceFilenames.first.map { $0.pathDeletingLastComponent }) ?? config.outputPath
    let audio = videoInfo.hasAudio
      ? try await AudioSidecar.planWhenReady(in: decodedDir, sourceVideoPath: config.sourceVideoPath,
                                             formatArguments: ["-f", videoInfo.muxer.rawValue], outputExtension: "")
      : AudioPlan.none("the video has none")

    try FileManager.default.createDirectory(
        atPath: target.pathDeletingLastComponent, withIntermediateDirectories: true)
    let listPath = NSTemporaryDirectory() + "/star-render-\(UUID().uuidString).ffconcat"
    try VideoExport.concatList(files: found.files, frameRate: videoInfo.frameRate)
        .write(toFile: listPath, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: listPath) }

    let frameCount = found.files.count
    let outputPath = config.outputPath
    try await VideoExport.encodeReplacing(target, muxer: videoInfo.muxer) { partial in
        try await runCancellableFFmpegWithProgress(
            arguments: VideoExport.arguments(listPath: listPath, audio: audio, videoInfo: videoInfo, outputVideoPath: partial),
            totalFrames: frameCount, outputFolder: outputPath, progress: progress)
    }
    return RenderedVideo(path: target, missingFrames: found.missing.count, totalFrames: sourceFilenames.count)
}

/// Extensions the cli (and the desktop's file chooser) treat as a video rather than an image sequence directory.
public let videoFileExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg"]

public func isVideoFile(path: String) -> Bool {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
    return videoFileExtensions.contains(path.pathFileExtension.lowercased())
}
