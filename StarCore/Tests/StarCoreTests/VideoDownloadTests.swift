import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StarCore

#if canImport(Darwin) || canImport(Glibc)

final class VideoDownloadTests: XCTestCase {

    private var scratch = ""
    private var server: VideoDownloadStubServer!
    private var video = Data()

    private static let noSpaceCheck: @Sendable (String) -> UInt64? = { _ in UInt64.max }
    private static let notVimeo: @Sendable (String?) -> Bool = { _ in false }

    override func setUpWithError() throws {
        scratch = NSTemporaryDirectory() + "VideoDownloadTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        // stands in for the video where a download is refused or stopped before it is probed
        video = Data(count: 20_000)
        server = try VideoDownloadStubServer()
    }

    /// For the tests whose download reaches the probe: makes `video` a real one, or skips where
    /// there is no ffmpeg.  The others run everywhere.
    private func requireVideo() throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg/ffprobe not available")
        let source = scratch + "/source.mp4"
        _ = try shellOut(to: ToolPaths.ffmpeg, arguments: [
            "-v", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5", "-t", "1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", source])
        video = try Data(contentsOf: URL(fileURLWithPath: source))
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

    func testAStoppedStubServerLeavesTheNextOneAlone() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var stopped: [VideoDownloadStubServer] = []
        for round in 0..<300 {
            let old = try VideoDownloadStubServer()
            old.stop()
            stopped.append(old)
            let next = try VideoDownloadStubServer()
            defer { next.stop() }
            for _ in 0..<4 {
                let request = URLRequest(url: try XCTUnwrap(URL(string: next.base + "/x")), timeoutInterval: 10)
                _ = try? await session.data(for: request)
            }
            XCTAssertEqual(next.requests.count, 4, "round \(round)")
            if next.requests.count != 4 { break }
        }
    }

    func testDownloadsNamedVideo() async throws {
        try requireVideo()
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
        try requireVideo()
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
        try requireVideo()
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
        var sawPartial = false
        do {
            // Leaving this scope cancels the async-let child and waits for it to finish.
            async let _ = VideoDownload.download(
              from: url, toDirectory: directory, allowLoopbackHTTP: true,
              freeSpace: Self.noSpaceCheck, isVimeoHost: Self.notVimeo, progress: { _, _ in })
            for _ in 0..<100 where !hasPartialFile(in: directory) {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            sawPartial = hasPartialFile(in: directory)
        }
        XCTAssertTrue(sawPartial)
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

    func testHugeContentLengthIsNotEnoughSpace() async throws {
        // 2^63 - 4096, exact as a Double: Linux Foundation takes the length through one, and a value that rounds up to
        // 2^63 traps inside it.  Still within the space margin of Int64.max, so the sum overflows.
        server.set("/huge", .response(status: 200, headers: [
            "Content-Type": "video/mp4", "Content-Length": "\(Int64.max - 4095)"], body: video))
        do {
            _ = try await fetch("/huge", space: { _ in 1_000_000_000 })
            XCTFail("expected a refusal")
        } catch let error as VideoDownloadError {
            XCTAssertEqual(error, .notEnoughSpace(needed: .max, available: 1_000_000_000))
            XCTAssertFalse(error.errorDescription?.isEmpty ?? true)
        }
        XCTAssertEqual(files(), [])
    }

    func testChunkedBodyStopsWhenSpaceRunsOut() async throws {
        server.set("/chunked", .chunked(headers: ["Content-Type": "video/mp4"],
                                        body: Data(count: 1_000_000), chunk: 10_000))
        let space = ShrinkingSpace()
        do {
            _ = try await VideoDownload.download(
              from: server.base + "/chunked", toDirectory: out, allowLoopbackHTTP: true,
              freeSpace: { _ in space.next() }, isVimeoHost: Self.notVimeo,
              spaceCheckInterval: 1000, progress: { _, _ in })
            XCTFail("expected a refusal")
        } catch let error as VideoDownloadError {
            XCTAssertEqual(error, .notEnoughSpace(needed: 256 * 1024 * 1024, available: 1_000_000))
        }
        XCTAssertEqual(files(), [])
    }

    func testChunkedBodyWithRoomDownloads() async throws {
        try requireVideo()
        server.set("/chunked", .chunked(headers: ["Content-Type": "video/mp4"], body: video, chunk: 500))
        let path = try await VideoDownload.download(
          from: server.base + "/chunked", toDirectory: out, allowLoopbackHTTP: true,
          freeSpace: Self.noSpaceCheck, isVimeoHost: Self.notVimeo,
          spaceCheckInterval: 1000, progress: { _, total in XCTAssertNil(total) })
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), video)
    }

    private func delegate() -> VideoDownload.Delegate {
        VideoDownload.Delegate(directory: scratch, allowLoopbackHTTP: true, freeSpace: Self.noSpaceCheck,
                               isVimeoHost: Self.notVimeo, progress: { _, _ in })
    }

    func testCancelledBeforeStartReturns() async throws {
        let state = delegate()
        state.cancel()
        do {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                XCTAssertFalse(state.start(done))
            }
            XCTFail("expected a cancellation")
        } catch is CancellationError {}

        server.set("/never", .slow(headers: ["Content-Type": "video/mp4"], body: Data(count: 1_000_000)))
        let task = downloadOnceCancelled(from: server.base + "/never", toDirectory: out)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected a cancellation")
        } catch is CancellationError {}
    }

    func testCompletedBeforeStartReturns() async throws {
        let state = delegate()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: server.base)!)
        state.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        do {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                XCTAssertFalse(state.start(done))
            }
            XCTFail("expected the task's error")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
    }

    func testNotAVideoDeleted() async throws {
        try requireVideo()
        var noise = Data(count: 20_000)
        for index in noise.indices { noise[index] = UInt8.random(in: 0...255) }
        server.set("/noise", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: noise))
        await expect(.notAVideo, path: "/noise")
    }

    func testProgress() async throws {
        try requireVideo()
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

/// A download that starts in a task already cancelled.  Outside the test class, so the task's
/// closure holds only the two strings: the Swift on Linux (6.0) rejects one formed in a test method.
private func downloadOnceCancelled(from url: String, toDirectory directory: String) -> Task<String, Error> {
    Task {
        // returns as soon as the task is cancelled, so the download starts already cancelled
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        return try await VideoDownload.download(
          from: url, toDirectory: directory, allowLoopbackHTTP: true,
          freeSpace: { _ in UInt64.max }, isVimeoHost: { _ in false }, progress: { _, _ in })
    }
}

private func hasPartialFile(in directory: String) -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
      .contains(where: { $0.hasSuffix(".partial") })
}

/// Plenty of room the first time it is asked, next to none after that.
private final class ShrinkingSpace: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = false
    func next() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        defer { asked = true }
        return asked ? 1_000_000 : UInt64.max
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [(Int64, Int64?)] = []
    func add(_ received: Int64, _ total: Int64?) { lock.lock(); _values.append((received, total)); lock.unlock() }
    var values: [(Int64, Int64?)] { lock.lock(); defer { lock.unlock() }; return _values }
}

#endif
