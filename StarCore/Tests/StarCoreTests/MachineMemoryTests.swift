import XCTest
@testable import StarCore

/// `STAR_MEMORY_LIMIT_MB` and what reads it.  Every size is passed in, so nothing here
/// depends on the machine running it or on its environment.
final class MachineMemoryTests: XCTestCase {

    private let gb: UInt64 = 1024 * 1024 * 1024

    private func budget(_ limitMB: String?, physicalGB: UInt64 = 256) -> UInt64 {
        MachineMemory.budgetBytes(physical: physicalGB * gb, limitMB: limitMB)
    }

    func testACapBelowTheMachineIsTheCap() {
        XCTAssertEqual(budget("16384"), 16 * gb)
    }

    func testACapAboveTheMachineIsTheMachine() {
        XCTAssertEqual(budget("16384", physicalGB: 8), 8 * gb)
    }

    func testNoCapIsTheMachine() {
        XCTAssertEqual(budget(nil), 256 * gb)
    }

    func testAnUnusableCapIsIgnored() {
        for text in ["", "0", "-1", "16GB", "1.5", " 16384", "lots",
                     "99999999999999999999", String(UInt64.max)] {
            XCTAssertEqual(budget(text), 256 * gb, "'\(text)'")
        }
    }

    /// The ledger's structural budget and its floor both come from the figure it is given.
    func testTheMonitorBudgetsAgainstTheCappedFigure() async {
        let m = MemoryMonitor(physicalMemory: budget("16384"))
        // Nothing is known about the machine, so the admission budget is the structural one.
        await m.setRealityProbe(.init(processFootprint: { 0 }, systemAvailable: { 0 }))
        await m.configure(budgetFraction: 0.5)
        let admission = await m.snapshot().admissionBudgetBytes
        XCTAssertEqual(admission, 8 * gb)
        let stats = await m.stats()
        XCTAssertTrue(stats.contains("floor=2048MB"), stats)
    }

    /// Fewer keypoint ops at once under the cap, from the same settings.
    func testTheKeypointLimitFollowsTheCappedFigure() {
        var c = Config()
        c.imageWidth = 6000
        c.imageHeight = 4000
        c.imageBytesPerPixel = 6
        c.imageBitsPerComponent = 16
        c.resourceProfile = .custom
        c.numberOfFramesToProcessConcurrently = 36
        c.useGPUForSIFT = false
        c.useGPUForAKAZE = false

        let whole = c.keypointConcurrency(physicalMemory: budget(nil))
        let capped = c.keypointConcurrency(physicalMemory: budget("16384"))
        XCTAssertEqual(capped.budget, UInt64(Double(16 * gb) * c.effectiveMemoryFraction))
        XCTAssertLessThan(capped.limit, whole.limit)
        XCTAssertEqual(capped.binding, "memory budget")
    }
}
