import ArgumentParser
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import StarCore
import logging
import StarDecisionTrees
import StarCppBridge
#if canImport(Observation)
import Observation
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/


/*
 todo:

 - redo the initial blob detection, it can miss pretty bright lines of dots

 1. add a layer of processing in the blob detection, that pays attention
    to the difference between the processed frame and its subtraction image.
    starting at the brighest part of a blob, attempt to do blob detection
    for that spot on the processed frame (as compared to the blob, which
    came from the subtration frame).  If we are able to get a bigger blob
    with a lot of bright spots on it, then discard the blob.
    Allow fuck tons of more blobs originally so that we can get dim airplanes
    Should allow for better airplane detection with fewer false positives.
    
 - add three new classification criteria:
 
 1. use the mask created by an outlier group to look at the difference in
    brightness between the pixels in the mask and the pixels outside it
    (need to make some kind of bound for cheking outside the mask)
    return value is the ratio of the average of the brightness of each
 2. for each outlier group, look at the difference in brightness between
    the pixels that are in the group in the frame being processed,
    and within the aligned reference frame we would paint from.
    return value is the brightness of pixels
    within the frame being modified / within the reference frame
 3. within the outlier groups bounding box, return the average brightess
    of all pixels not in the outlier group.

 
 - loading outliers is still painfully slow
 - UI crashes sometimes and brings down the system

 - make render this frame have a keyboard shortcut
 - change how gui frame saver works, sometimes it misses changes
 - have saved frames also render
 
 - try this for GPU, metal sucks:
   https://github.com/philipturner/swift-opencl
 
 - try image blending
 - make it faster (can always be faster) 
 - make crash detection perl script better
 - add scripts to allow video to processed video in one command
   - decompress existing video w/ ffmpeg (and note exactly how it was compressed)
   - process image sequence with star
   - recompress processed image sequence w/ ffmpeg with same parameters as before
   - remove image sequence dir
 - use the number of groups that have fallen into the same line group to boost its painting
 - output dirs are created even when intput filename is not existant

 - using too much memory problems :(
   better, but still uses lots of ram
   
 - specific out of memory issue with initial processing queue overloading the single final processing thread
   use some tool like this to avoid forcing a reboot:
   https://stackoverflow.com/questions/71209362/how-to-check-system-memory-usage-with-swift

 - try some kind of processing of individual groups that classifies them as plane or not
   either a hough transform to detect that it's cloas to a line, or detecting holes in them?
   i.e. the percentage of neighbors found, or the percentage without empty neighbors

 - restrict final pass processing to more uncertain choices (40%-60% initial score)?

 - use distance between frames when calculating positive final pass too.
   i.e. they shouldn't overlap, but shouldn't be too far away either

 - expand final processing to identify nearby groups that should be painted
   for example one frame has a known line, and next frame has another group
   w/ similar theta/rho that is not painted, but is the same object

 - make the info logging better

 - airplanes have:
   - a real line
   - often close but not too far from aligning line in adjecent frames
   - often have lots of pixels
   - pixels more likely to be packed closely together
   - if close to 1-1 aspect ratio, low fill amount
   - if close to line aspect ratio, high fill amount

 - non airplanes have:
   - fewer pixels
   - no real line
   - many holes in the structure
   - unlikely to have matching aligned groups in adjecent frames
   - same approx fill amount regardless of aspect ratio

 - make outlier output text files be separated by airplane / not airplane

 - apply the same center theta outlier logic to outliers within the same frame

 - find some way to ignore groups of the horizon, it's a problem for moving timelapses,
   can cause the background to skip badly
   perhaps detecting contrast changes on the edge?
   i.e. notice when neighboring pixels of the group are brighter on one side than the other.
 
 - figure out how distribution works
   - a .dmg file with a command line installer?  any swift command line installer examples?
   
 - there is a logging bug where both console and file need to be set to debug, otherwise the logfile
    is not accurate (has some debug, but not all) (
    
 - look into async file io

 - notice when disk fills up, and pause processing until able to save

 - speed up inter-frame analysis

 - make distance in FinalProcessor more accurate and faster

 - weight hough transform by brightness?
   need to redo-training histograms, they fail when we do this :(
 - redo histogram output to include brightness level of each pixel in outlier groups
 
 - instead of just taking the first line from the hough transform blindly, try a more statistical approach
   to validate how likely this line is

 - handle case where disk fills up better, right now it just keeps running but not saving anything
 - add feature to ensure available disk space before running (with command line disable)

 - updatable 'frames complete' wrong when re-starting an incomplete previous run

 - updatable 'awaiting inter-frame processing' doesn't show items past max concurrent

 - add a keep the meteor feature?
   specify what frame, and the bounds the meteor is in,
   and how many frames to keep it for
   Then detect the outlier, keep it, and blend it back in for that many frames

 - put warnings above updatable log

 - have 'frames complete' updatable log include skipped already existing files
   (without this, restarting shows the wrong number of complete frames)

 - on successful completion, overwrite updatable progress log with ascii art of night sky?

 - 12/22/2022 videos have false positives on clouds because of both assumed size and streak detection
   enhance streak detection to make sure the group center line between frames is close to the outlier
   groups hough line
   
 */


/// The real entry point, ahead of `StarCli` itself.
///
/// `--language` has to be applied before `swift-argument-parser` gets the command line at all.
/// The parser builds its help by instantiating `StarCli`, which evaluates every
/// `localized(...)` in a `help:` argument as it goes — so a language read from the *parsed*
/// value would arrive one step too late and `star --language ja --help` would print English.
/// Scanning raw argv here costs nothing and gets the ordering right.
@main
enum StarMain {
    static func main() async {
        StarLocalization.applyEarlyLanguageSelection()
        await StarCli.main()
    }
}

struct StarCli: AsyncParsableCommand {

    @Option(name: [.customShort("l"), .customLong("console-log-level")], help: ArgumentHelp(localized("cli.help.terminal_log_level")))
    var terminalLogLevel: Log.Level?/* = .info*/

    @Option(name: [.customShort("c"), .customLong("clean-method")], help: ArgumentHelp(localized("cli.help.clean_method")))
    var cleanMethod: CleanMethod?

    @Flag(name: [.customLong("no-horizon")], help: ArgumentHelp(localized("cli.help.no_horizon")))
    var noHorizon: Bool = false

    @Flag(name: [.customLong("keep-temp-files")], help: ArgumentHelp(localized("cli.help.keep_temp_files")))
    var keepTempFiles: Bool = false

    @Flag(name: [.customLong("moving-camera")], help: ArgumentHelp(localized("cli.help.moving_camera")))
    var movingCamera: Bool = false

    @Option(name: [.customLong("keypoint-divisor")], help: ArgumentHelp(localized("cli.help.keypoint_divisor")))
    var keypointDivisor: Double?

    @Option(name: [.customLong("merge-streaming-threshold-mb")], help: ArgumentHelp(localized("cli.help.merge_streaming_threshold_mb")))
    var mergeStreamingThresholdMB: Int?

    @Option(name: [.customLong("max-keypoint-ops")], help: ArgumentHelp(localized("cli.help.max_keypoint_ops")))
    var maxKeypointOps: Int?

    @Option(name: [.customLong("horizon-reservation-floor-mb")], help: ArgumentHelp(localized("cli.help.horizon_reservation_floor_mb")))
    var horizonReservationFloorMB: Int?

    @Flag(name: [.customLong("log-op-memory")], help: ArgumentHelp(localized("cli.help.log_op_memory")))
    var logOpMemory: Bool = false
    
    @Option(name: [.short, .customLong("file-log-level")], help: ArgumentHelp(localized("cli.help.file_log_level")))
    var fileLogLevel: Log.Level?

    @Option(name: [.short, .customLong("output-path")], help: ArgumentHelp(localized("cli.help.output_path")))
    var outputPath: String?
    
    @Option(name: .shortAndLong, help: ArgumentHelp(localized("cli.help.num_concurrent_renders")))
    var numConcurrentRenders: UInt?

    @Option(name: .long, help: ArgumentHelp(localized("cli.help.use")))
    var use: ResourceProfile?

    @Option(name: .shortAndLong, help: ArgumentHelp(localized("cli.help.detection_type")))
    var detectionType: DetectionType?

    @Option(name: .shortAndLong, help: ArgumentHelp(localized("cli.help.ignore_lower_pixels")))
    var ignoreLowerPixels: Int?

    @Flag(name: [.customShort("w"), .customLong("write-outlier-group-files")],
          help: ArgumentHelp(localized("cli.help.should_write_outlier_group_files")))
    var shouldWriteOutlierGroupFiles = false

    @Option(name: [.customShort("L"), .customLong("last-frame")], help: ArgumentHelp(localized("cli.help.last_frame_index")))
    var lastFrameIndex: Int? = nil

    @Flag(name: [.customShort("W"), .customLong("write-outlier-classification-values")],
          help: ArgumentHelp(localized("cli.help.should_write_outlier_classification_values")))
    var shouldWriteOutlierClassificationValues = false

    @Flag(name: .shortAndLong, help: ArgumentHelp(localized("cli.help.version")))
    var version = false

    /// Declared so it appears in `--help` and so an unknown `--language` is still a parse
    /// error rather than being silently swallowed. The value is *not* read from here: it has
    /// already been applied by `StarMain` before the parser ran — see the comment there.
    @Option(name: [.customLong("language")], help: ArgumentHelp(localized("cli.help.language")))
    var language: String?

    @Flag(name: [.customLong("list-languages")], help: ArgumentHelp(localized("cli.help.list_languages")))
    var listLanguages = false

    @Flag(name: .shortAndLong,
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.skip_output_files")))
    var skipOutputFiles: Bool?

    // Flag text stays `--use-gpu` (not renamed to match `useGPUForMerge` below) so
    // existing scripts and saved shell history keep working; the Swift property is
    // renamed because that is what showed up as a misleadingly generic name in code
    // and in `Config`, not the flag itself, whose help text already says "alignment
    // warp and median-merge kernels."
    @Flag(name: [.customLong("use-gpu")],
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.use_gpu")))
    var useGPUForMerge: Bool?

    @Flag(name: [.customLong("use-gpu-for-sift")],
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.use_gpu_for_sift")))
    var useGPUForSift: Bool?

    @Flag(name: [.customLong("use-gpu-for-akaze")],
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.use_gpu_for_akaze")))
    var useGPUForAKAZE: Bool?

    @Option(name: [.customLong("frame-format")], help: ArgumentHelp(localized("cli.help.frame_format")))
    var frameFormat: FrameDecodeFormat?

    @Option(name: [.customLong("tiff-compression")], help: ArgumentHelp(localized("cli.help.tiff_compression")))
    var tiffCompression: FrameDecodeFormat.TIFFCompression?

    // Tri-state: unset means "on for a video that gives up any frame cheaply (ProRes and other intra-only formats), off for
    // H.264 and the like", the same rule the import dialogs default by.
    @Flag(name: [.customLong("extract-in-background")],
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.extract_in_background")))
    var extractInBackground: Bool?

    @Option(name: [.customLong("extraction-jump-workers")], help: ArgumentHelp(localized("cli.help.extraction_jump_workers")))
    var extractionJumpWorkers: Int?

    @Option(name: [.customLong("extraction-long-gop-jump-workers")],
            help: ArgumentHelp(localized("cli.help.extraction_long_gop_jump_workers")))
    var extractionLongGOPJumpWorkers: Int?

    @Flag(name: [.customLong("render-video")], help: ArgumentHelp(localized("cli.help.render_video")))
    var renderVideo: Bool = false

    @Option(name: [.customLong("video-path")], help: ArgumentHelp(localized("cli.help.video_path")))
    var videoPath: String?

    @Flag(name: [.customLong("cloud-aware-merge")],
          inversion: .prefixedNo,
          help: ArgumentHelp(localized("cli.help.cloud_aware_merge")))
    var cloudAwareMerge: Bool?

    @Option(name: [.customLong("download-to")], help: ArgumentHelp(localized("cli.help.download_to")))
    var downloadTo: String?

    // Only for tests serving a fixture on loopback.
    @Flag(name: [.customLong("download-allow-loopback-http")], help: .hidden)
    var downloadAllowLoopbackHTTP = false

    @Argument(help: ArgumentHelp(localized("cli.help.image_sequence_dirname")))
    var imageSequenceDirname: String?

    @Argument(help: ArgumentHelp(localized("cli.help.final_output_dirname")))
    var finalOutputDirname: String? = nil

    /// The flags above in the single form both input paths apply — see `ConfigOverrides`
    /// for why a `@Flag` becomes `true` or nil here, and never `false`.
    var configOverrides: ConfigOverrides {
        ConfigOverrides(
          cleanMethod: cleanMethod,
          detectionType: detectionType,
          finalOutputDir: finalOutputDirname,
          writeOutlierGroupFiles: shouldWriteOutlierGroupFiles ? true : nil,
          writeOutlierClassificationValues: shouldWriteOutlierClassificationValues ? true : nil,
          // -s is the tri-state one: nil when neither it nor its --no- form was typed
          writeOutputFiles: skipOutputFiles.map { !$0 },
          // --use-gpu / --no-use-gpu: also tri-state, so a saved false survives a resume
          // that does not repeat the flag, same reasoning as writeOutputFiles above.
          useGPUForMerge: useGPUForMerge,
          useGPUForSift: useGPUForSift,
          useGPUForAKAZE: useGPUForAKAZE,
          // --cloud-aware-merge / --no-cloud-aware-merge: tri-state, same reasoning.
          cloudAwareMerge: cloudAwareMerge,
          horizonDetectionEnabled: noHorizon ? false : nil,
          tripodHeadWasMoving: movingCamera ? true : nil,
          alignmentKeypointDetectionDivisor: keypointDivisor,
          mergeStreamingThresholdMB: mergeStreamingThresholdMB,
          maxConcurrentKeypointOps: maxKeypointOps,
          horizonReservationFloorMB: horizonReservationFloorMB,
          numberOfFramesToProcessConcurrently: numConcurrentRenders.map { Int($0) },
          resourceProfile: use,
          ignoreLowerPixels: ignoreLowerPixels
        )
    }

    /// `/…` everywhere; on Windows also a drive path (`C:/…`, `C:\\…`), which is what Foundation hands back for an absolute path
    /// there and would otherwise get the current directory prepended.
    static func isAbsolutePath(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        #if os(Windows)
        let chars = Array(path)
        if chars.count >= 3, chars[0].isLetter, chars[1] == ":", chars[2] == "/" || chars[2] == "\\" { return true }
        #endif
        return false
    }

    /// An absolute, standardized spelling of `path`: `~` expanded, the cwd prefixed when relative, `.`/`..` and a trailing
    /// `/` removed.  Symlinks are not resolved, so the user's own spelling of a volume path is what gets stored.  An absolute
    /// path never reads as an ffmpeg option (`-x`) or protocol (`a:b`).
    static func absolutePath(_ path: String, relativeTo cwd: String = FileManager.default.currentDirectoryPath) -> String {
        var p = (path as NSString).expandingTildeInPath
        if !isAbsolutePath(p) { p = cwd + "/" + p }
        #if os(Windows)
        return p
        #else
        return URL(fileURLWithPath: p).standardizedFileURL.path
        #endif
    }

    /// Makes every path argument absolute.
    mutating func resolvePaths(relativeTo cwd: String = FileManager.default.currentDirectoryPath) {
        if let input = imageSequenceDirname, !VideoDownloadPolicy.looksLikeURL(input) {
            imageSequenceDirname = Self.absolutePath(input, relativeTo: cwd)
        }
        downloadTo = downloadTo.map { Self.absolutePath($0, relativeTo: cwd) }
        finalOutputDirname = finalOutputDirname.map { Self.absolutePath($0, relativeTo: cwd) }
        outputPath = outputPath.map { Self.absolutePath($0, relativeTo: cwd) }
        videoPath = videoPath.map { Self.absolutePath($0, relativeTo: cwd) }
    }

    func validate() throws {
        let isURL = imageSequenceDirname.map(VideoDownloadPolicy.looksLikeURL) ?? false
        if isURL, let input = imageSequenceDirname {
            if case .failure(let refusal) = VideoDownloadPolicy.check(input, allowLoopbackHTTP: downloadAllowLoopbackHTTP) {
                throw ValidationError(refusal.localizedDescription)
            }
        } else if downloadTo != nil {
            throw ValidationError(localized("cli.errors.download_to_needs_url"))
        }
        let inputIsVideo = isURL || (imageSequenceDirname.map { isVideoFile(path: $0) } ?? false)
        if let input = imageSequenceDirname, let output = finalOutputDirname,
           !input.hasSuffix("config.json"), !inputIsVideo,
           isSameFileSystemItem(output, input)
        {
            throw ValidationError(localized("error.output_folder_is_input", output))
        }
        // A saved config keeps its own output paths (see `ConfigOverrides`), so `-o` would do nothing.
        if outputPath != nil, imageSequenceDirname?.hasSuffix("config.json") == true {
            throw ValidationError(localized("cli.errors.output_path_with_config_file"))
        }
        if videoPath != nil, !renderVideo {
            throw ValidationError(localized("cli.errors.video_path_needs_render_video"))
        }
        if renderVideo, let target = videoPath, let input = imageSequenceDirname, !isURL, inputIsVideo,
           isSameFileSystemItem(target, input)
        {
            throw ValidationError(localized("error.render_target_is_input", target))
        }
        if imageSequenceDirname != nil, frameFormat != nil, !inputIsVideo {
            throw ValidationError(localized("cli.errors.frame_format_needs_video"))
        }
        if imageSequenceDirname != nil, !inputIsVideo,
           tiffCompression != nil || extractInBackground != nil
             || extractionJumpWorkers != nil || extractionLongGOPJumpWorkers != nil
        {
            throw ValidationError(localized("cli.errors.extraction_option_needs_video"))
        }
        if let extractionJumpWorkers, extractionJumpWorkers < 0 {
            throw ValidationError(localized("cli.errors.value_must_not_be_negative",
                                            "--extraction-jump-workers", extractionJumpWorkers))
        }
        if let extractionLongGOPJumpWorkers, extractionLongGOPJumpWorkers < 0 {
            throw ValidationError(localized("cli.errors.value_must_not_be_negative",
                                            "--extraction-long-gop-jump-workers", extractionLongGOPJumpWorkers))
        }
        // A negative last frame selects nothing at all.  FrameGraphBuilder reports that
        // and exits cleanly, but by then it has loaded the whole sequence, so say it
        // here as the usage error it is.
        if let lastFrameIndex, lastFrameIndex < 0 {
            throw ValidationError(localized("cli.errors.last_frame_negative", lastFrameIndex))
        }
        // Config clamps a divisor below 1 to full resolution rather than honouring it,
        // and the C++ would silently do the same, so a typo like 0.5 would run at full
        // size and look like the flag did nothing.  Say so instead.
        if let keypointDivisor, keypointDivisor < 1 {
            throw ValidationError(localized("cli.errors.keypoint_divisor_below_one", keypointDivisor))
        }
    }

    mutating func run() async throws {
        resolvePaths()

        // However this ends (a finished run, one cut short by --last-frame, a failure), no ffmpeg outlives it: a video still
        // being extracted in the background would otherwise go on decoding to disk with nobody to collect the frames.
        defer { FFmpegProcesses.terminateAllNow() }

        // The sequence is ours until the run is over; the system lets go of it if the process dies first.
        var claims: [SequenceClaim] = []
        defer { claims.forEach { $0.release() } }

        var configManager: ConfigManager = await ConfigManager()

        // process global rather than a config field, so it is set the same way on
        // both input paths, before either of them runs
        logOperationMemory = logOpMemory

        var callbacks = Callbacks()

        // Before anything else that could crash. A fatal signal during argument handling or
        // sequence resolution is exactly as worth reporting as one during processing, and
        // arming this early costs nothing. The log path is not known yet — it is handed over
        // below, once the file log handler exists.
        StarCrashHandler.install()

        // Ctrl-C, `kill`, or a closed terminal now stop the run in an orderly way: cancel
        // outstanding work, print how to resume, clear the run marker, and drain the log queue
        // — rather than dying instantly, losing whatever the gremlin had queued, and leaving a
        // marker behind for the next launch to report as a crash.
        StarShutdown.install(clientName: "star")

        // `star ... | head` must not kill the run where it stands, with its marker and ffmpeg left behind; nor may it run on
        // for hours with nobody reading it.  So SIGPIPE is ignored and a closed stdout stops the run in the same orderly way.
        ignoreSIGPIPE()
        let outputWatch = watchForClosedOutput { StarShutdown.stopForClosedOutput() }
        defer { outputWatch?.cancel() }

        // gui has to do this too
        // No log handler exists yet, so its own log line is lost; it is logged again below.
        let classifierChoice = await registerOutlierClassifiers(
          legacyAll: { OutlierGroupForestClassifier_2436760d() },
          legacyIsolated: { OutlierGroupForestClassifier_f9f52500() })

        if listLanguages {
            print(StarLocalization.shared.languageListing())
            return
        }

        if version {
            print(localized("cli.version", Config.latestVersion))
            return
        }
        
        if var inputImageSequenceDirname = imageSequenceDirname {

            // XXX there is a bug w/ saved configs where the 'imageSequencePath' is '.'
            // and the 'imageSequenceDirname' starts with '/', won't start up properly
            
            var inputImageSequencePath: String = ""
            var inputImageSequenceName: String = ""

            if VideoDownloadPolicy.looksLikeURL(inputImageSequenceDirname) {
                guard ToolPaths.isAvailable else {
                    throw RunFailure(localized("cli.errors.ffmpeg_not_found", ToolPaths.directoryOverrideVariable))
                }
                let directory = downloadTo ?? FileManager.default.currentDirectoryPath
                writeToStderr(localized("cli.downloading_video", inputImageSequenceDirname, directory).appending("\n"))
                let tracker = DecileTracker()
                do {
                    inputImageSequenceDirname = try await VideoDownload.download(
                      from: inputImageSequenceDirname, toDirectory: directory,
                      allowLoopbackHTTP: downloadAllowLoopbackHTTP
                    ) { received, total in
                        let message: String
                        if let total, total > 0 {
                            guard tracker.advance(to: Int(Double(received) / Double(total) * 10)) else { return }
                            message = localized("cli.downloading_video_progress", UInt64(received).humanReadableBytes,
                                                UInt64(total).humanReadableBytes)
                        } else {
                            let step = Int(received / 100_000_000)
                            guard step > 0, tracker.advance(to: step) else { return }
                            message = localized("cli.downloaded_video", UInt64(received).humanReadableBytes)
                        }
                        writeToStderr(message.appending("\n"))
                    }
                } catch {
                    throw RunFailure(error.localizedDescription)
                }
                writeToStderr(localized("cli.downloaded_video", inputImageSequenceDirname).appending("\n"))
            }

            // A video is decoded to one image per frame next to itself (the same place and names the gui and
            // desktop use), and that directory is then processed like any other sequence.
            var decodedVideoInfo: VideoInfo?
            // A video whose frames are still being extracted when processing begins (see `startVideoExtraction`).
            var extractingSource: VideoFrameSource?
            let extractionStarted = Date()
            let extractionFinishedAt = LockedDate()
            if !inputImageSequenceDirname.hasSuffix("config.json"), isVideoFile(path: inputImageSequenceDirname) {
                guard ToolPaths.isAvailable else {
                    throw RunFailure(localized("cli.errors.ffmpeg_not_found", ToolPaths.directoryOverrideVariable))
                }
                // A damaged video is reported while it is decoded, before the warning handler below is installed (which
                // replaces this one).  Straight to fd 2, as that one does.
                await StarWarnings.shared.set { warning in
                    writeToStderr("⚠️  \(warning.oneLineDescription)\n")
                }
                var format = frameFormat ?? .tiff16
                if let tiffCompression { format.tiffCompression = tiffCompression }
                let probe = VideoProbe.probe(videoAt: inputImageSequenceDirname)
                let inBackground = extractInBackground ?? (probe?.extractInBackgroundByDefault ?? false)
                let lastReported = DecileTracker()
                // before the first frame is written
                claims.append(try claimSequence(folder: SequenceOwnership.workingFolder(
                               forVideoAt: inputImageSequenceDirname, outputPath: outputPath)))
                // Before a frame is written. A warning, not a refusal, like the run's own check.
                if let warning = videoExtractionDiskWarning(
                     probe: probe,
                     format: format,
                     videoPath: inputImageSequenceDirname)
                {
                    writeToStderr(warning + "\n")
                }
                if inBackground {
                    let settings = FrameExtractionSettings(
                      maxJumpWorkers: extractionJumpWorkers ?? FrameExtractionSettings.defaultMaxJumpWorkers,
                      maxLongGOPJumpWorkers: extractionLongGOPJumpWorkers ?? FrameExtractionSettings.defaultMaxLongGOPJumpWorkers)
                    let (source, info) = try await startVideoExtraction(
                      named: inputImageSequenceDirname, format: format, settings: settings)
                    extractingSource = source
                    inputImageSequenceDirname = source.outputFolder
                    decodedVideoInfo = info
                    // The deciles go on while the run is under way; when the last frame is out, the time is kept for the line at the end.
                    Task {
                        for await event in source.events() {
                            switch event {
                            case .snapshot(_, _, let state), .progress(let state):
                                if state.total > 0, lastReported.advance(to: state.extracted * 10 / state.total) {
                                    writeToStderr(localized("cli.decoding_video_progress", state.extracted, state.total).appending("\n"))
                                }
                            case .finished: extractionFinishedAt.set(Date())
                            default: break
                            }
                        }
                    }
                } else {
                    let (dir, info) = try await decodeVideo(
                      named: inputImageSequenceDirname,
                      format: format
                    ) { current, total, _ in
                        guard total > 0, lastReported.advance(to: current * 10 / total) else { return }
                        writeToStderr(localized("cli.decoding_video_progress", current, total).appending("\n"))
                    }
                    inputImageSequenceDirname = dir
                    decodedVideoInfo = info
                }
            }

            if inputImageSequenceDirname.hasSuffix("config.json") {
                // here we are reading a previously saved config
                // A config that cannot be loaded ends the run here, with the file and the
                // reason: carrying on with the empty ConfigManager made at the top of run()
                // fails later with a message about a folder the user never named.
                configManager = try await loadSavedConfig(at: inputImageSequenceDirname)
                var config = await configManager.config()
                // the saved config supplies the defaults, the command line overrides
                // them — the same overrides the image sequence path below applies
                configOverrides.apply(to: &config)
                // Refuse a render target that is the source video now, not after the processing.
                if renderVideo, let target = videoPath,
                   let refusal = VideoExport.targetRefusal(target: target, sourceVideoPath: config.sourceVideoPath, inputs: [])
                {
                    throw RunFailure(refusal)
                }
                claims.append(try claimSequence(folder: config.tempOutputPath))
                // update() saves, as it always has here, so an override is written
                // back into the config file and a later resume without the flag
                // keeps it
                await configManager.update(config)
                // update()'s write is async and coalesced, and the cli can
                // reach its exit before one lands, so make this one wait.
                try await configManager.flush()
                // overwrite global constants constant
                // not really thread safe,
                // but we only do it here before starting any other threads.
                await constants.set(detectionType: config.detectionType)

                // The banner, the log name and the run marker name the sequence, not the config file.
                (inputImageSequenceName, inputImageSequencePath) = savedSequence(config)
                Log.nameSuffix = inputImageSequenceName

            } else {
                // here we are processing a new image sequence 
                while inputImageSequenceDirname.hasSuffix("/") {
                    // remove any trailing '/' chars,
                    // otherwise our created output dir(s) will end up inside this dir,
                    // not alongside it
                    _ = inputImageSequenceDirname.removeLast()
                }
                
                var filenamePaths = inputImageSequenceDirname.components(separatedBy: "/")
                if let lastElement = filenamePaths.last {
                    filenamePaths.removeLast()
                    inputImageSequencePath = filenamePaths.joined(separator: "/")
                    if inputImageSequencePath.count == 0 { inputImageSequencePath = "/" }
                    inputImageSequenceName = lastElement
                } else {
                    inputImageSequencePath = "/"
                    inputImageSequenceName = inputImageSequenceDirname
                }

                var _outputPath = ""
                if let outputPath = outputPath {
                    _outputPath = outputPath
                } else {
                    _outputPath = inputImageSequencePath
                }

                let (config, reopened) = configForSequence(
                  outputPath: _outputPath,
                  imageSequenceName: inputImageSequenceName,
                  imageSequencePath: inputImageSequencePath,
                  configOverrides: configOverrides,
                  videoInfo: decodedVideoInfo)
                if let reopened {
                    writeToStderr(localized("cli.using_saved_config", reopened) + "\n")
                    // Refuse a render target that is the source video now, not after the processing.
                    if renderVideo, let target = videoPath,
                       let refusal = VideoExport.targetRefusal(target: target, sourceVideoPath: config.sourceVideoPath, inputs: [])
                    {
                        throw RunFailure(refusal)
                    }
                }

                claims.append(try claimSequence(folder: config.tempOutputPath))

                // ConfigManager holds a copy of this struct, so all mutations
                // to config must happen before it is constructed here
                let configFilename = "config.json"
                
                configManager = await ConfigManager(
                  configFilename: configFilename,
                  config: config
                )
                
                await constants.set(detectionType: config.detectionType)

                Log.nameSuffix = inputImageSequenceName
            }

            Log.name = "star-log"

            // Read and print any previous run's crash report *before* the block below,
            // because without --terminal-log-level that block installs `UpdatableLog`, which
            // owns the terminal and redraws with cursor-relative escapes.  A multi-line
            // report printed after that gets scribbled over.  The `Log.w` counterpart is
            // deferred to just after the handlers exist, so the report also lands in this
            // run's log file — reporting it in one place would mean losing either the
            // terminal copy or the logged one.
            let abandonedRuns = await RunMarkerStore.shared.abandonedRuns()
            printReports(for: abandonedRuns)

            if let terminalLogLevel = terminalLogLevel {
                // use console logging
                Log.add(handler: ConsoleLogHandler(at: terminalLogLevel),
                        for: .console)
            } else {
                // enable updatable logging when not doing console logging
                // Redrawing in place needs a terminal; a pipe or a file gets plain lines.
                callbacks.updatable = stdoutIsTerminal()
                  ? UpdatableLog()
                  : UpdatableLog(redrawInterval: UpdatableLog.plainRedrawInterval, plain: true)

                if let updatable = callbacks.updatable {
                    Log.add(
                      handler: UpdatableLogHandler(updatable),
                      for: .console
                    )
                    let name = inputImageSequenceName
                    let path = inputImageSequencePath
                    let message = localized("cli.processing_images", Config.latestVersion, "\(path)/\(name)")
                    await updatable.log(name: "star", message: message, value: -1)
                }
            }

            // Kept so the run marker can name it: when a run is killed, the single most
            // useful thing a crash report can tell the user is where its log went.
            var fileLogPath: String?
            if let fileLogLevel = fileLogLevel {
                Log.i("enabling file logging")
                do {
                    let fileLogHandler = try FileLogHandler(at: fileLogLevel)
                    fileLogPath = fileLogHandler.full_log_path
                    Log.add(handler: fileLogHandler, for: .file)
                    // So a fatal signal appends a line saying so to this very file. Without
                    // it, a log a user sends in just stops mid-sentence — which is precisely
                    // the report that started all of this.
                    StarCrashHandler.setLogPath(fileLogPath)
                } catch {
                    Log.e("\(error)")
                }
            }

            setupKHTLogging()
            Log.i(classifierChoice.logLine)

            // Put machine-level warnings — memory pressure, a footprint past budget —
            // where the user can see them.  Until this existed the OS's memory-pressure
            // notification only throttled the admission gate, so a run walked into an
            // out-of-memory kill behind a normal-looking progress display.
            //
            // Note this must happen before Processor is constructed: Processor copies
            // `callbacks` at init and hands that copy to every frame, so anything assigned
            // to `callbacks` afterwards never reaches them.
            let warningLog = callbacks.updatable
            callbacks.warningCallback = { warning in
                if let warningLog {
                    Task {
                        await warningLog.log(
                          name: "warning-\(warning.kind.rawValue)",
                          message: "⚠️  \(warning.oneLineDescription)",
                          // Above the "star is processing..." header at -1, because a
                          // warning the user scrolls past is a warning wasted.
                          value: -2
                        )
                    }
                } else {
                    // Straight to fd 2, not `print`. stdout is block-buffered when it is not a
                    // terminal, and these warnings are precisely the ones issued shortly
                    // before the process may be killed — by the OOM killer, or by a second
                    // interrupt taking the `_exit` path, neither of which flushes stdio. A
                    // warning that only exists in a buffer is not a warning. Observed: a
                    // low-disk warning vanished entirely from a redirected run that was later
                    // signalled.
                    writeToStderr("⚠️  \(warning.oneLineDescription)\n")
                }
            }
            await callbacks.installWarningHandler()

            // Count frames reaching their terminal state, so a crash report can say how far
            // the run got.  Assigned here rather than in the `updatable` branch below for
            // the copy-semantics reason above.
            callbacks.frameStateChangeCallback = { frame, state in
                Task {
                    await RunMarkerStore.shared.note(
                      phase: "\(state)",
                      frameCompleted: state == .complete ? frame.frameIndex : nil
                    )
                }
            }

            // The logged half of the report above, now that there are handlers to receive it.
            for marker in abandonedRuns {
                Log.w("previous run did not finish: \(marker.summary)")
            }
            await RunMarkerStore.shared.clearAbandoned()

            await RunMarkerStore.shared.begin(
              client: "star",
              sequenceName: inputImageSequenceName,
              sequencePath: inputImageSequencePath,
              logPath: fileLogPath
            )

            // (Signal handling used to be attempted here with signal(SIGKILL), which could
            // never fire — SIGKILL is uncatchable, so signal() just returns SIG_ERR. What it
            // was reaching for is now real, and installed near the top of run(): fatal signals
            // via StarCrashHandler, interruptions via StarShutdown. An out-of-memory SIGKILL
            // is still uncatchable, and is covered after the fact by RunMarker.)

            Log.i("looking for files to processes in \(inputImageSequenceDirname)")

            // How the run ended, decided here and acted on after the cleanup below, so that a
            // failure still gets its marker cleared and its logs drained before the process
            // exits non-zero.
            var thrownFailure: Error?
            var frameErrors: [String] = []
            // The last line of a successful run, printed once everything else is out.
            var successMessage: String?
            // Printed just above it, for a run `--last-frame` cut short.
            var keptFilesNote: String?

            do {
                
                let processor = try await Processor(
                  with: configManager,
                  callbacks: callbacks,
                  frameSource: extractingSource
                )

                // Processor.init is what calls Config.set(imageInfo:), so this is the first
                // point at which the run's shape is known.  Also the resume path, so a
                // crash report can print a command the user can run.
                await RunMarkerStore.shared.update(
                  frameCount: await processor.frameCount,
                  resumeConfigPath: await configManager.config().jsonPath(
                    named: await configManager.jsonFilename()
                  ),
                  imageWidth: await configManager.config().imageWidth,
                  imageHeight: await configManager.config().imageHeight,
                  imageBytesPerPixel: await configManager.config().imageBytesPerPixel,
                  gpuMergeEnabled: runMarkerGPUMergeEnabled(await configManager.config())
                )

                if let _ = callbacks.updatable {
                    // setup sequence monitor
                    let updatableProgressMonitor =
                      UpdatableProgressMonitor(
                        frameCount: await processor.frameCount,
                        numConcurrentRenders: 30, // XXX use num cpus?
                        config: await configManager.config(),
                        callbacks: callbacks
                      )

                    Task {
                        for await operations in streamFrameChanges() {
                            await updatableProgressMonitor.operationsChange(operations)
                        }
                    }
                }
                
                // --last-frame is an argument to this one call rather than a Config
                // field, which is both why it reaches whichever input path ran above —
                // there is only one call — and why it does not persist into the saved
                // config.json the way an override would.
                frameErrors = try await processor.process(endIndex: lastFrameIndex)

                // An interruption cancels the work, so process() comes back early: nothing below is for a stopped run.
                await leaveTheExitToShutdown()

                Log.i("done")

                // Said so the gain from extracting in the background can be measured from the cli alone: how long the video took
                // to come out, and how long the run went on after its last frame did.
                if extractingSource != nil {
                    let finished = extractionFinishedAt.get() ?? Date()
                    let line = localized("cli.waited_for_frames",
                                         Self.durationText(finished.timeIntervalSince(extractionStarted)),
                                         Self.durationText(max(0, Date().timeIntervalSince(finished))))
                    writeToStderr(line + "\n")
                    Log.i(line)
                }

                let config = await configManager.config()

                // Not rendered for a run with any failed frame: the video would silently skip them.
                var rendered: RunCleanup.Rendered?
                if renderVideo, frameErrors.isEmpty {
                    do {
                        let filenames = await processor.imageSequence.filenames
                        let written = try await renderOutputVideo(
                          config: config,
                          sourceFilenames: filenames,
                          videoPath: videoPath)
                        rendered = RunCleanup.Rendered(videoPath: written.path, sourceFilenames: filenames,
                                                       missingFrames: written.missingFrames)
                        Log.i("rendered video \(written.path)")
                        print(localized("cli.rendered_video", written.path))
                        if written.missingFrames > 0 {
                            let line = localized("ui.render_video_frames_left_out", written.missingFrames, written.totalFrames)
                            writeToStderr(line + "\n")
                        }
                    } catch {
                        Log.e("\(error)")
                        thrownFailure = error
                    }
                }

                // The video's sound may still be coming out: without `--render-video` nothing else has waited for it, and
                // exiting would lose it.
                if let extractingSource { try await AudioSidecar.waitForPending(in: extractingSource.outputFolder) }
                await leaveTheExitToShutdown()

                let coveredLastFrame = runCoversLastFrame(lastFrameIndex: lastFrameIndex,
                                                          frameCount: await processor.frameCount)
                let removedFrames = await cleanUpAfterRun(
                  config: config,
                  configPath: config.jsonPath(named: await configManager.jsonFilename()),
                  keepTempFiles: self.keepTempFiles,
                  frameErrors: frameErrors,
                  rendered: rendered,
                  coveredLastFrame: coveredLastFrame,
                  frameSource: processor.imageSequence.source)

                if frameErrors.isEmpty, thrownFailure == nil {
                    successMessage = runSuccessMessage(outputFolder: config.outputSequenceDirname,
                                                       removedFrames: removedFrames,
                                                       videoPath: rendered?.videoPath)
                    if !coveredLastFrame, !keepTempFiles {
                        keptFilesNote = localized("cli.working_files_kept_partial_run")
                    }
                }

            } catch {
                await leaveTheExitToShutdown()
                Log.e("\(error)")
                thrownFailure = error
            }

            // A run that failed keeps the video's sound too, for the resume.
            if let extractingSource { try? await AudioSidecar.waitForPending(in: extractingSource.outputFolder) }
            await leaveTheExitToShutdown()

            // Reached whether the run succeeded or threw: a failure that got as far as being
            // caught and logged is not a crash, and leaving the marker behind would have the
            // next launch report it as one.
            await RunMarkerStore.shared.finish()

            // Say it on stderr, not only through Log. Without a --console-log-level there is
            // no console handler at all, so a run whose only record of failure was a Log.e
            // could finish with the progress display still showing and nothing to say it had
            // gone wrong.
            if let thrownFailure {
                writeToStderr("\n" + localized("cli.run_failed", thrownFailure) + "\n")
            } else if !frameErrors.isEmpty {
                let config = await configManager.config()
                let resumePath = config.jsonPath(named: await configManager.jsonFilename())
                writeToStderr(frameErrorSummary(frameErrors, resumePath: resumePath))
            }

            // Before the logs are drained, so that what stopping it logs is kept.
            FFmpegProcesses.terminateAllNow()

            await TaskWaiter.shared.finish()
            // Awaited and drawn here: left to a task of its own it was usually lost to the exit.
            if let successMessage, let updatable = callbacks.updatable {
                if let keptFilesNote {
                    await updatable.log(name: "kept", message: keptFilesNote, value: .greatestFiniteMagnitude / 2)
                }
                await updatable.finish(name: "star", message: successMessage)
            } else {
                // a failed run: rows still waiting for their turn to be drawn would be lost to the exit
                await callbacks.updatable?.flush()
            }
            await logging.gremlin.finishLogging() // XXX broken on swift6 :(
            // with console logging there is no updatable log, and the queued lines are now out
            if let successMessage, callbacks.updatable == nil {
                if let keptFilesNote { print(keptFilesNote) }
                print(successMessage)
            }

            // Exit non-zero so anything scripting star can tell the difference. `ExitCode`
            // rather than rethrowing the original error: ArgumentParser prints what it is
            // given, and this one has already been reported above and in the log — throwing
            // it again would say the same thing twice in two different formats.
            if thrownFailure != nil || !frameErrors.isEmpty {
                throw ExitCode.failure
            }
            return

        } else {
            throw ValidationError(localized("cli.errors.no_input"))
        }
    }
}

/// The config a run on a folder (or a decoded video) starts from: the one already saved for it, as the gui and the daemon
/// do, else the defaults; the command line flags go on top either way.  `reopenedFrom` names the saved file when one was used.
func configForSequence(
  outputPath: String,
  imageSequenceName: String,
  imageSequencePath: String,
  configOverrides: ConfigOverrides,
  videoInfo: VideoInfo?
) -> (config: Config, reopenedFrom: String?) {
    // only what the sequence itself determines goes in here; every flag arrives through `configOverrides`, so that the
    // config file path in run() applies the identical set
    var config = Config(
      outputPath: outputPath,
      imageSequenceName: imageSequenceName,
      imageSequencePath: imageSequencePath,
      writeOutlierGroupFiles: false,
      writeFramePreviewFiles: false,
      writeFrameProcessedPreviewFiles: false,
      writeFrameThumbnailFiles: false
    )
    let jsonPath = config.jsonPath(named: "config.json")
    var reopenedFrom: String?
    var savedVideo: String?
    if let saved = Config.loadExisting(atJsonPath: jsonPath) {
        config = Config.reopened(saved: saved, location: config)
        reopenedFrom = jsonPath
        savedVideo = saved.sourceVideoPath
    }
    configOverrides.apply(to: &config)
    if let videoInfo {
        if let savedVideo, let source = videoInfo.sourcePath, isSameFileSystemItem(savedVideo, source) {
            // the same video again: the saved render settings may have been chosen, only its sound is a fact of the file
            config.set(audioFrom: videoInfo)
        } else {
            config.set(videoInfo: videoInfo)
        }
    }
    return (config, reopenedFrom)
}

/// Whether standard output is a terminal, rather than a pipe or a file.
func stdoutIsTerminal() -> Bool {
    #if os(Windows)
    return _isatty(1) != 0
    #else
    return isatty(STDOUT_FILENO) != 0
    #endif
}

/// The warning for a video whose frames will not fit beside it, or nil when they will, or when that cannot be told.
/// Frames already extracted count towards what is needed.
func videoExtractionDiskWarning(
  probe: VideoProbe?,
  format: FrameDecodeFormat,
  videoPath: String,
  availableBytes: (String) -> UInt64? = { DiskSpaceCheck.availableBytes(forPath: $0) }
) -> String? {
    let folder = VideoFrameSource.outputFolder(forVideoAt: videoPath)
    guard let total = probe?.estimatedBytes(for: format), total > 0,
          let available = availableBytes(folder)
    else { return nil }
    let extracted = DiskSpaceCheck.sequenceInputBytes(inDirectory: folder)
    let needed = UInt64(total) > extracted ? UInt64(total) - extracted : 0
    guard needed > available else { return nil }
    return "⚠️  " + localized("warning.low_disk_space.message",
                             needed.humanReadableBytes, available.humanReadableBytes)
      + " " + localized("warning.low_disk_space.suggestion", (needed - available).humanReadableBytes)
}

/// The last line of a successful run.  It names where the output is: the frames' folder, or the rendered video when the
/// frames were deleted after it.
func runSuccessMessage(outputFolder: String, removedFrames: Bool, videoPath: String?) -> String {
    if !removedFrames { return localized("cli.success_output_folder", outputFolder) }
    if let videoPath { return localized("cli.success_output_video", videoPath) }
    return localized("cli.success")
}

/// Once a shutdown is under way it owns the exit: `run()` returning first would end the process before the marker is cleared
/// and the logs are drained, and with the wrong status.  Never returns then; the shutdown ends in `exit`, watchdog included.
func leaveTheExitToShutdown() async {
    while StarShutdown.isShuttingDown {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
}

/// Ignored as stard does: a write to a closed pipe then fails, rather than killing the process where it stands.
func ignoreSIGPIPE() {
    #if !os(Windows)
    signal(SIGPIPE, SIG_IGN)
    #endif
}

/// Calls `onClose`, once, when `descriptor` is a pipe that has lost its reader (`| head` has had its lines).  With SIGPIPE
/// ignored nothing else says so.  Looked for rather than waited for from a write, so that it is noticed even when star has
/// nothing to print.  nil for anything but a pipe: a closed terminal sends SIGHUP.
func watchForClosedOutput(_ descriptor: Int32 = 1,
                          onClose: @escaping @Sendable () -> Void) -> DispatchSourceTimer?
{
    #if os(Windows)
    return nil
    #else
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return nil }

    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
    // Held strongly: off macOS the protocol is not class-bound, so it cannot be captured weakly.  cancel() releases the
    // handler, which breaks the cycle; the caller always cancels.
    #if canImport(Darwin)
    let watched = timer
    #else
    nonisolated(unsafe) let watched = timer // not Sendable off macOS
    #endif
    timer.setEventHandler {
        var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        // macOS says a reader is gone with POLLHUP, Linux with POLLERR
        guard poll(&poller, 1, 0) > 0, poller.revents & Int16(POLLHUP | POLLERR) != 0 else { return }
        watched.cancel()
        onClose()
    }
    timer.resume()
    return timer
    #endif
}

/// What a run that finished with per-frame errors tells the user.
///
/// Written to stderr rather than through `Log`: without `--console-log-level` there is no
/// console handler at all, so a run whose only record of failure was a `Log.e` would end with
/// the progress display still on screen and nothing to say anything had gone wrong.
///
/// Truncated, because a sequence where every frame failed would otherwise print hundreds of
/// near-identical lines and push the one actionable thing — the resume command — off the top
/// of the terminal.
func frameErrorSummary(_ errors: [String], resumePath: String) -> String {
    let shown = 10
    var message = "\n" + (errors.count == 1
                            ? localized("cli.errors.finished_one")
                            : localized("cli.errors.finished_many", errors.count)) + "\n"
    for error in errors.prefix(shown) { message += "  \(error)\n" }
    if errors.count > shown {
        message += "  " + localized("cli.errors.and_more", errors.count - shown) + "\n"
    }
    message += localized("cli.errors.resume_header") + "\n"
    message += "  star \(resumePath)\n"
    return message
}

/// A run that could not go ahead although the command line was fine: a failed download, a missing ffmpeg, an unreadable
/// saved config.  Thrown out of `run()`, ArgumentParser prints it to stderr and exits 1, without the usage text that a
/// `ValidationError` (exit 64, for wrong arguments) brings.
struct RunFailure: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
    var errorDescription: String? { description }
}

/// Takes the sequence whose temp folder is `folder`, or ends the run (exit 1) naming who has it.
func claimSequence(folder: String) throws -> SequenceClaim {
    do {
        return try SequenceOwnership.claim(folder: folder, client: .cli)
    } catch let refusal as SequenceInUse {
        throw RunFailure("\(refusal)\n" + localized("error.sequence_in_use_cli_advice"))
    }
}

/// The name and parent folder of the sequence a saved config belongs to.  A config whose `imageSequenceDirname` is a
/// whole path is split, so that the name never holds a folder.
func savedSequence(_ config: Config) -> (name: String, path: String) {
    let dirname = config.imageSequenceDirname
    guard StarCli.isAbsolutePath(dirname) else { return (dirname, config.imageSequencePath) }
    return ((dirname as NSString).lastPathComponent, (dirname as NSString).deletingLastPathComponent)
}

/// What the cli records as the run marker's `gpuMergeEnabled`: whether this run's merge will
/// really go to the GPU. The next launch of either client reads it to tell whether a run that died
/// in a merge phase died in a GPU merge, and if so turns GPU merge off.
func runMarkerGPUMergeEnabled(
  _ config: Config,
  environment: [String: String] = ProcessInfo.processInfo.environment,
  gpuAvailable: () -> Bool = { GPUCapability.isAvailable() }
) -> Bool {
    GPUCapability.mergeWillUseGPU(requested: config.useGPUForMerge,
                                  environment: environment,
                                  gpuAvailable: gpuAvailable)
}

/// Load the saved `config.json` that `star <dir>/config.json` resumes from.
///
/// Throws a `RunFailure` naming the file and the underlying read or decode failure, so
/// `run()` ends there with that on stderr and a non-zero exit. A missing file is an error
/// too: `ConfigManager(configFilename:)` quietly substitutes an empty `Config` for one,
/// which is right for the gui creating a new session but here would mean resuming nothing.
func loadSavedConfig(at path: String) async throws -> ConfigManager {
    guard FileManager.default.fileExists(atPath: path) else {
        throw RunFailure(localized("cli.errors.no_such_file", path))
    }
    do {
        return try await ConfigManager(configFilename: path)
    } catch {
        throw RunFailure(localized("cli.errors.could_not_load", path, error))
    }
}

/// Print the crash report for each run that ended without clearing its marker.
///
/// Printed rather than only logged: the whole point is that the run this is about produced no
/// error message of its own, so a user who has just been dumped back at a shell prompt with
/// nothing to go on needs to see it without being told to go looking for a log.
func printReports(for markers: [RunMarker]) {
    guard !markers.isEmpty else { return }
    for marker in markers {
        print("")
        print("────────────────────────────────────────────────────────────────────────")
        print(marker.report)
        print("────────────────────────────────────────────────────────────────────────")
        print("")
    }
}

// needs ArgumentParser, so it's here in cli land
// allows the log level to be expressed on the command line as an argument
extension Log.Level: @retroactive ExpressibleByArgument { }

extension ResourceProfile: @retroactive ExpressibleByArgument { }

extension DetectionType: @retroactive ExpressibleByArgument { }

extension FrameDecodeFormat: @retroactive ExpressibleByArgument { }

extension FrameDecodeFormat.TIFFCompression: @retroactive ExpressibleByArgument {
    public init?(argument: String) {
        guard let value = FrameDecodeFormat.tiffCompression(argument: argument) else { return nil }
        self = value
    }
}

/// A date that two tasks read and write.
final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date?
    func set(_ value: Date) { lock.lock(); date = value; lock.unlock() }
    func get() -> Date? { lock.lock(); defer { lock.unlock() }; return date }
}

extension StarCli {
    /// "93s", "4m 12s", in the units of the user's language.
    static func durationText(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 60
          ? localized("duration.minutes_seconds", whole / 60, whole % 60)
          : localized("duration.seconds", whole)
    }
}

extension CleanMethod: @retroactive ExpressibleByArgument {
    public init?(argument: String) {
        let lowercased = argument.lowercased()

        switch lowercased {
        case "selective":
            self = .selective

        case "automatic":
            // default automatic behavior if no flag is provided
            self = .automatic(false)

        case "automatic:true",
             "automatic:yes",
             "automatic:1":
            self = .automatic(true)

        case "automatic:false",
             "automatic:no",
             "automatic:0":
            self = .automatic(false)

        case "dirty",
             // the two methods this one replaced
             "dirtysky",
             "dirtyearth":
            self = .dirty

        default:
            return nil
        }
    }

    public static var allValueStrings: [String] {
        [
            "selective",
            "automatic",
            "automatic:true",
            "automatic:false",
            "dirty"
        ]
    }
}

func streamFrameChanges() -> AsyncStream<[OperationType: [OperationState: UInt]]> {
    AsyncStream { continuation in
        
        Task { @MainActor in
            registerTracking(continuation: continuation)
        }
    }
}

@MainActor
private func registerTracking(
    continuation: AsyncStream<[OperationType: [OperationState: UInt]]>.Continuation
) {
    _ = withObservationTracking {
        continuation.yield(
            frameGraphViewModel.operations
        )
    } onChange: {
        Task { @MainActor in
            registerTracking(continuation: continuation)
        }
    }
}

/// Whether a run given `--last-frame` went as far as the last of `frameCount` frames.
func runCoversLastFrame(lastFrameIndex: Int?, frameCount: Int) -> Bool {
    guard let lastFrameIndex else { return true }
    return lastFrameIndex >= frameCount - 1
}

/// What the cli deletes once a run is over (see `RunCleanup`).
///
/// Nothing for a run that stopped short of the last frame, or a video that left frames out: the run is not done with the
/// sequence.  Nothing for `--keep-temp-files`, or for a run with frame errors: the temp dir is what `star <temp>/config.json` resumes
/// from, and removing it after a partial failure destroys the one thing that would let the user finish the frames that did not
/// make it.  Otherwise the temp working files, keeping the saved config; and for a video that was rendered back to a video, the
/// output frames and the extracted frames too.
///
/// - Returns: true when the output frames and extracted frames were among what was deleted, and nothing failed to delete.
@discardableResult
func cleanUpAfterRun(
  config: Config,
  configPath: String,
  keepTempFiles: Bool,
  frameErrors: [String],
  rendered: RunCleanup.Rendered?,
  coveredLastFrame: Bool,
  frameSource: FrameSource? = nil
) async -> Bool {
    guard coveredLastFrame, !keepTempFiles, frameErrors.isEmpty, (rendered?.missingFrames ?? 0) == 0 else { return false }
    // somebody opened it anyway: what they are working with stays
    if SequenceOwnership.otherOwner(folder: config.tempOutputPath) != nil {
        writeToStderr(localized("ui.cleanup_sequence_in_use") + "\n")
        return false
    }
    let removesFrames = RunCleanup.removesFrames(config, rendered: rendered)
    // A run can finish while the video is still coming out: nothing may write into the folder being emptied.
    if removesFrames, let extracting = frameSource as? VideoFrameSource, !extracting.progress.isComplete {
        await extracting.stopAndWaitForTheWriters()
    }
    do {
        let outcome = try RunCleanup.runAndMark(config: config, configPath: configPath, rendered: rendered)
        if outcome.tempDirectoryWasMissing { print(localized("cli.directory_does_not_exist")) }
    } catch {
        Log.w("could not remove every file after the run: \(error)")
        // frames may be left, so the output folder is still worth naming
        return false
    }
    return removesFrames
}

/// Lets a progress callback report once per tenth of the way through, from whichever thread it is called on.
final class DecileTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1
    /// True the first time `decile` is passed.
    func advance(to decile: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard decile > last else { return false }
        last = decile
        return true
    }
}
