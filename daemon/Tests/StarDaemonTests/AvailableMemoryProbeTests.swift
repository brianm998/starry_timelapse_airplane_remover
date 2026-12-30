import Foundation
import XCTest
import StarCore

/// The memory gate's live probe. It is StarCore's, tested here as well because the Windows CI
/// job runs the daemon's tests and not StarCore's.
final class AvailableMemoryProbeTests: XCTestCase {

    func testTheLiveProbeReportsAvailableMemory() {
        let available = MemoryMonitor.RealityProbe.live.systemAvailable()
        XCTAssertGreaterThan(available, 0)
        // Not on Linux: in a memory-limited container MemAvailable is the host's.
        #if !os(Linux)
        XCTAssertLessThanOrEqual(available, UInt64(ProcessInfo.processInfo.physicalMemory))
        #endif
    }
}
