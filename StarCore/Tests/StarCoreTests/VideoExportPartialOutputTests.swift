import XCTest
@testable import StarCore

final class VideoExportPartialOutputTests: XCTestCase {
    private var dir = ""
    private var previousOverride: String?
    override func setUp() {
        previousOverride = ProcessInfo.processInfo.environment[ToolPaths.directoryOverrideVariable]
        dir = NSTemporaryDirectory() + "/partial-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        if let previousOverride { setenv(ToolPaths.directoryOverrideVariable, previousOverride, 1) }
        else { unsetenv(ToolPaths.directoryOverrideVariable) }
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: - rendering over an existing video

    /// A shell script standing in for ffmpeg: writes to its last argument, then runs `ending`.
    private func installFakeFFmpeg(ending: String) throws {
        #if os(Windows)
        throw XCTSkip("the fake ffmpeg is a shell script")
        #else
        let script = "#!/bin/sh\nfor out; do :; done\nprintf new > \"$out\"\n\(ending)\n"
        for tool in ["ffmpeg", "ffprobe"] {
            let path = dir + "/" + tool
            try Data(script.utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        setenv(ToolPaths.directoryOverrideVariable, dir, 1)
        #endif
    }

    /// A sequence with one output frame, and a video from an earlier render at the target.
    private func existingRender() throws -> (config: Config, sources: [String], target: String) {
        var config = Config(outputPath: dir + "/out",
                            imageSequenceName: "seq", imageSequencePath: dir,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        try FileManager.default.createDirectory(atPath: config.outputSequenceDirname, withIntermediateDirectories: true)
        try Data("frame".utf8).write(to: URL(fileURLWithPath: config.outputSequenceDirname + "/a.tif"))
        try FileManager.default.createDirectory(atPath: dir + "/videos", withIntermediateDirectories: true)
        let target = dir + "/videos/v.mov"
        try Data("good".utf8).write(to: URL(fileURLWithPath: target))
        return (config, [dir + "/seq/a.tif"], target)
    }

    private func videos() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir + "/videos").sorted()
    }

    private func text(_ path: String) throws -> String {
        String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
    }

    func testAFailedRenderKeepsTheExistingVideo() async throws {
        try installFakeFFmpeg(ending: "exit 1")
        let render = try existingRender()
        do {
            try await renderOutputVideo(config: render.config, sourceFilenames: render.sources, videoPath: render.target)
            XCTFail("the render should have failed")
        } catch {}
        XCTAssertEqual(try text(render.target), "good")
        XCTAssertEqual(try videos(), ["v.mov"])
    }

    func testACancelledRenderKeepsTheExistingVideo() async throws {
        try installFakeFFmpeg(ending: "exec sleep 60")
        let render = try existingRender()
        let task = Task {
            try await renderOutputVideo(config: render.config, sourceFilenames: render.sources, videoPath: render.target)
        }
        // wait for the fake to be writing
        for _ in 0..<1000 {
            if try videos().count > 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try videos().count, 2, "ffmpeg writes a second file, not the target")
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("the render should have been cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(try text(render.target), "good")
        XCTAssertEqual(try videos(), ["v.mov"])
    }

    func testASuccessfulRenderReplacesTheVideoAndLeavesNoPartialFile() async throws {
        try installFakeFFmpeg(ending: "exit 0")
        let render = try existingRender()
        try await renderOutputVideo(config: render.config, sourceFilenames: render.sources, videoPath: render.target)
        XCTAssertEqual(try text(render.target), "new")
        XCTAssertEqual(try videos(), ["v.mov"])
    }

    func testOnlyOldPartialFilesAreSwept() throws {
        let stale = VideoExport.partialPath(for: dir + "/v.mov")
        let live = VideoExport.partialPath(for: dir + "/v.mov")
        let others = [dir + "/v.mov", dir + "/.v.partial.mov", dir + "/v.\(UUID().uuidString).partial.mov"]
        for path in [stale, live] + others { try Data("x".utf8).write(to: URL(fileURLWithPath: path)) }
        for path in [stale] + others {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: path)
        }
        VideoExport.removeStalePartials(in: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale))
        for path in [live] + others { XCTAssertTrue(FileManager.default.fileExists(atPath: path), path) }
    }

    // MARK: - removePartialOutput, for muxers written straight to the target

    func testANewFileIsRemoved() throws {
        let path = dir + "/a.mov"
        try Data("partial".utf8).write(to: URL(fileURLWithPath: path))
        VideoExport.removePartialOutput(at: path, before: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAChangedFileIsRemoved() throws {
        let path = dir + "/b.mov"
        try Data("old".utf8).write(to: URL(fileURLWithPath: path))
        let before = VideoExport.outputFileState(at: path)
        XCTAssertNotNil(before)
        try Data("truncated and longer".utf8).write(to: URL(fileURLWithPath: path))
        VideoExport.removePartialOutput(at: path, before: before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAnUnchangedFileIsKept() throws {
        let path = dir + "/c.mov"
        try Data("good".utf8).write(to: URL(fileURLWithPath: path))
        let before = VideoExport.outputFileState(at: path)
        VideoExport.removePartialOutput(at: path, before: before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testNothingThereIsNoState() {
        XCTAssertNil(VideoExport.outputFileState(at: dir + "/none.mov"))
        VideoExport.removePartialOutput(at: dir + "/none.mov", before: nil)
    }
}
