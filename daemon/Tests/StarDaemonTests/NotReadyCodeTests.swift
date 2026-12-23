import XCTest
import Foundation
import StarDaemonMessages
@testable import stard

/// What has not been made yet is answered with `StdioTransport.notReadyCode`: clients show nothing for that code and
/// report every other error, so a real failure answered with it would look like an empty frame.
final class NotReadyCodeTests: XCTestCase {

    func testOutliersThatWereNeverFoundAreNotReady() async throws {
        let stard = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/stard").path
        guard FileManager.default.fileExists(atPath: stard) else { throw XCTSkip("stard not built") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-not-ready-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: "\(scratch)/seq", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        for i in 0..<2 {
            var bytes = Data("P6\n32 24\n65535\n".utf8)
            bytes.append(Data(repeating: UInt8(10 + i), count: 32 * 24 * 6))
            try bytes.write(to: URL(fileURLWithPath: "\(scratch)/seq/frame_00\(i).ppm"))
        }
        let daemon = try DaemonProcess(binaryPath: stard, scratchDir: scratch)
        defer { daemon.terminate() }
        var hello = Star_V1_HelloRequest()
        hello.clientVersion = "not-ready-tests"
        let _: Star_V1_HelloResponse = try await daemon.call(method: "Daemon.Hello", request: hello)
        var open = Star_V1_OpenSequenceRequest()
        open.sequenceDir = "\(scratch)/seq"
        open.initialConfig.outputPath = "\(scratch)/out"
        let info: Star_V1_SessionInfo = try await daemon.call(method: "Session.OpenSequence", request: open)

        var ref = Star_V1_FrameRef()
        ref.sessionID = info.sessionID
        // `rawCall` takes the request id itself; high ones stay clear of those `call` counts up from 1.
        for (id, method) in zip(UInt64(1000)..., ["Outlier.List", "Frame.GetOutlierLabelImage", "Frame.GetOutlierTrashImage"]) {
            let reply = await daemon.rawCall(id: id, method: method, payload: try ref.serializedData())
            guard case .error(let message, let code) = reply else { XCTFail("\(method): \(reply)"); continue }
            XCTAssertEqual(code, StdioTransport.notReadyCode, "\(method): \(message)")
        }
    }
}
