import XCTest
import StarCppBridge
@testable import StarCore

/// A GPU that gives up mid-run is said once, not once a frame. No GPU work.
final class GPUMergeFailureWarningTests: XCTestCase {

    private final class Delivered: @unchecked Sendable {
        private let lock = NSLock()
        private var warnings: [StarWarning] = []
        func add(_ warning: StarWarning) { lock.withLock { warnings.append(warning) } }
        var all: [StarWarning] { lock.withLock { warnings } }
    }

    func testOneWarningIsPostedHoweverManyFramesFail() async throws {
        let delivered = Delivered()
        await StarWarnings.shared.reset()
        // no dedup window, so it is the GPU layer that has to say it only once
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set { delivered.add($0) }
        StarWarning.installGPUMergeFailureWarning()
        GPUMergeRun.start()

        for _ in 0..<20 { GPUOps.turnMergeOff(because: "a test") }
        for _ in 0..<200 where delivered.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))

        GPUMergeRun.start()
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.setMinimumInterval(30)
        await StarWarnings.shared.reset()

        XCTAssertEqual(delivered.all.map(\.kind), [.gpuMergeFailed])
        XCTAssertEqual(delivered.all.first?.severity, .warning)
        XCTAssertEqual(delivered.all.first?.message, localized("warning.gpu_merge_failed.message"))
    }
}
