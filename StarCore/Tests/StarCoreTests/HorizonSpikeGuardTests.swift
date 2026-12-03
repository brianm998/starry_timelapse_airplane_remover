import XCTest
@testable import StarCore

final class HorizonSpikeGuardTests: XCTestCase {
    func testDashedExcursionsFlattened() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in stride(from: 800, to: 1400, by: 40) { for i in 0..<15 { line[x + i] = 900 } }
        let out = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 2000)
        for x in 800..<1400 { XCTAssertLessThanOrEqual(abs(out[x]! - 1000), 40) }
    }

    func testCliffAndNilsKept() {
        var line: [Int?] = Array(repeating: 1000, count: 1600)
        for x in 800..<1600 { line[x] = 700 }
        line[100] = nil
        let out = CombinedHorizonDetector.suppressSpikes(line, imageWidth: 1600, imageHeight: 2000)
        XCTAssertNil(out[100])
        XCTAssertEqual(out[1200], 700)
        XCTAssertEqual(out[400], 1000)
    }
}
