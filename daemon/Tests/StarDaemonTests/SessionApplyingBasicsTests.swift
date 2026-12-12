import XCTest
import Foundation
import StarCore
import StarDaemonMessages
@testable import stard

/// Clean method, detection type, horizon detection and the tripod setting are explicit-presence in the proto:
/// absent keeps the session's value, and at open means StarCore's default.
final class SessionApplyingBasicsTests: XCTestCase {

    private func baseConfig() -> Config {
        Config(outputPath: "/tmp/out", imageSequenceName: "seq", imageSequencePath: "/tmp", writeOutlierGroupFiles: false, writeFramePreviewFiles: false, writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
    }

    func testAnAbsentDetectionTypeIsStrongAtOpen() async throws {
        let applied = Session.applyingBasics(Star_V1_Config(), to: baseConfig())
        XCTAssertEqual(applied.detectionType, .strong)
        XCTAssertEqual(applied.cleanMethod, .automatic(false))

        // And through a real open, with a config that only sets the output path.
        let stard = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/stard").path
        guard FileManager.default.fileExists(atPath: stard) else { throw XCTSkip("stard not built") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-basics-\(UUID().uuidString)").path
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
        hello.clientVersion = "applying-basics-tests"
        let _: Star_V1_HelloResponse = try await daemon.call(method: "Daemon.Hello", request: hello)
        var req = Star_V1_OpenSequenceRequest()
        req.sequenceDir = "\(scratch)/seq"
        req.initialConfig.outputPath = "\(scratch)/out"
        let info: Star_V1_SessionInfo = try await daemon.call(method: "Session.OpenSequence", request: req)
        XCTAssertEqual(info.config.detectionType, .detectionStrong)
        XCTAssertEqual(info.config.cleanMethod, .cleanAutomatic)
    }

    func testAbsentBasicsKeepTheSessionsValues() {
        var config = baseConfig()
        config.cleanMethod = .selective
        config.detectionType = .excessive
        config.horizonDetectionEnabled = false
        config.tripodHeadWasMoving = true
        let applied = Session.applying(Star_V1_Config(), to: config)
        XCTAssertEqual(applied.cleanMethod, .selective)
        XCTAssertEqual(applied.detectionType, .excessive)
        XCTAssertFalse(applied.horizonDetectionEnabled)
        XCTAssertTrue(applied.tripodHeadWasMoving)
    }

    func testPresentZeroValuesAreApplied() {
        var config = baseConfig()
        config.cleanMethod = .selective
        config.detectionType = .excessive
        config.horizonDetectionEnabled = true
        config.tripodHeadWasMoving = true
        var proto = Star_V1_Config()
        proto.cleanMethod = .cleanAutomatic
        proto.detectionType = .detectionMild
        proto.horizonDetectionEnabled = false
        proto.tripodHeadWasMoving = false
        let applied = Session.applying(proto, to: config)
        XCTAssertEqual(applied.cleanMethod, .automatic(false))
        XCTAssertEqual(applied.detectionType, .mild)
        XCTAssertFalse(applied.horizonDetectionEnabled)
        XCTAssertFalse(applied.tripodHeadWasMoving)
    }
}
