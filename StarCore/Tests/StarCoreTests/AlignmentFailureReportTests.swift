import XCTest
@testable import StarCore

/// A frame whose keypoint detection fails is named in the run's errors, with the reason, and
/// is not detected a second time by the homography step.
final class AlignmentFailureReportTests: FrameHarnessTestCase {

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [String] = []
        func set(_ e: [String]) { lock.lock(); errors = e; lock.unlock() }
        var value: [String] { lock.lock(); defer { lock.unlock() }; return errors }
    }

    func testAnUndecodableFrameGivesOneErrorPerFailedStepAndOneDetectionAttempt() async throws {
        let h = try await FrameHarness.make(frameCount: 3, width: 640, height: 480,
                                            staticStars: true, named: "undecodable")
        harness = h
        await h.updateConfig {
            $0.useGPUForMerge = false      // the GPU median merge crashes this machine
            $0.horizonDetectionEnabled = false
        }
        try Data("not an image".utf8).write(
          to: h.sequenceDir.appendingPathComponent("frame_001.tiff"))

        let builder = FrameGraphBuilder()
        await builder.set(configManager: h.configManager)
        let collected = Collected()
        let done = expectation(description: "graph completed")
        await builder.build(frames: h.frames,
                            closure: { errors in collected.set(errors); done.fulfill() },
                            errorClosure: { _ in })
        await fulfillment(of: [done], timeout: 300)

        let errors = collected.value
        let detection = errors.filter { $0.hasPrefix("frame 1: star keypoint detection failed: ") }
        let alignment = errors.filter { $0.hasPrefix("frame 1: star alignment failed: ") }
        XCTAssertEqual(detection.count, 1, "\(errors)")
        XCTAssertEqual(alignment.count, 1, "\(errors)")

        let attempts = await h.frames[1].detectionAttempts()
        XCTAssertEqual(attempts, 1)
    }
}
