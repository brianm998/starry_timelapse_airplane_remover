import XCTest
@testable import StarCore

#if canImport(Darwin) || canImport(Glibc)

final class VideoDownloadTests: XCTestCase {

    private var scratch = ""
    private var server: VideoDownloadStubServer!
    private var video = Data()

    private static let noSpaceCheck: @Sendable (String) -> UInt64? = { _ in UInt64.max }
    private static let notVimeo: @Sendable (String?) -> Bool = { _ in false }

    override func setUpWithError() throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg/ffprobe not available")
        scratch = NSTemporaryDirectory() + "VideoDownloadTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let source = scratch + "/source.mp4"
        _ = try shellOut(to: ToolPaths.ffmpeg, arguments: [
            "-v", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5", "-t", "1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", source])
        video = try Data(contentsOf: URL(fileURLWithPath: source))
        server = try VideoDownloadStubServer()
    }

    override func tearDown() {
        server?.stop()
        if !scratch.isEmpty { try? FileManager.default.removeItem(atPath: scratch) }
    }

    private var out: String { scratch + "/out" }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: out)) ?? []).sorted()
    }

    private func fetch(_ path: String, space: @escaping @Sendable (String) -> UInt64? = noSpaceCheck,
                       vimeo: @escaping @Sendable (String?) -> Bool = notVimeo,
                       progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws -> String {
        try await VideoDownload.download(
          from: server.base + path, toDirectory: out, allowLoopbackHTTP: true,
          freeSpace: space, isVimeoHost: vimeo, progress: progress)
    }

    private func expect(_ error: VideoDownloadError, path: String, file: StaticString = #filePath,
                        line: UInt = #line, vimeo: @escaping @Sendable (String?) -> Bool = notVimeo) async {
        do {
            _ = try await fetch(path, vimeo: vimeo)
            XCTFail("expected \(error)", file: file, line: line)
        } catch let thrown as VideoDownloadError {
            XCTAssertEqual(thrown, error, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
        XCTAssertEqual(files(), [], file: file, line: line)
    }

    func testDownloadsNamedVideo() async throws {
        server.set("/get", .response(status: 200, headers: [
            "Content-Type": "video/mp4",
            "Content-Disposition": "attachment; filename=\"night sky.mp4\""], body: video))
        let path = try await fetch("/get")
        XCTAssertEqual(path, out + "/night_sky.mp4")
        XCTAssertTrue(isVideoFile(path: path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), video)
        XCTAssertEqual(files(), ["night_sky.mp4"])
    }

    func testExtensionFromProbe() async throws {
        server.set("/v", .response(status: 200, headers: ["Content-Type": "application/octet-stream"],
                                   body: video))
        let path = try await fetch("/v")
        XCTAssertEqual(path, out + "/v.mp4")
        XCTAssertEqual(files(), ["v.mp4"])
    }

    func testWebPageRefused() async throws {
        server.set("/page", .response(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"],
                                      body: Data("<html></html>".utf8)))
        await expect(.webPage(vimeo: false), path: "/page")
        await expect(.webPage(vimeo: true), path: "/page", vimeo: { _ in true })
        for error in [VideoDownloadError.webPage(vimeo: true), .webPage(vimeo: false)] {
            XCTAssertFalse(error.errorDescription?.isEmpty ?? true)
        }
    }

    func testStatusAndRedirects() async throws {
        await expect(.httpStatus(404), path: "/missing")
        for index in 0...11 { server.set("/r\(index)", .redirect(to: "/r\(index + 1)")) }
        server.set("/r12", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: video))
        await expect(.tooManyRedirects, path: "/r0")
        // ten redirects is allowed
        server.set("/ok0", .redirect(to: "/ok1"))
        for index in 1..<10 { server.set("/ok\(index)", .redirect(to: "/ok\(index + 1)")) }
        server.set("/ok10", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: video))
        let path = try await fetch("/ok0")
        XCTAssertTrue(path.hasSuffix(".mp4"))
        // plain http that is not on loopback
        server.set("/plain", .redirect(to: "http://example.com/video.mp4"))
        do {
            _ = try await fetch("/plain")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertTrue(error is VideoDownloadError)
        }
        XCTAssertEqual(files(), [path.components(separatedBy: "/").last!])
    }

    func testDroppedConnectionCleansUp() async throws {
        server.set("/drop", .truncated(headers: ["Content-Type": "video/mp4"], body: video,
                                       sent: video.count / 2))
        do {
            _ = try await fetch("/drop")
            XCTFail("expected a failure")
        } catch let error as VideoDownloadError {
            XCTAssertTrue(error == .incomplete || { if case .network = error { return true }; return false }(),
                          "\(error)")
        }
        XCTAssertEqual(files(), [])
    }

    func testCancelDeletesPartial() async throws {
        server.set("/slow", .slow(headers: ["Content-Type": "video/mp4"],
                                  body: Data(count: 1_000_000)))
        let url = server.base + "/slow"
        let directory = out
        let started = Date()
        let task = startCancellableDownload(url: url, directory: directory)
        // wait for the first bytes to be on disk
        for _ in 0..<100 where !files().contains(where: { $0.hasSuffix(".partial") }) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(files().contains(where: { $0.hasSuffix(".partial") }))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(files(), [])
    }

    func testNotEnoughSpace() async throws {
        server.set("/big", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: video))
        let available = UInt64(1_000_000)
        do {
            _ = try await fetch("/big", space: { _ in available })
            XCTFail("expected a refusal")
        } catch let error as VideoDownloadError {
            XCTAssertEqual(error, .notEnoughSpace(
              needed: Int64(video.count) + 256 * 1024 * 1024, available: Int64(available)))
        }
        XCTAssertEqual(files(), [])
    }

    func testNotAVideoDeleted() async throws {
        var noise = Data(count: 20_000)
        for index in noise.indices { noise[index] = UInt8.random(in: 0...255) }
        server.set("/noise", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: noise))
        await expect(.notAVideo, path: "/noise")
    }

    func testProgress() async throws {
        server.set("/p", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: video))
        let seen = ProgressLog()
        _ = try await fetch("/p", progress: { received, total in seen.add(received, total) })
        let values = seen.values
        XCTAssertFalse(values.isEmpty)
        XCTAssertEqual(values.map(\.0), values.map(\.0).sorted())
        XCTAssertEqual(values.last?.0, Int64(video.count))
        XCTAssertEqual(values.last?.1, Int64(video.count))
    }
}

/// Starts the cancel test's download in its own task. It is built here, in a nonisolated free
/// function that captures only Sendable strings, and not inside the test method: Swift 6's
/// region-based isolation checker rejects a `Task` closure formed in a non-Sendable
/// `XCTestCase`'s async method ("task-isolated value ... passed as a strongly transferred
/// parameter" on Linux, "pattern that the region based isolation checker does not understand"
/// on macOS 15).
private func startCancellableDownload(url: String, directory: String) -> Task<String, Error> {
    Task {
        try await VideoDownload.download(
          from: url, toDirectory: directory, allowLoopbackHTTP: true,
          freeSpace: { _ in UInt64.max }, isVimeoHost: { _ in false }, progress: { _, _ in })
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [(Int64, Int64?)] = []
    func add(_ received: Int64, _ total: Int64?) { lock.lock(); _values.append((received, total)); lock.unlock() }
    var values: [(Int64, Int64?)] { lock.lock(); defer { lock.unlock() }; return _values }
}

#endif
