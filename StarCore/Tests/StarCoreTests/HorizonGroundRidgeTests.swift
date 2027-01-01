import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// `HorizonGroundRidge`: the horizon found from the ground up over black ground (decision 4726).
final class HorizonGroundRidgeTests: XCTestCase {

    private let width = 400
    private let height = 300

    private func ridgeRow(_ x: Int) -> Int { 260 + Int((4 * sin(Double(x) / 40)).rounded()) }

    /// Black ground under a dim glow strip, a dark cloud band above it, bright sky above that.
    private func level(_ x: Int, _ y: Int) -> Float {
        if y >= ridgeRow(x) { return 0 }
        if y >= 235 { return 0.02 }
        if y >= 180 { return 0.003 }
        return 0.3
    }

    private func plane(_ value: (Int, Int) -> Float) -> [Float] {
        (0..<(width * height)).map { value($0 % width, $0 / width) }
    }

    private func estimate(_ value: (Int, Int) -> Float) -> [Int]? {
        HorizonGroundRidge.estimate(luminance: plane(value), width: width, height: height)
    }

    private func meanError(_ line: [Int?]) -> Double {
        let errors = line.enumerated().compactMap { x, y in y.map { Double(abs($0 - ridgeRow(x))) } }
        return errors.reduce(0, +) / Double(max(1, errors.count))
    }

    func testFindsTheDimRidgeUnderTheClouds() throws {
        let line = try XCTUnwrap(estimate(level))
        XCTAssertEqual(line.count, width)
        XCTAssertLessThan(meanError(line), 1.5)
    }

    func testALampOnTheGroundDoesNotMoveTheRidge() throws {
        let line = try XCTUnwrap(estimate { x, y in
            (196..<199).contains(x) && (275..<285).contains(y) ? 0.8 : self.level(x, y)
        })
        XCTAssertLessThan(meanError(line), 1.5)
    }

    func testDeclinesOverLitGround() {
        XCTAssertNil(estimate { x, y in y >= self.ridgeRow(x) ? 0.1 : self.level(x, y) })
    }

    func testDeclinesWhenOnePartOfTheBottomIsLit() {
        XCTAssertNil(estimate { x, y in x < 40 && y >= 280 ? 0.2 : self.level(x, y) })
    }

    func testDeclinesOnAFeaturelessFrame() {
        XCTAssertNil(estimate { _, _ in 0 })
    }

    func testDeclinesWhenTheRidgeIsBroken() {
        XCTAssertNil(estimate { x, y in y < ((x / 40) % 2 == 0 ? 260 : 200) ? 0.1 : 0 })
    }

    func testDeclinesWhenTheRidgeIsHighInTheFrame() {
        XCTAssertNil(estimate { _, y in y < 90 ? 0.1 : 0 })
    }

    func testASeedFarAboveTheRidgeIsLoweredAndAGapFilled() {
        let ridge = [Int](repeating: 260, count: 10)
        var seed = [Int?](repeating: 150, count: 10)
        seed[3] = nil
        seed[4] = 255
        seed[5] = 280
        let lowered = HorizonGroundRidge.loweredSeed(seed, ridge: ridge, imageHeight: height)
        XCTAssertEqual(lowered, [260, 260, 260, 260, 255, 280, 260, 260, 260, 260])
    }

    func testAFewDisagreeingColumnsLeaveTheSeedAlone() {
        let ridge = [Int](repeating: 260, count: 100)
        var seed = [Int?](repeating: 258, count: 100)
        for x in 0..<5 { seed[x] = 150 }
        seed[9] = nil
        XCTAssertEqual(HorizonGroundRidge.loweredSeed(seed, ridge: ridge, imageHeight: height), seed)
    }

    func testASeedBelowTheRidgeIsNeverMovedUp() {
        let ridge = [Int](repeating: 200, count: 10)
        let seed = [Int?](repeating: 280, count: 10)
        XCTAssertEqual(HorizonGroundRidge.loweredSeed(seed, ridge: ridge, imageHeight: height), seed)
    }

    func testTheLineIsHeldOnOrBelowTheRidge() {
        XCTAssertEqual(HorizonGroundRidge.held([100, 300, nil], onOrBelow: [260, 260, 260]), [260, 300, nil])
    }

    private func image() throws -> PixelatedImage {
        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        for (i, value) in plane(level).enumerated() {
            for c in 0..<3 { pixels[i * 3 + c] = UInt16(value * 65535) }
        }
        let mat = pixels.withUnsafeMutableBytes { raw in
            raw.baseAddress.map {
                MatWrapper(width: width, height: height,
                           cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                           bytesPerRow: width * 6, data: $0, takeOwnership: true)
            }
        }
        return try XCTUnwrap(PixelatedImage(mat: try XCTUnwrap(mat)))
    }

    /// The per-frame detector lands on the ridge; without the per-frame rules (the temporal
    /// detector's guess) the same frame is answered on the clouds.
    func testDetectPutsTheLineOnTheRidgeNotTheClouds() async throws {
        let frame = try image()
        let mask = try await CombinedHorizonDetector.detect(image: frame)
        let line = CombinedHorizonDetector.extractHorizonY(from: mask.image)
        XCTAssertLessThan(meanError(line), 5)

        var params = CombinedHorizonDetector.Params()
        params.chainStairSteps = false
        let other = try await CombinedHorizonDetector.detect(image: frame, params: params)
        XCTAssertGreaterThan(meanError(CombinedHorizonDetector.extractHorizonY(from: other.image)), 20)
    }
}
