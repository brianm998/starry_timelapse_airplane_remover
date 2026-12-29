import ArgumentParser
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import StarCore
@testable import star

/// The cli's video input and output options: `--frame-format` for a video input, `--render-video` and `--video-path` for
/// the output video.  The encode and decode themselves are covered by the Gherkin video features.
final class VideoOptionsTests: XCTestCase {

    func testFrameFormatSpellings() {
        XCTAssertEqual(FrameDecodeFormat(argument: "tiff16"), .tiff16)
        XCTAssertEqual(FrameDecodeFormat(argument: "TIFF8"), .tiff8)
        XCTAssertEqual(FrameDecodeFormat(argument: "jpeg"), .jpeg)
        XCTAssertEqual(FrameDecodeFormat(argument: "jpeg:95"), FrameDecodeFormat(kind: .jpeg, jpegQuality: 95))
    }

    func testFrameFormatRejectsWhatItCannotMean() {
        for bad in ["", "png", "jpeg:", "jpeg:0", "jpeg:101", "jpeg:high", "tiff16:80", "jpeg:80:1"] {
            XCTAssertNil(FrameDecodeFormat(argument: bad), "`\(bad)` must not parse")
        }
    }

    func testParsesTheVideoOptions() throws {
        // isVideoFile needs the input to exist, so the video input is a real (empty) file
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VideoOptionsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.mp4")
        XCTAssertTrue(FileManager.default.createFile(atPath: input.path, contents: Data()))
        let cli = try StarCli.parse(["--frame-format", "jpeg:90", "--render-video", "--video-path", "/tmp/x.mov", input.path])
        XCTAssertEqual(cli.frameFormat, FrameDecodeFormat(kind: .jpeg, jpegQuality: 90))
        XCTAssertTrue(cli.renderVideo)
        XCTAssertEqual(cli.videoPath, "/tmp/x.mov")
    }

    func testDefaultsAreOff() throws {
        let cli = try StarCli.parse(["seq"])
        XCTAssertNil(cli.frameFormat)
        XCTAssertFalse(cli.renderVideo)
        XCTAssertNil(cli.videoPath)
    }

    func testVideoPathNeedsRenderVideo() {
        XCTAssertThrowsError(try StarCli.parse(["--video-path", "/tmp/x.mov", "seq"]))
    }

    func testFrameFormatNeedsAVideoInput() {
        // a directory is not a video
        XCTAssertThrowsError(try StarCli.parse(["--frame-format", "tiff8", NSTemporaryDirectory()]))
    }

    func testVideoFileDetection() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VideoOptionsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = dir.appendingPathComponent("a.MP4"), jpg = dir.appendingPathComponent("a.jpg")
        FileManager.default.createFile(atPath: mp4.path, contents: Data())
        FileManager.default.createFile(atPath: jpg.path, contents: Data())
        XCTAssertTrue(isVideoFile(path: mp4.path))
        XCTAssertFalse(isVideoFile(path: jpg.path))
        XCTAssertFalse(isVideoFile(path: dir.path), "a directory named like a video is a sequence")
        XCTAssertFalse(isVideoFile(path: dir.appendingPathComponent("missing.mp4").path))
    }
}

#if canImport(Darwin) || canImport(Glibc)
extension VideoOptionsTests {
    private func runDownload(html: Bool, verify: (URL, Int32, String) throws -> Void) throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg/ffprobe unavailable")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var body = Data("<html>Not a video</html>".utf8)
        if !html {
            let source = root.appendingPathComponent("fixture.mp4")
            let make = Process()
            make.executableURL = URL(fileURLWithPath: ToolPaths.ffmpeg)
            make.arguments = ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=10",
                              "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p", source.path]
            try make.run()
            make.waitUntilExit()
            XCTAssertEqual(make.terminationStatus, 0)
            body = try Data(contentsOf: source)
        }
        let server = try DownloadStubServer(body: body, contentType: html ? "text/html" : "video/mp4")
        defer { server.stop() }
        let process = Process()
        #if os(macOS)
        let products = Bundle(for: VideoOptionsTests.self).bundleURL.deletingLastPathComponent()
        #else
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        process.executableURL = products.appendingPathComponent("star")
        let downloads = root.appendingPathComponent("downloads")
        process.arguments = ["--language", "en", "--no-use-gpu", "--keep-temp-files", "--no-horizon",
                             "--last-frame", "1", "--no-extract-in-background", "--download-allow-loopback-http",
                             "--download-to", downloads.path, server.base + "/clip.mp4"]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        let log = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try verify(downloads, process.terminationStatus, log)
    }

    func testAStoppedDownloadStubServerLeavesTheNextOneAlone() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var stopped: [DownloadStubServer] = []
        for round in 0..<300 {
            let old = try DownloadStubServer(body: Data("old".utf8), contentType: "text/plain")
            old.stop()
            stopped.append(old)
            let next = try DownloadStubServer(body: Data("next".utf8), contentType: "text/plain")
            defer { next.stop() }
            var answers: [String] = []
            for _ in 0..<4 {
                let request = URLRequest(url: try XCTUnwrap(URL(string: next.base + "/x")), timeoutInterval: 10)
                let data = try? await session.data(for: request).0
                answers.append(String(decoding: data ?? Data(), as: UTF8.self))
            }
            XCTAssertEqual(answers, Array(repeating: "next", count: 4), "round \(round)")
            if answers != Array(repeating: "next", count: 4) { break }
        }
    }

    func testURLInputDownloadsThenProcesses() throws {
        try runDownload(html: false) { downloads, status, log in
            XCTAssertEqual(status, 0, log)
            let video = downloads.appendingPathComponent("clip.mp4")
            XCTAssertTrue(FileManager.default.fileExists(atPath: video.path), log)
            let files = try FileManager.default.subpathsOfDirectory(atPath: downloads.path)
            let path = try XCTUnwrap(files.first { $0.hasSuffix("/config.json") }, log)
            let data = try Data(contentsOf: downloads.appendingPathComponent(path))
            let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(config["sourceVideoPath"] as? String, video.path)
            let folder = try XCTUnwrap(config["imageSequenceDirname"] as? String)
            XCTAssertTrue(files.contains { $0.hasPrefix(folder + "/") && $0.hasSuffix(".tiff") })
        }
    }

    func testURLInputWebPageFails() throws {
        try runDownload(html: true) { downloads, status, log in
            XCTAssertNotEqual(status, 0)
            XCTAssertTrue(log.contains(localized("error.download_web_page")), log)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
        }
    }
}
#endif
