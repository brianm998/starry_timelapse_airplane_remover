import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import StarCore
import StarDaemonMessages
import SwiftProtobuf

#if canImport(Darwin) || canImport(Glibc)
final class DownloadVideoHandlerTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var folder: String { root.appendingPathComponent("downloads").path }
    private var server: VideoDownloadStubServer!
    private var daemon: DaemonProcess!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        server = try VideoDownloadStubServer()
        var env = ProcessInfo.processInfo.environment
        env["STARD_DOWNLOAD_ALLOW_LOOPBACK_HTTP"] = "1"
        daemon = try DaemonProcess(binaryPath: DaemonIntegrationTests.stardPath, scratchDir: root.path,
                                   environment: env, idleTimeout: 15)
    }

    override func tearDown() {
        daemon?.terminate()
        server?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func request(_ url: String) -> Star_V1_DownloadVideoRequest {
        var request = Star_V1_DownloadVideoRequest()
        request.url = url
        request.destinationFolder = folder
        return request
    }

    private func download(_ url: String) async throws -> [Star_V1_DownloadVideoProgress] {
        let result = try await daemon.stream(method: "Session.DownloadVideo", request: request(url))
        XCTAssertNil(result.failure)
        return try result.items.map { try Star_V1_DownloadVideoProgress(serializedBytes: $0) }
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

    func testDownloadsToFolder() async throws {
        try XCTSkipUnless(ToolPaths.isAvailable, "ffmpeg/ffprobe unavailable")
        let source = root.appendingPathComponent("source.mp4")
        let make = Process()
        make.executableURL = URL(fileURLWithPath: ToolPaths.ffmpeg)
        make.arguments = ["-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5",
                          "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p", source.path]
        try make.run()
        make.waitUntilExit()
        XCTAssertEqual(make.terminationStatus, 0)
        let video = try Data(contentsOf: source)
        server.set("/clip.mp4", .response(status: 200, headers: ["Content-Type": "video/mp4"], body: video))
        let items = try await download(server.base + "/clip.mp4")
        guard case .done(let path) = items.last?.kind else { return XCTFail("missing saved path") }
        XCTAssertEqual(path, folder + "/clip.mp4")
        XCTAssertTrue(isVideoFile(path: path))
        let updates = items.dropLast()
        XCTAssertFalse(updates.isEmpty)
        for item in updates {
            guard case .progress(let bytes) = item.kind else { return XCTFail("expected byte progress") }
            XCTAssertTrue(bytes.totalKnown)
            XCTAssertEqual(bytes.total, UInt64(video.count))
        }
        XCTAssertEqual(updates.last?.progress.received, UInt64(video.count))
    }

    func testRefusals() async throws {
        server.set("/page", .response(status: 200, headers: ["Content-Type": "text/html"], body: Data()))
        for (url, message) in [
            ("https://www.youtube.com/watch?v=123", VideoDownloadRefusal.youTube.errorDescription),
            (server.base + "/page", VideoDownloadError.webPage(vimeo: false).errorDescription)
        ] {
            let items = try await download(url)
            XCTAssertEqual(items.count, 1)
            guard case .refused(let reason) = items.last?.kind else { return XCTFail("missing refusal") }
            XCTAssertEqual(reason, message)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), [])
        }
    }

    func testCancelLeavesNothing() async throws {
        server.set("/slow", .slow(headers: ["Content-Type": "video/mp4"], body: Data(count: 1_000_000)))
        var call = Star_V1_Envelope()
        call.id = 42
        call.kind = .request
        call.method = "Session.DownloadVideo"
        call.payload = try request(server.base + "/slow").serializedData()
        try daemon.writeRawFrame(call.serializedData())

        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder) }
        for _ in 0..<250 {
            if try files().contains(where: { $0.hasSuffix(".partial") }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(try files().contains(where: { $0.hasSuffix(".partial") }))
        var cancel = Star_V1_Envelope()
        cancel.id = call.id
        cancel.kind = .cancel
        try daemon.writeRawFrame(cancel.serializedData())
        for _ in 0..<150 {
            if try files().isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(try files(), [])
        XCTAssertFalse(daemon.hasTerminated)
    }
}
#endif
