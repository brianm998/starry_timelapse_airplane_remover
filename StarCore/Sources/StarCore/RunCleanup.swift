import Foundation

/// What a finished run leaves behind that can be deleted, and the deleting of it.  The cli uses it; the gui and desktop (through
/// the daemon) can use the same rules.
///
/// The temp working files always go, apart from the saved config.  When the sequence came from a video
/// (`Config.sourceVideoPath`) and its output video was rendered, the output frames and the frames extracted from the video go
/// too: the video that went in and the video that came out are what is left.  An image sequence the user brought keeps its
/// images, input and output.
///
/// The output and extracted-frame folders are never removed wholesale, since either can be a folder the user chose or already
/// had: only the files star writes there are deleted, and a folder goes once it is empty.
public enum RunCleanup {

    /// A video that was rendered successfully.
    public struct Rendered: Sendable, Equatable {
        public let videoPath: String
        /// The sequence's input file names or paths; the output frames carry the same names.
        public let sourceFilenames: [String]

        public init(videoPath: String, sourceFilenames: [String]) {
            self.videoPath = videoPath
            self.sourceFilenames = sourceFilenames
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

    /// Whether a successful render of this sequence takes the output and extracted frames with it.
    public static func removesFrames(_ config: Config, rendered: Rendered?) -> Bool {
        guard config.sourceVideoPath != nil, let rendered else { return false }
        // nothing is given up for a video that is not there
        return FileManager.default.fileExists(atPath: rendered.videoPath)
    }

    /// - Parameters:
    ///   - configPath: the saved config.json, which is kept.
    ///   - rendered: nil when no video was rendered, or the render failed.
    public static func plan(config: Config, configPath: String, rendered: Rendered?) -> Plan {
        var plan = Plan(tempDirectory: config.tempOutputPath, spared: [configPath])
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
        // The folder's own record of which video its frames came from.  Without it they are not known to be star's to delete.
        let sidecar = FrameExtractionSidecar.read(inFolder: framesDir)
        let framesAreExtracted = sidecar?.videoPath == config.sourceVideoPath

        if framesAreExtracted || resolved(outputDir) != resolved(framesDir) {
            plan.outputFrames = present(rendered.sourceFilenames.map { "\(outputDir)/\($0.pathLastComponent)" })
            plan.directoriesIfEmpty.append(outputDir)
        }

        if let sidecar, framesAreExtracted {
            let extracted = (0..<max(0, sidecar.frameCount)).map {
                FrameNaming.fileName(forFrame: $0, digits: sidecar.digits, fileExtension: sidecar.format.fileExtension)
            }
            var files = (extracted + rendered.sourceFilenames.map { $0.pathLastComponent }).map { "\(framesDir)/\($0)" }
            if config.hasAudio { files += audioFilenames.map { "\(framesDir)/\($0)" } }
            files.append(FrameExtractionSidecar.path(inFolder: framesDir))
            // an output folder that is the frames folder has already listed its frames
            plan.extractedFiles = present(files).filter { !plan.outputFrames.contains($0) }
            plan.workingDirectories.append("\(framesDir)/\(extractionStagingName)")
            if !plan.directoriesIfEmpty.contains(framesDir) { plan.directoriesIfEmpty.append(framesDir) }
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

    /// - Returns: false when there was no temp directory.
    @discardableResult
    public static func perform(_ plan: Plan) throws -> Bool {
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
        for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let path = resolved(child.path)
            if kept.contains(path) {
                keptAnything = true
            } else if kept.contains(where: { $0.hasPrefix(path + "/") }) {
                if try empty(child, keeping: kept) { keptAnything = true }
                else { try FileManager.default.removeItem(at: child) }
            } else {
                try FileManager.default.removeItem(at: child)
            }
        }
        return keptAnything
    }

    /// `cleanup.sh`, which lives in the temp directory, for a user to run by hand on a run whose files were kept: the same
    /// deletions as `plan` makes after a render, listed by name before any of them exist.  For an image sequence that is the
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
        let fromVideo = config.sourceVideoPath != nil
        var emptied: [String] = []

        if fromVideo || resolved(outputDir) != resolved(framesDir) {
            lines += names.map { "rm -f -- \(quoted("\(outputDir)/\($0)"))" }
            emptied.append(outputDir)
        }
        if fromVideo {
            var extracted = names
            if config.hasAudio { extracted += audioFilenames }
            extracted.append(FrameExtractionSidecar.fileName)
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

    private static var audioFilenames: [String] { [AudioSidecar.aacFilename, AudioSidecar.losslessFilename] }

    private static let extractionStagingName = VideoFrameSource.stagingFolderName

    /// An absolute path with `.`, `..` and symlinks taken out, for telling whether two paths name the same file.
    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
