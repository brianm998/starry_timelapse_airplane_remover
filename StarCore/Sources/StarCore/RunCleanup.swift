import Foundation

/// What a finished run leaves behind that can be deleted, and the deleting of it.  The cli uses it; the gui and desktop (through
/// the daemon) can use the same rules.
///
/// The temp working files always go, apart from the saved config.  When the sequence came from a video
/// (`Config.sourceVideoPath`) and its output video was rendered, the output frames and the frames extracted from the video go
/// too: the video that went in and the video that came out are what is left.  An image sequence the user brought keeps its
/// images, input and output.  A video that left frames out takes no frames with it, and neither does a run whose frames folder
/// another star is extracting into: only its temp working files go.
///
/// The output and extracted-frame folders are never removed wholesale, since either can be a folder the user chose or already
/// had: only the files star writes there are deleted, and a folder goes once it is empty.  In the frames folder those are the
/// ones the extraction's record names, never the sequence's listing, which takes in any image the user had put there.  The
/// same holds for an output folder that is the frames folder.
public enum RunCleanup {

    /// A video that was rendered successfully.
    public struct Rendered: Sendable, Equatable {
        public let videoPath: String
        /// The sequence's input file names or paths; the output frames carry the same names.
        public let sourceFilenames: [String]

        /// How many of the sequence's frames had no finished image, and so are not in the video.
        public let missingFrames: Int

        public init(videoPath: String, sourceFilenames: [String], missingFrames: Int = 0) {
            self.videoPath = videoPath
            self.sourceFilenames = sourceFilenames
            self.missingFrames = missingFrames
        }
    }

    /// What will be deleted.  `perform` does it in the order of the properties here.
    public struct Plan: Sendable, Equatable {
        /// Output frames.
        public var outputFrames: [String] = []
        /// Frames extracted from the source video, with the sound kept beside them and the extraction's record, which is last:
        /// it is what says these files are star's, so it outlives any of them that could not be deleted.
        public var extractedFiles: [String] = []
        /// Folders of working files that go with everything in them.
        public var workingDirectories: [String] = []
        /// Folders that go only if nothing is left in them.
        public var directoriesIfEmpty: [String] = []
        /// Emptied of everything but `spared`, and removed if nothing was spared.
        public var tempDirectory: String
        public var spared: [String]
    }

    public struct Outcome: Sendable, Equatable {
        public let plan: Plan
        /// The run never made a temp directory (or something else already removed it).
        public let tempDirectoryWasMissing: Bool
    }

    /// What a reopened sequence is, as far as a cleanup after a render is concerned.
    public enum State: Sendable, Equatable {
        /// Nothing was cleaned up.
        case intact
        /// The working files are gone but the sequence's frames (an image sequence the user brought) are still there.
        case workingFilesDeleted
        /// The extracted frames of a video source are gone too: there is no sequence to open, only the config.
        case framesDeleted

        public static func of(_ config: Config) -> State {
            guard config.intermediateDataDeleted else { return .intact }
            guard config.sourceVideoPath != nil else { return .workingFilesDeleted }
            // the extraction's record is deleted last, so its absence means the frames were taken away
            let folder = RunCleanup.extractedFramesDirectory(config)
            return FrameExtractionSidecar.read(inFolder: folder) == nil ? .framesDeleted : .workingFilesDeleted
        }

        /// Whether the sequence's frames can be opened.
        public var framesAvailable: Bool { self != .framesDeleted }
        /// Whether the temp working files (alignments, keypoints, outlier groups, previews) are gone.
        public var workingFilesGone: Bool { self != .intact }
    }

    /// The bytes `perform(plan)` frees: the planned files and folders, and what is in the temp directory beyond what is spared.
    public static func estimate(_ plan: Plan) -> Int64 {
        let fileManager = FileManager.default
        func size(ofItemAt path: String) -> Int64 {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
            guard isDirectory.boolValue else {
                return ((try? fileManager.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
            }
            let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
            return children.reduce(Int64(0)) { $0 + size(ofItemAt: "\(path)/\($1)") }
        }
        var total: Int64 = 0
        for file in plan.outputFrames + plan.extractedFiles { total += size(ofItemAt: file) }
        for directory in plan.workingDirectories { total += size(ofItemAt: directory) }
        let spared = plan.spared.map(resolved)
        func tempSize(_ path: String) -> Int64 {
            let here = resolved(path)
            if spared.contains(here) { return 0 }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                  spared.contains(where: { $0.hasPrefix(here + "/") }) else { return size(ofItemAt: path) }
            let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
            return children.reduce(Int64(0)) { $0 + tempSize("\(path)/\($1)") }
        }
        // a spared path outside the temp directory means the whole directory goes
        let tempIsEmptiedWhole = !spared.contains { $0.hasPrefix(resolved(plan.tempDirectory) + "/") }
        total += tempIsEmptiedWhole ? size(ofItemAt: plan.tempDirectory) : tempSize(plan.tempDirectory)
        return total
    }

    /// Records in the saved config that the intermediate data is gone, keeping everything else in it.
    public static func markDeleted(configPath: String) throws {
        var config = try Config.read(fromJsonFilename: configPath)
        config.intermediateDataDeleted = true
        try config.writeJson(named: configPath, overwrite: true)
    }

    /// Whether a successful render of this sequence takes the output and extracted frames with it.  It does not while another
    /// process has a staging folder in the frames folder.  Only other processes count: callers ask before stopping their own
    /// extraction, which must not keep the frames.
    public static func removesFrames(_ config: Config, rendered: Rendered?) -> Bool {
        // a video that left frames out does not stand in for them, nor for the work done on them
        guard config.sourceVideoPath != nil, let rendered, rendered.missingFrames == 0 else { return false }
        // nothing is given up for a video that is not there
        guard FileManager.default.fileExists(atPath: rendered.videoPath) else { return false }
        // nor from under a star that is extracting the same video, which also shares the output folder
        return !ExtractionStaging.hasLiveOwner(inRoot: "\(extractedFramesDirectory(config))/\(extractionStagingName)",
                                               countingOwnProcessExcept: nil)
    }

    /// - Parameters:
    ///   - configPath: the saved config.json, which is kept.
    ///   - rendered: nil when no video was rendered, or the render failed.
    public static func plan(config: Config, configPath: String, rendered: Rendered?) -> Plan {
        var plan = Plan(tempDirectory: config.tempOutputPath, spared: [configPath])
        // our own claim on the sequence outlasts the working files
        if SequenceOwnership.holds(folder: config.tempOutputPath) {
            plan.spared.append(SequenceOwnership.ownersFolder(in: config.tempOutputPath))
        }
        // wherever the video was written, it stays
        if let rendered { plan.spared.append(rendered.videoPath) }
        guard removesFrames(config, rendered: rendered), let rendered else { return plan }

        let fileManager = FileManager.default
        let keptVideos = Set([rendered.videoPath, config.sourceVideoPath].compactMap { $0.map(resolved) })
        func present(_ paths: [String]) -> [String] {
            var seen = Set<String>()
            return paths.filter {
                var isDirectory: ObjCBool = false
                return fileManager.fileExists(atPath: $0, isDirectory: &isDirectory) && !isDirectory.boolValue
                  && !keptVideos.contains(resolved($0)) && seen.insert($0).inserted
            }
        }

        let framesDir = extractedFramesDirectory(config)
        let outputDir = config.outputSequenceDirname
        // an output folder that is the frames folder holds nothing of star's but what the extraction put there
        if resolved(outputDir) != resolved(framesDir) {
            plan.outputFrames = present(rendered.sourceFilenames.map { "\(outputDir)/\($0.pathLastComponent)" })
            plan.directoriesIfEmpty.append(outputDir)
        }

        if let names = extractedFileNames(config) {
            plan.extractedFiles = present(names.map { "\(framesDir)/\($0)" })
            plan.workingDirectories.append("\(framesDir)/\(extractionStagingName)")
            plan.directoriesIfEmpty.append(framesDir)
        }
        return plan
    }

    /// Plans and deletes.  Every deletion is tried; the first failure is thrown once the rest have been.
    @discardableResult
    public static func run(config: Config, configPath: String, rendered: Rendered?) throws -> Outcome {
        let plan = plan(config: config, configPath: configPath, rendered: rendered)
        let tempExisted = try perform(plan)
        return Outcome(plan: plan, tempDirectoryWasMissing: !tempExisted)
    }

    /// `run`, then records the cleanup in the kept config whether or not a deletion failed: the files that did go are gone, and
    /// a reopened sequence must not be taken for one whose work was never done.  The first error is thrown (a deletion's before
    /// a failure to mark).
    @discardableResult
    public static func runAndMark(config: Config, configPath: String, rendered: Rendered?) throws -> Outcome {
        // before anything is marked: with another star on the sequence nothing is deleted
        try refuseIfInUse(config.tempOutputPath)
        let plan = plan(config: config, configPath: configPath, rendered: rendered)
        var failure: Error?
        var tempExisted = true
        do { tempExisted = try perform(plan) } catch { failure = error }
        if FileManager.default.fileExists(atPath: configPath) {
            do { try markDeleted(configPath: configPath) } catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
        return Outcome(plan: plan, tempDirectoryWasMissing: !tempExisted)
    }

    private static func refuseIfInUse(_ tempDirectory: String) throws {
        if let other = SequenceOwnership.otherOwner(folder: tempDirectory) { throw SequenceInUse(client: other, folder: tempDirectory) }
    }

    /// Deletes nothing and throws `SequenceInUse` while another process has the sequence.
    ///
    /// - Returns: false when there was no temp directory.
    @discardableResult
    public static func perform(_ plan: Plan) throws -> Bool {
        try refuseIfInUse(plan.tempDirectory)
        let fileManager = FileManager.default
        var failure: Error?
        func attempt(_ work: () throws -> Void) {
            do { try work() } catch { if failure == nil { failure = error } }
        }

        for file in plan.outputFrames { attempt { try fileManager.removeItem(atPath: file) } }
        var extractedFailed = false
        for (index, file) in plan.extractedFiles.enumerated() {
            let isRecord = index == plan.extractedFiles.count - 1
              && file.pathLastComponent == FrameExtractionSidecar.fileName
            if isRecord, extractedFailed { continue }
            do { try fileManager.removeItem(atPath: file) } catch {
                extractedFailed = true
                if failure == nil { failure = error }
            }
        }
        for directory in plan.workingDirectories where fileManager.fileExists(atPath: directory) {
            attempt { try fileManager.removeItem(atPath: directory) }
        }
        for directory in plan.directoriesIfEmpty {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: directory),
                  // the Finder's own file does not make a folder worth keeping
                  contents.allSatisfy({ $0 == ".DS_Store" }) else { continue }
            attempt { try fileManager.removeItem(atPath: directory) }
        }

        var tempExisted = true
        attempt { tempExisted = try removeTempFiles(at: plan.tempDirectory, sparing: plan.spared) }
        if let failure { throw failure }
        return tempExisted
    }

    /// Remove a finished run's temp working files, keeping `spared`.
    ///
    /// Everything under the temp dir is regenerable except the saved config, which is what `star <temp>/config.json` resumes
    /// from — so that file outlives the working files it was written alongside and the emptied dir stays behind to hold it.
    ///
    /// A spared path need not be under `path` at all: stard names an absolute session dir elsewhere, and for that the whole
    /// temp dir goes.
    ///
    /// - Returns: false when `path` does not exist.
    @discardableResult
    public static func removeTempFiles(at path: String, sparing spared: [String]) throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        // both sides resolved, so a relative temp path and the resolved config path — which is relative whenever the resume
        // argument was — compare as the same absolute path
        let kept = spared.map(resolved)
        if try !empty(URL(fileURLWithPath: path), keeping: kept) {
            try FileManager.default.removeItem(atPath: path)
        }
        return true
    }

    /// Removes what is in `directory` apart from `kept` and the folders leading to them; true if anything stayed.
    private static func empty(_ directory: URL, keeping kept: [String]) throws -> Bool {
        var keptAnything = false
        var failure: Error?
        for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let path = resolved(child.path)
            do {
                if kept.contains(path) {
                    keptAnything = true
                } else if kept.contains(where: { $0.hasPrefix(path + "/") }) {
                    if try empty(child, keeping: kept) { keptAnything = true }
                    else { try FileManager.default.removeItem(at: child) }
                } else {
                    try FileManager.default.removeItem(at: child)
                }
            } catch {
                // the rest is still removed; this entry may still be there
                keptAnything = true
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
        return keptAnything
    }

    /// `cleanup.sh`, which lives in the temp directory, for a user to run by hand on a run whose files were kept: the same
    /// deletions as `plan` makes after a render, listed by name before any output exists.  For an image sequence that is the
    /// output frames and the working files, never the input images.
    public static func script(config: Config, sourceFilenames: [String]) -> String {
        let temp = resolved(config.tempOutputPath)
        // relative to the folder holding the temp directory where possible, so the lot can be moved and still cleaned up
        let base = temp.pathDeletingLastComponent
        func quoted(_ path: String) -> String {
            var path = resolved(path)
            if path.hasPrefix(base + "/") { path = String(path.dropFirst(base.count + 1)) }
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        var lines = ["#!/bin/bash", "cd \"$(dirname \"$0\")/..\""]
        let names = sourceFilenames.map { $0.pathLastComponent }
        let framesDir = extractedFramesDirectory(config)
        let outputDir = config.outputSequenceDirname
        var emptied: [String] = []

        if resolved(outputDir) != resolved(framesDir) {
            lines += names.map { "rm -f -- \(quoted("\(outputDir)/\($0)"))" }
            emptied.append(outputDir)
        }
        if let extracted = extractedFileNames(config) {
            lines += extracted.map { "rm -f -- \(quoted("\(framesDir)/\($0)"))" }
            lines.append("rm -rf -- \(quoted("\(framesDir)/\(extractionStagingName)"))")
            emptied.append(framesDir)
        }
        lines += emptied.map { "rmdir -- \(quoted($0)) 2>/dev/null" }
        // this script is in there, so it goes last
        lines.append("find \(quoted(temp)) -mindepth 1 -maxdepth 1 ! -name '*config.json' -exec rm -rf -- {} +")
        lines.append("rmdir -- \(quoted(temp)) 2>/dev/null")
        lines.append("exit 0")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Where a video's frames were extracted to: the sequence the config processes.
    private static func extractedFramesDirectory(_ config: Config) -> String {
        "\(config.imageSequencePath)/\(config.imageSequenceDirname)"
    }

    /// The names of the files star put in the frames folder: the frames and sound taken from the video, and last the record
    /// of the extraction.  Nil unless that record is there and names the config's video: without it nothing in the folder is
    /// known to be star's to delete.
    private static func extractedFileNames(_ config: Config) -> [String]? {
        guard let video = config.sourceVideoPath,
              let sidecar = FrameExtractionSidecar.read(inFolder: extractedFramesDirectory(config)),
              sidecar.videoPath == video else { return nil }
        var names = (0..<max(0, sidecar.frameCount)).map {
            FrameNaming.fileName(forFrame: $0, digits: sidecar.digits, fileExtension: sidecar.format.fileExtension)
        }
        if config.hasAudio { names += audioFilenames }
        names.append(FrameExtractionSidecar.fileName)
        return names
    }

    /// The partial names too: a star that was killed while keeping the sound leaves one.
    private static var audioFilenames: [String] {
        [AudioSidecar.aacFilename, AudioSidecar.losslessFilename] + AudioSidecar.partialFilenames
    }

    private static let extractionStagingName = VideoFrameSource.stagingFolderName

    /// An absolute path with `.`, `..` and symlinks taken out, for telling whether two paths name the same file.
    private static func resolved(_ path: String) -> String {
        resolvedPath(path)
    }
}
