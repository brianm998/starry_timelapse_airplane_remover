import Foundation
import logging

extension VideoFrameSource {

    /// `<video dir>/<sanitized video name>/`, where a video's frames go (the gui, the daemon and the cli all use it).
    ///
    /// With `parentFolder` the frames go in `<parentFolder>/<sanitized video name>/` instead, for a user who has pointed the working
    /// files at another volume.
    ///
    /// Sanitizes only the new folder's name.  Sanitizing the whole path turned a Windows path like C:\Users\me\Desktop\x.mp4 into the
    /// relative path C__Users_me_Desktop_x, which ffmpeg then failed to write to (EIO, -5).
    public static func outputFolder(forVideoAt videoPath: String, in parentFolder: String? = nil) -> String {
        let url = URL(fileURLWithPath: videoPath)
        let parent = parentFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? url.deletingLastPathComponent()
        return parent
          .appendingPathComponent(url.deletingPathExtension().lastPathComponent.sanitized)
          .path
    }

    /// Sets up the extraction of a video's frames and starts it, returning at once: the frames arrive in the background.
    ///
    /// The timestamp table (what a jump seeks by) takes a read of the whole file, so it is only waited for when the count or a resume
    /// needs it; otherwise the source reads it in the background and jumps start when it arrives.  Cancelling kills the ffprobe
    /// being waited on.
    ///
    /// `requireExactCount`: the frame count is read exactly (the header's own, else a packet count) rather than estimated from the
    /// duration, so that it never changes under a client that has already sized its frame arrays to it.
    public static func make(
      videoPath: String,
      format: FrameDecodeFormat = .tiff16,
      settings: FrameExtractionSettings = .default,
      requireExactCount: Bool = true,
      framesParentFolder: String? = nil
    ) async throws -> VideoFrameSource {
        let folder = outputFolder(forVideoAt: videoPath, in: framesParentFolder)
        let fileManager = FileManager.default
        let createdOutputFolder = !fileManager.fileExists(atPath: folder)

        // The probes block, so they run off the cooperative pool; a caller that gives up kills the one that is running.
        let prepared = try await offPoolCancellable {
            prepare(videoPath: videoPath, format: format, settings: settings, requireExactCount: requireExactCount)
        }
        try Task.checkCancellation()

        var existing = IndexSet()
        var usedFormat = format
        var digits = prepared.digits
        var accessKind = prepared.accessKind
        var count = prepared.frameCount
        var exact = prepared.countIsExact
        var times = prepared.times
        var tableWasRead = prepared.tableWasRead

        if let sidecar = FrameExtractionSidecar.read(inFolder: folder) {
            // Frames of this video are already there (an extraction that was interrupted, or finished): carry on from them.
            guard sidecar.matchesVideo(), sidecar.videoPath == videoPath else {
                throw FrameSourceError("\(folder) holds the frames of a different version of this video")
            }
            if sidecar.format.producesSameFrames(as: format) {
                usedFormat = sidecar.format
                digits = sidecar.digits
                accessKind = sidecar.accessKind
                if sidecar.countIsExact || !exact { count = sidecar.frameCount; exact = sidecar.countIsExact }
                existing = existingFrames(inFolder: folder, count: count, digits: digits, fileExtension: usedFormat.fileExtension)
                // Recorded complete with every frame still there: nothing is left to extract, so nothing to seek to either.
                if sidecar.complete, existingFrames(inFolder: folder, count: sidecar.frameCount, digits: digits,
                                                    fileExtension: usedFormat.fileExtension).count == sidecar.frameCount {
                    count = sidecar.frameCount
                    exact = true
                    existing = IndexSet(0..<count)
                }
                // Carrying on means starting ffmpeg part way into the video, which only the timestamp table can do: without it
                // the video's start would be written under later frame numbers.
                if !existing.isEmpty, !(exact && existing.count >= count) {
                    if let known = times, exact, known.count != count { times = nil }
                    if times == nil {
                        let expected = exact ? count : nil
                        times = try await offPoolCancellable { timesReader(videoPath, expected) }
                        tableWasRead = true
                        try Task.checkCancellation()
                    }
                    if let times {
                        if !exact {
                            count = times.count
                            exact = true
                            existing = existingFrames(inFolder: folder, count: count, digits: digits,
                                                      fileExtension: usedFormat.fileExtension)
                        }
                    } else {
                        // These frames are star's own (the sidecar says so); any other file in the folder stays.
                        Log.w("no timestamp table for \(videoPath): extracting \(folder) again from the first frame")
                        for index in existing {
                            let name = FrameNaming.fileName(forFrame: index, digits: digits, fileExtension: usedFormat.fileExtension)
                            try fileManager.removeItem(atPath: "\(folder)/\(name)")
                        }
                        existing = IndexSet()
                        digits = prepared.digits
                        accessKind = prepared.accessKind
                        count = prepared.frameCount
                        exact = prepared.countIsExact
                        times = prepared.times
                    }
                }
            } else {
                // The caller asked for other frames than the ones there: they are star's own (the sidecar says so), so make them again.
                Log.i("\(folder) holds frames extracted as \(sidecar.format.description); extracting again as \(format.description)")
                for index in 0..<sidecar.frameCount {
                    let name = FrameNaming.fileName(forFrame: index, digits: sidecar.digits, fileExtension: sidecar.format.fileExtension)
                    try? fileManager.removeItem(atPath: "\(folder)/\(name)")
                }
                try? fileManager.removeItem(atPath: FrameExtractionSidecar.path(inFolder: folder))
            }
        } else if fileManager.fileExists(atPath: folder), containsFrames(folder) {
            throw FrameSourceError("\(folder) already holds image files that were not extracted from this video")
        }

        guard count > 0 else { throw FrameSourceError("could not tell how many frames \(videoPath.pathLastComponent) has") }
        try? fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true)

        let source = VideoFrameSource(
          videoPath: videoPath,
          outputFolder: folder,
          format: usedFormat,
          frameCount: count,
          countIsExact: exact,
          accessKind: accessKind,
          times: times,
          settings: settings,
          digits: digits,
          existingFrames: existing,
          createdOutputFolder: createdOutputFolder,
          decodeFilter: prepared.probe.flatMap {
              $0.color.decodeFilter(sourcePixelFormat: $0.pixelFormat, lines: min($0.width, $0.height), format: usedFormat)
          },
          loadsTimes: wantsJumps(settings) && times == nil && !tableWasRead)
        Log.i("extracting \(count) frames of \(videoPath) (\(accessKind), \(exact ? "exact" : "estimated") count, " +
              "\(existing.count) already there) into \(folder)")
        source.start()
        return source
    }

    /// Reads the timestamp table; a seam so a test can make it unavailable.
    nonisolated(unsafe) static var timesReader: @Sendable (String, Int?) -> VideoFrameTimes? = {
        VideoFrameTimes.read(videoAt: $0, expectedFrames: $1)
    }

    private struct Prepared: Sendable {
        var frameCount: Int
        var countIsExact: Bool
        var accessKind: FrameAccessKind
        var times: VideoFrameTimes?
        /// Whether the table was asked for already (so that a video without one is not read twice).
        var tableWasRead: Bool
        var digits: Int
        var probe: VideoProbe?
    }

    private static func wantsJumps(_ settings: FrameExtractionSettings) -> Bool {
        settings.maxJumpWorkers > 0 || settings.maxLongGOPJumpWorkers > 0
    }

    private static func prepare(
      videoPath: String, format: FrameDecodeFormat,
      settings: FrameExtractionSettings, requireExactCount: Bool
    ) -> Prepared {
        let probe = VideoProbe.probe(videoAt: videoPath)

        var count = probe?.frameCount ?? 0
        var exact = probe?.frameCountIsExact ?? false
        var times: VideoFrameTimes?
        // A table of when each frame is shown, for a jump to seek by.  It is also the exact count: one entry per frame, which is the
        // only reason to wait for it here.
        let readsTable = !exact && (wantsJumps(settings) || requireExactCount)
        if readsTable {
            times = timesReader(videoPath, nil)
            if let times {
                count = times.count
                exact = true
            }
        }
        if count == 0 || (requireExactCount && !exact) {
            // A packet count (demuxes without decoding), then a decode of everything; the estimate stands if neither answers.
            if let counted = videoPacketCount(of: videoPath, ffprobePath: ToolPaths.ffprobe) {
                count = counted
                exact = true
            } else if count == 0 {
                count = videoFrameCount(of: videoPath, ffprobePath: ToolPaths.ffprobe)
            }
        }
        // No table is no jumps: a table that is wrong would write the wrong picture under a name, and even spacing is only
        // right for a constant-rate video, which the table's own mismatch with the count is the sign that this is not.
        // The probe has looked at the packets already.
        let kind: FrameAccessKind
        if let probe {
            kind = probe.seekable.map { $0 ? .seekable : .longGOP } ?? VideoAccess.guess(fromCodecName: probe.codecName)
        } else {
            kind = VideoAccess.accessKind(videoAt: videoPath, codecName: nil)
        }
        return Prepared(frameCount: count, countIsExact: exact, accessKind: kind, times: times, tableWasRead: readsTable,
                        digits: FrameNaming.digits(forFrameCount: count), probe: probe)
    }

    private static func containsFrames(_ folder: String) -> Bool {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return contents.contains { $0.hasPrefix("image_") && ($0.hasSuffix(".tiff") || $0.hasSuffix(".jpg")) }
    }

    /// The frames a folder already holds, by their final names (a file with its final name is complete: see the class comment).
    static func existingFrames(inFolder folder: String, count: Int, digits: Int, fileExtension: String) -> IndexSet {
        let contents = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        var found = IndexSet()
        for index in 0..<count
        where contents.contains(FrameNaming.fileName(forFrame: index, digits: digits, fileExtension: fileExtension)) {
            found.insert(index)
        }
        return found
    }
}

/// Opens the frames of a sequence from whatever its folder says it is.
public enum FrameSourceFactory {

    /// A folder with an `extraction.json` that is not `complete` is a video still (or no longer) being extracted: it gets a
    /// `VideoFrameSource` that carries on from the frames that are there.  Everything else is an image sequence, exactly as before.
    /// When the video is gone or has changed, what is there is opened as it is (and the caller can look at the sidecar to say so);
    /// frames are never deleted.
    public static func open(
      directory: String,
      supportedImageFileTypes: [String],
      settings: FrameExtractionSettings = .default
    ) async throws -> FrameSource {
        if let sidecar = FrameExtractionSidecar.read(inFolder: directory), !sidecar.complete {
            if sidecar.matchesVideo(), ToolPaths.isAvailable {
                return try await VideoFrameSource.make(videoPath: sidecar.videoPath, format: sidecar.format, settings: settings)
            }
            Log.w("\(directory) holds part of a video that is no longer there or has changed; opening the frames that are")
        }
        return try DirectoryFrameSource(dirname: directory, supportedImageFileTypes: supportedImageFileTypes)
    }

    /// Whether `directory` holds the frames of a video that was not fully extracted, and the video it was extracted from is not
    /// available to carry on from.
    public static func isIncompleteAndUnresumable(directory: String) -> Bool {
        guard let sidecar = FrameExtractionSidecar.read(inFolder: directory), !sidecar.complete else { return false }
        return !sidecar.matchesVideo()
    }
}
