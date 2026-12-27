import XCTest
import ArgumentParser
import StarCore
@testable import star

/// A failure during a run exits 1 without the usage text, a wrong argument still exits 64 with it, and a resume from a saved
/// config names the sequence, not the config file.
final class RunFailureTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RunFailureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testARunFailureExitsOneWithoutUsage() {
        let error = RunFailure("the download failed")
        XCTAssertEqual(StarCli.exitCode(for: error), .failure)
        let message = StarCli.fullMessage(for: error)
        XCTAssertTrue(message.contains("the download failed"), message)
        XCTAssertFalse(message.contains("Usage:"), message)
    }

    func testASavedConfigNamesItsSequenceAndFolder() {
        var config = Config()
        config.imageSequenceDirname = "night-1"
        config.imageSequencePath = "/shots"
        let saved = savedSequence(config)
        XCTAssertEqual(saved.name, "night-1")
        XCTAssertEqual(saved.path, "/shots")

        config.imageSequenceDirname = "/elsewhere/night-2"
        config.imageSequencePath = "."
        let whole = savedSequence(config)
        XCTAssertEqual(whole.name, "night-2")
        XCTAssertEqual(whole.path, "/elsewhere")
    }

    /// The banner, the log name and the run marker all read the two variables the saved config fills in.
    func testTheResumeFillsTheNameBeforeTheBannerAndTheMarker() throws {
        let source = try starCliSource()
        let filled = try offset(of: "(inputImageSequenceName, inputImageSequencePath) = savedSequence(config)", in: source)
        XCTAssertLessThan(filled, try offset(of: "is processing images from sequence in", in: source))
        XCTAssertLessThan(filled, try offset(of: "await RunMarkerStore.shared.begin(", in: source))
    }
}

#if canImport(Darwin) || canImport(Glibc)
extension RunFailureTests {
    /// The built binary, with its output, run markers and logs kept inside `home`.
    private func star(_ arguments: [String], home: URL) throws -> (status: Int32, out: String, err: String) {
        #if os(macOS)
        let products = Bundle(for: RunFailureTests.self).bundleURL.deletingLastPathComponent()
        #else
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let process = Process()
        process.executableURL = products.appendingPathComponent("star")
        process.arguments = ["--language", "en"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["STAR_RUN_MARKER_DIR"] = home.appendingPathComponent("markers").path
        environment["STAR_USE_GPU_FOR_MERGE"] = "0"
        environment["CFFIXED_USER_HOME"] = home.path
        environment["HOME"] = home.path
        process.environment = environment
        // files, not pipes: neither stream can fill and block the run
        let out = home.appendingPathComponent("stdout"), err = home.appendingPathComponent("stderr")
        for file in [out, err] { XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil)) }
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: err)
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: try Data(contentsOf: out), as: UTF8.self),
                String(decoding: try Data(contentsOf: err), as: UTF8.self))
    }

    func testAMissingSavedConfigExitsOneWithoutUsage() throws {
        let home = try tempDir()
        let path = home.appendingPathComponent("gone/config.json").path
        let result = try star([path], home: home)
        XCTAssertEqual(result.status, 1, result.err)
        XCTAssertTrue(result.err.contains(path), result.err)
        XCTAssertFalse((result.out + result.err).contains("Usage:"), result.out + result.err)
    }

    func testAWrongArgumentStillExitsSixtyFourWithUsage() throws {
        let result = try star(["--keypoint-divisor", "0.5", "/some/seq"], home: try tempDir())
        XCTAssertEqual(result.status, 64, result.err)
        XCTAssertTrue(result.err.contains("Usage:"), result.err)
    }

    func testAResumeShowsTheSequenceNameInTheBannerAndTheLogName() throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg unavailable")
        let root = try tempDir()
        let sequence = root.appendingPathComponent("night-frames")
        let documents = root.appendingPathComponent("Documents")
        for dir in [sequence, documents] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let make = Process()
        make.executableURL = URL(fileURLWithPath: ToolPaths.ffmpeg)
        make.arguments = ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=10",
                          "-frames:v", "3", "-pix_fmt", "rgb48le", sequence.appendingPathComponent("f_%04d.tif").path]
        try make.run()
        make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)

        var config = Config(outputPath: root.path, imageSequenceName: "night-frames", imageSequencePath: root.path,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        let saved = root.appendingPathComponent("saved/config.json").path
        try config.writeJson(named: saved)

        let result = try star(["--no-use-gpu", "--no-horizon", "--last-frame", "1", "--file-log-level", "info", saved],
                              home: root)

        XCTAssertEqual(result.status, 0, result.out + result.err)
        XCTAssertTrue(result.out.contains("sequence in \(root.path)/night-frames"), result.out)
        XCTAssertFalse(result.out.contains("config.json/"), result.out)
        let logs = try FileManager.default.contentsOfDirectory(atPath: documents.path)
        XCTAssertTrue(logs.contains { $0.contains("night-frames") }, "\(logs)")
    }
}
#endif
