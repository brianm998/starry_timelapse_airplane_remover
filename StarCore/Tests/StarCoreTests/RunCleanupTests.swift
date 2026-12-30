import XCTest
@testable import StarCore

/// `RunCleanup` on a temp tree laid out the way a run leaves it: the source video, the folder its frames were extracted
/// into, the output sequence and the temp working files.
final class RunCleanupTests: XCTestCase {

    private var scratch: String!
    private let fm = FileManager.default
    private let frames = ["image_0001.tiff", "image_0002.tiff", "image_0003.tiff"]

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("star-run-cleanup-tests-" + UUID().uuidString).path
        try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: scratch)
    }

    // MARK: - the tree

    private func write(_ path: String) throws {
        try fm.createDirectory(atPath: path.pathDeletingLastComponent, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
    }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }

    private struct Tree {
        var config: Config
        let video: String
        let framesDir: String
        let outputDir: String
        let tempDir: String
        let configPath: String
        let rendered: RunCleanup.Rendered
    }

    /// - Parameters:
    ///   - fromVideo: whether the config says the sequence came from a video.
    ///   - sidecar: whether the frames folder carries an extraction record (and of which video).
    private func makeTree(
      fromVideo: Bool = true,
      sidecar: Bool = true,
      sidecarVideo: String? = nil,
      finalOutputDir: String? = nil
    ) throws -> Tree {
        let video = "\(scratch!)/clip.mov"
        let framesDir = "\(scratch!)/clip"
        var config = Config(outputPath: scratch, imageSequenceName: "clip", imageSequencePath: scratch,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.finalOutputDir = finalOutputDir
        if fromVideo {
            config.set(videoInfo: VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores,
                                            pixelFormat: .yuv422p10le, muxer: .mov, hasAudio: true, sourcePath: video))
        }
        try write(video)
        for name in frames { try write("\(framesDir)/\(name)") }
        if sidecar {
            try write("\(framesDir)/\(AudioSidecar.losslessFilename)")
            // what a star killed while keeping the sound leaves behind
            try write("\(framesDir)/audio.partial.aac")
            try write("\(framesDir)/.extracting/worker/image_0001.tiff")
            FrameExtractionSidecar(videoPath: sidecarVideo ?? video, videoSize: 1, videoModified: 0, frameCount: frames.count,
                                   countIsExact: true, digits: 4, format: .tiff16, accessKind: .seekable,
                                   complete: true).write(inFolder: framesDir)
        }
        let outputDir = config.outputSequenceDirname
        for name in frames { try write("\(outputDir)/\(name)") }
        let tempDir = config.tempOutputPath
        for file in ["keypoints/0", "aligned/nested/0.tiff", "cleanup.sh", "config.json"] {
            try write("\(tempDir)/\(file)")
        }
        let output = "\(scratch!)/clip-out.mov"
        try write(output)
        return Tree(config: config, video: video, framesDir: framesDir, outputDir: outputDir, tempDir: tempDir,
                    configPath: "\(tempDir)/config.json",
                    rendered: RunCleanup.Rendered(videoPath: output,
                                                  sourceFilenames: frames.map { "\(framesDir)/\($0)" }))
    }

    private func assertInputFramesKept(_ tree: Tree, file: StaticString = #filePath, line: UInt = #line) {
        for name in frames {
            XCTAssertTrue(exists("\(tree.framesDir)/\(name)"), "\(name) was deleted", file: file, line: line)
        }
    }

    private func assertOutputKept(_ tree: Tree, file: StaticString = #filePath, line: UInt = #line) {
        for name in frames {
            XCTAssertTrue(exists("\(tree.outputDir)/\(name)"), "output \(name) was deleted", file: file, line: line)
        }
    }

    private func assertOnlyConfigInTemp(_ tree: Tree, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.tempDir), ["config.json"], file: file, line: line)
    }

    // MARK: - a video that left frames out

    func testAVideoWithMissingFramesPlansNoFrameDeletion() throws {
        let tree = try makeTree()
        let partial = RunCleanup.Rendered(videoPath: tree.rendered.videoPath,
                                          sourceFilenames: tree.rendered.sourceFilenames, missingFrames: 1)

        XCTAssertFalse(RunCleanup.removesFrames(tree.config, rendered: partial))
        let plan = RunCleanup.plan(config: tree.config, configPath: tree.configPath, rendered: partial)

        XCTAssertEqual(plan.outputFrames, [])
        XCTAssertEqual(plan.extractedFiles, [])
        XCTAssertEqual(plan.workingDirectories, [])
        XCTAssertEqual(plan.directoriesIfEmpty, [])
        XCTAssertTrue(plan.spared.contains(partial.videoPath), "the video stays")
    }

    // MARK: - estimate, markDeleted and State

    /// The estimate is what `perform` frees: the volume's files before minus after, counted by name.
    func testEstimateCountsWhatPerformDeletes() throws {
        let tree = try makeTree()
        let plan = RunCleanup.plan(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        let estimate = RunCleanup.estimate(plan)

        func files(under path: String) -> [String: Int64] {
            var found: [String: Int64] = [:]
            for relative in fm.enumerator(atPath: path)?.allObjects as? [String] ?? [] {
                let full = "\(path)/\(relative)"
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
                found[full] = ((try? fm.attributesOfItem(atPath: full))?[.size] as? NSNumber)?.int64Value ?? 0
            }
            return found
        }
        let before = files(under: scratch)
        try RunCleanup.perform(plan)
        let after = files(under: scratch)
        let freed = before.filter { after[$0.key] == nil }
        XCTAssertGreaterThan(estimate, 0)
        XCTAssertEqual(estimate, freed.values.reduce(0, +), "what perform deleted, by size")
        XCTAssertNil(freed[tree.video])
        XCTAssertNil(freed[tree.configPath])
    }

    func testEstimateOfAnImageSequenceIsOnlyTheWorkingFiles() throws {
        let tree = try makeTree(fromVideo: false)
        let plan = RunCleanup.plan(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        // keypoints/0, aligned/nested/0.tiff and cleanup.sh; config.json is kept
        XCTAssertEqual(RunCleanup.estimate(plan), 3)
    }

    func testMarkDeletedKeepsTheRestOfTheConfig() throws {
        var tree = try makeTree()
        tree.config.frameRate = .fps_30
        try tree.config.writeJson(named: tree.configPath, overwrite: true)

        try RunCleanup.markDeleted(configPath: tree.configPath)

        let read = try Config.read(fromJsonFilename: tree.configPath)
        XCTAssertTrue(read.intermediateDataDeleted)
        XCTAssertEqual(read.frameRate, .fps_30)
        XCTAssertEqual(read.sourceVideoPath, tree.video)
        XCTAssertEqual(read.imageSequenceDirname, tree.config.imageSequenceDirname)
    }

    func testAMarkThatCannotBeWrittenIsReported() throws {
        let tree = try makeTree()
        try tree.config.writeJson(named: tree.configPath, overwrite: true)
        let dir = tree.configPath.pathDeletingLastComponent
        try XCTSkipIf(geteuid() == 0, "folder permissions are not enforced (root)")
        chmod(dir, 0o555)
        defer { chmod(dir, 0o755) }
        XCTAssertThrowsError(try RunCleanup.markDeleted(configPath: tree.configPath))
    }

    func testAConfigWithoutTheFlagIsNotCleanedUp() throws {
        let tree = try makeTree()
        XCTAssertFalse(tree.config.intermediateDataDeleted)
        XCTAssertEqual(RunCleanup.State.of(tree.config), .intact)
    }

    func testStateOfAVideoSequenceWhoseFramesWentIsFramesDeleted() throws {
        let tree = try makeTree()
        try tree.config.writeJson(named: tree.configPath, overwrite: true)
        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        try RunCleanup.markDeleted(configPath: tree.configPath)

        let config = try Config.read(fromJsonFilename: tree.configPath)

        XCTAssertEqual(RunCleanup.State.of(config), .framesDeleted)
        XCTAssertFalse(RunCleanup.State.of(config).framesAvailable)
        XCTAssertTrue(RunCleanup.State.of(config).workingFilesGone)
    }

    func testStateOfAnImageSequenceKeepsItsFrames() throws {
        let tree = try makeTree(fromVideo: false)
        try tree.config.writeJson(named: tree.configPath, overwrite: true)
        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)
        try RunCleanup.markDeleted(configPath: tree.configPath)

        let config = try Config.read(fromJsonFilename: tree.configPath)

        XCTAssertEqual(RunCleanup.State.of(config), .workingFilesDeleted)
        XCTAssertTrue(RunCleanup.State.of(config).framesAvailable)
    }

    // MARK: - video in, video out

    func testAVideoRunKeepsOnlyTheConfigAndTheVideos() throws {
        let tree = try makeTree()

        let outcome = try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertFalse(outcome.tempDirectoryWasMissing)
        XCTAssertEqual(outcome.plan.outputFrames.count, frames.count)
        XCTAssertFalse(exists(tree.outputDir), "the output sequence should be gone")
        XCTAssertFalse(exists(tree.framesDir), "the extracted frames should be gone")
        try assertOnlyConfigInTemp(tree)
        XCTAssertTrue(exists(tree.video))
        XCTAssertTrue(exists(tree.rendered.videoPath))
    }

    #if !os(Windows)
    func testAnotherStarExtractingKeepsEveryFrame() throws {
        let tree = try makeTree()
        // the parent of the test run is a live process that is not this one
        let staged = "\(tree.framesDir)/.extracting/\(getppid())-aaaaaaaa-0/image_0001.tiff"
        try write(staged)
        try tree.config.writeJson(named: tree.configPath, overwrite: true)

        XCTAssertFalse(RunCleanup.removesFrames(tree.config, rendered: tree.rendered))
        let outcome = try RunCleanup.runAndMark(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertEqual(outcome.plan.outputFrames, [])
        XCTAssertEqual(outcome.plan.extractedFiles, [])
        XCTAssertEqual(outcome.plan.workingDirectories, [])
        XCTAssertEqual(outcome.plan.directoriesIfEmpty, [])
        assertOutputKept(tree)
        assertInputFramesKept(tree)
        XCTAssertTrue(exists(staged))
        XCTAssertTrue(exists("\(tree.framesDir)/\(AudioSidecar.losslessFilename)"))
        XCTAssertTrue(exists("\(tree.framesDir)/\(FrameExtractionSidecar.fileName)"))
        try assertOnlyConfigInTemp(tree)
        XCTAssertEqual(RunCleanup.State.of(try Config.read(fromJsonFilename: tree.configPath)), .workingFilesDeleted)
    }
    #endif

    func testADeadStarsStagingGoesWithTheFrames() throws {
        let tree = try makeTree()
        try write("\(tree.framesDir)/.extracting/\(Int32.max - 1)-aaaaaaaa-0/image_0001.tiff")

        XCTAssertTrue(RunCleanup.removesFrames(tree.config, rendered: tree.rendered))
        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertFalse(exists(tree.outputDir))
        XCTAssertFalse(exists(tree.framesDir))
    }

    func testPlanningDeletesNothing() throws {
        let tree = try makeTree()

        let plan = RunCleanup.plan(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertEqual(plan.extractedFiles.last?.pathLastComponent, FrameExtractionSidecar.fileName)
        assertInputFramesKept(tree)
        assertOutputKept(tree)
        XCTAssertTrue(exists("\(tree.tempDir)/cleanup.sh"))
    }

    func testFilesStarDidNotWriteStayAndSoDoesTheirFolder() throws {
        let tree = try makeTree()
        try write("\(tree.framesDir)/notes.txt")
        try write("\(tree.outputDir)/notes.txt")

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.framesDir), ["notes.txt"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.outputDir), ["notes.txt"])
    }

    /// A video can be extracted into a folder that already holds the user's own images, and the sequence is then the
    /// folder's listing, theirs included.
    private func addUserImage(to tree: Tree) throws -> (image: String, rendered: RunCleanup.Rendered) {
        let image = "\(tree.framesDir)/IMG_0001.tiff"
        try write(image)
        return (image, RunCleanup.Rendered(videoPath: tree.rendered.videoPath,
                                           sourceFilenames: tree.rendered.sourceFilenames + [image]))
    }

    func testAUsersImageInTheFramesFolderStaysThoughTheSequenceListsIt() throws {
        let tree = try makeTree()
        let user = try addUserImage(to: tree)
        try write("\(tree.outputDir)/IMG_0001.tiff")

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: user.rendered)

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.framesDir), ["IMG_0001.tiff"])
        XCTAssertFalse(exists(tree.outputDir), "its output frame is star's")
    }

    func testAUsersImageStaysWhenTheOutputFolderIsTheFramesFolder() throws {
        let tree = try makeTree(finalOutputDir: "\(scratch!)/clip")
        XCTAssertEqual(tree.outputDir, tree.framesDir)
        let user = try addUserImage(to: tree)

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: user.rendered)

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.framesDir), ["IMG_0001.tiff"])
    }

    func testARenderedVideoAmongTheDeletedFilesStays() throws {
        for folder in ["output", "temp/nested"] {
            let tree = try makeTree()
            let path = folder == "output" ? "\(tree.outputDir)/out.mov" : "\(tree.tempDir)/aligned/nested/out.mov"
            try write(path)
            let rendered = RunCleanup.Rendered(videoPath: path, sourceFilenames: tree.rendered.sourceFilenames)

            try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: rendered)

            XCTAssertTrue(exists(path), folder)
            XCTAssertTrue(exists(tree.configPath), folder)
            XCTAssertFalse(exists("\(tree.tempDir)/keypoints"), folder)
            XCTAssertFalse(exists(tree.framesDir), folder)
            try fm.removeItem(atPath: scratch)
        }
    }

    // MARK: - an image sequence's images are never deleted

    func testAnImageSequenceKeepsItsImagesAndItsOutput() throws {
        // with and without an extraction record: frames an earlier run extracted, handed back as an image sequence, are
        // the user's images now
        for sidecar in [false, true] {
            let tree = try makeTree(fromVideo: false, sidecar: sidecar)

            try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

            assertInputFramesKept(tree)
            assertOutputKept(tree)
            try assertOnlyConfigInTemp(tree)
            try fm.removeItem(atPath: scratch)
        }
    }

    func testAnImageSequenceRenderedIntoItsOwnFolderKeepsItsImages() throws {
        let tree = try makeTree(fromVideo: false, sidecar: false, finalOutputDir: "\(scratch!)/clip")

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        assertInputFramesKept(tree)
    }

    func testFramesWithNoExtractionRecordAreKept() throws {
        let tree = try makeTree(sidecar: false)

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        assertInputFramesKept(tree)
        XCTAssertFalse(exists(tree.outputDir))
    }

    func testFramesOfAnotherVideoAreKept() throws {
        let tree = try makeTree(sidecarVideo: "/somewhere/else.mov")

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        assertInputFramesKept(tree)
    }

    func testAnOutputFolderThatIsTheUnrecordedFramesFolderIsLeftAlone() throws {
        let tree = try makeTree(sidecar: false, finalOutputDir: "\(scratch!)/clip")

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        assertInputFramesKept(tree)
    }

    // MARK: - nothing extra without a rendered video

    func testWithNoRenderOnlyTheTempFilesGo() throws {
        let tree = try makeTree()

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: nil)

        assertInputFramesKept(tree)
        assertOutputKept(tree)
        try assertOnlyConfigInTemp(tree)
    }

    func testARenderThatLeftNoVideoDeletesNothingExtra() throws {
        let tree = try makeTree()
        try fm.removeItem(atPath: tree.rendered.videoPath)

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        assertInputFramesKept(tree)
        assertOutputKept(tree)
    }

    // MARK: - the temp directory

    /// A resume is given whatever the user typed, so the config path is relative whenever that argument was.
    func testARelativeSparedPathStillMatchesAnAbsoluteTempDir() throws {
        let tree = try makeTree()
        let cwd = fm.currentDirectoryPath
        defer { _ = fm.changeCurrentDirectoryPath(cwd) }
        XCTAssertTrue(fm.changeCurrentDirectoryPath(scratch))

        try RunCleanup.removeTempFiles(at: tree.tempDir, sparing: ["star_temp_clip/config.json"])

        try assertOnlyConfigInTemp(tree)
    }

    /// stard saves its config in a session dir of its own, so nothing in the temp dir is worth keeping.
    func testATempDirWithNothingWorthKeepingIsRemovedEntirely() throws {
        let tree = try makeTree()

        try RunCleanup.removeTempFiles(at: tree.tempDir, sparing: ["\(scratch!)/session-dir/config.json"])

        XCTAssertFalse(exists(tree.tempDir))
    }

    #if !os(Windows)
    func testOneUndeletableEntryDoesNotStopTheRest() throws {
        try XCTSkipIf(getuid() == 0, "root can delete from a read-only folder")
        let tree = try makeTree()
        let locked = "\(tree.tempDir)/locked"
        for name in ["a", "b", "c"] { try write("\(locked)/\(name)") }
        try write("\(tree.tempDir)/zzz/file")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }

        XCTAssertThrowsError(try RunCleanup.removeTempFiles(at: tree.tempDir, sparing: [tree.configPath]))

        XCTAssertFalse(exists("\(tree.tempDir)/keypoints"))
        XCTAssertFalse(exists("\(tree.tempDir)/aligned"))
        XCTAssertFalse(exists("\(tree.tempDir)/zzz"))
        XCTAssertTrue(exists(tree.configPath))
    }

    func testRunAndMarkMarksEvenWhenADeletionFails() throws {
        try XCTSkipIf(getuid() == 0, "root can delete from a read-only folder")
        let tree = try makeTree()
        try tree.config.writeJson(named: tree.configPath, overwrite: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tree.outputDir)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree.outputDir) }

        XCTAssertThrowsError(try RunCleanup.runAndMark(config: tree.config, configPath: tree.configPath, rendered: tree.rendered))

        XCTAssertTrue(try Config.read(fromJsonFilename: tree.configPath).intermediateDataDeleted)
        XCTAssertFalse(exists("\(tree.tempDir)/keypoints"))
    }
    #endif

    func testAMissingTempDirIsNotAnError() throws {
        XCTAssertFalse(try RunCleanup.removeTempFiles(at: "\(scratch!)/never-created", sparing: []))
    }

    // MARK: - how the config knows

    func testOnlyAVideosDescriptionRecordsASource() {
        var config = Config()
        func info(_ source: String?) -> VideoInfo {
            VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores, pixelFormat: .yuv422p10le, muxer: .mov,
                      hasAudio: false, sourcePath: source)
        }
        config.set(videoInfo: info(nil))
        XCTAssertNil(config.sourceVideoPath)
        config.set(videoInfo: info("/v.mov"))
        config.set(videoInfo: info(nil))
        XCTAssertEqual(config.sourceVideoPath, "/v.mov")
    }

    // MARK: - cleanup.sh

    #if !os(Windows)
    private func runScript(_ tree: Tree, rendered: RunCleanup.Rendered? = nil) throws {
        let path = "\(tree.tempDir)/cleanup.sh"
        try RunCleanup.script(config: tree.config, sourceFilenames: (rendered ?? tree.rendered).sourceFilenames)
          .write(toFile: path, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testTheScriptDeletesWhatARenderedVideoRunDoes() throws {
        let tree = try makeTree()
        try write("\(tree.framesDir)/it's mine.txt")

        try runScript(tree)

        XCTAssertFalse(exists(tree.outputDir))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.framesDir), ["it's mine.txt"])
        try assertOnlyConfigInTemp(tree)
        XCTAssertTrue(exists(tree.video))
    }

    func testTheScriptKeepsAUsersImageInTheFramesFolder() throws {
        for finalOutputDir in [nil, "\(scratch!)/clip"] {
            let tree = try makeTree(finalOutputDir: finalOutputDir)
            let user = try addUserImage(to: tree)

            try runScript(tree, rendered: user.rendered)

            XCTAssertEqual(try fm.contentsOfDirectory(atPath: tree.framesDir), ["IMG_0001.tiff"])
            try fm.removeItem(atPath: scratch)
        }
    }

    func testTheScriptKeepsFramesNotKnownToBeFromTheVideo() throws {
        for sidecarVideo in [nil, "/somewhere/else.mov"] {
            let tree = try makeTree(sidecar: sidecarVideo != nil, sidecarVideo: sidecarVideo)

            try runScript(tree)

            assertInputFramesKept(tree)
            XCTAssertFalse(exists(tree.outputDir))
            try fm.removeItem(atPath: scratch)
        }
    }

    func testTheScriptKeepsAnImageSequencesImages() throws {
        let tree = try makeTree(fromVideo: false, sidecar: false)

        try runScript(tree)

        assertInputFramesKept(tree)
        XCTAssertFalse(exists(tree.outputDir))
        try assertOnlyConfigInTemp(tree)
    }

    func testTheScriptKeepsImagesThatAreAlsoTheOutputFolder() throws {
        let tree = try makeTree(fromVideo: false, sidecar: false, finalOutputDir: "\(scratch!)/clip")

        try runScript(tree)

        assertInputFramesKept(tree)
    }
    #endif

    // MARK: - another star on the sequence

    func testNothingIsDeletedOrMarkedWhileAnotherOwnerLives() throws {
        let tree = try makeTree()
        try tree.config.writeJson(named: tree.configPath, overwrite: true)
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: tree.tempDir, client: .gui))
        defer { other.release() }

        XCTAssertThrowsError(try RunCleanup.runAndMark(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)) {
            XCTAssertEqual(($0 as? SequenceInUse)?.client, .gui)
        }
        XCTAssertThrowsError(try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered))

        for path in ["\(tree.tempDir)/keypoints/0", "\(tree.framesDir)/image_0001.tiff", "\(tree.outputDir)/image_0001.tiff"] {
            XCTAssertTrue(exists(path), path)
        }
        XCTAssertFalse(try Config.read(fromJsonFilename: tree.configPath).intermediateDataDeleted)
    }

    func testOurOwnClaimLetsTheCleanupRunAndOutlastsIt() throws {
        let tree = try makeTree()
        let claim = try SequenceOwnership.claim(folder: tree.tempDir, client: .cli)
        defer { claim.release() }

        try RunCleanup.run(config: tree.config, configPath: tree.configPath, rendered: tree.rendered)

        XCTAssertFalse(exists("\(tree.tempDir)/keypoints"))
        let owners = SequenceOwnership.ownersFolder(in: tree.tempDir)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: owners).isEmpty, "the lock is kept")
    }
}
