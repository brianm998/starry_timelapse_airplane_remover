import XCTest
import Foundation
@testable import StarCppBridge

/// `pib_subtract_image`, the subtraction outlier detection reads: one channel, holding the grey
/// images' original minus reference, except at clearly coloured pixels, which hold the largest
/// colour channel's difference.
final class ColouredSubtractionTests: XCTestCase {

    private func make(channels: Int, pixels: [UInt16]) -> MatWrapper {
        let width = pixels.count / channels
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: pixels.count)
        defer { data.deallocate() }
        for (i, v) in pixels.enumerated() { data[i] = v }
        return MatWrapper(width: width, height: 1,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                    componentsPerPixel: Int32(channels)),
                          bytesPerRow: pixels.count * MemoryLayout<UInt16>.size,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func read(_ mat: MatWrapper) -> [UInt16] {
        guard let base = mat.dataPtr else { return [] }
        let row = base.assumingMemoryBound(to: UInt16.self)
        return (0..<(mat.cols * mat.channels)).map { row[$0] }
    }

    private let sky: UInt16 = 2000

    /// The subtraction of `lights` added to a flat sky, among enough unlit pixels for the
    /// frame to read as quiet.
    private func subtraction(_ lights: [[UInt16]], noise: [UInt16] = [0, 0, 0]) throws -> [UInt16] {
        let dark = 4 * lights.count
        let reference = [UInt16](repeating: sky, count: (lights.count + dark) * 3)
        var original = lights.flatMap { $0.map { sky + $0 } }
        for _ in 0..<dark { original += noise.map { sky + $0 } }
        let out = try XCTUnwrap(PixelatedImageBridge.subtractImage(
            make(channels: 3, pixels: reference),
            fromImage: make(channels: 3, pixels: original)))
        XCTAssertEqual(out.channels, 1)
        XCTAssertEqual(out.bitsPerComponent, 16)
        return Array(read(out).prefix(lights.count))
    }

    /// A light of the same strength in any one channel (blue, green, red in stored order), or in
    /// all of them, gives that strength.
    func testEveryColourOfLightGivesItsOwnStrength() throws {
        XCTAssertEqual(try subtraction([[10000, 0, 0], [0, 10000, 0], [0, 0, 10000],
                                        [10000, 10000, 10000]]),
                       [10000, 10000, 10000, 10000])
    }

    /// A tinted light, or a coloured one that is faint, is what a grey subtraction gives.
    /// The grey weights are 0.114, 0.587 and 0.299 in stored order.
    func testOtherPixelsKeepTheirGreyDifference() throws {
        let out = try subtraction([[8000, 9000, 10000], [0, 0, 5900], [0, 2000, 10000],
                                   [4000, 10000, 0]])
        XCTAssertEqual(Double(out[0]), 0.114 * 8000 + 0.587 * 9000 + 0.299 * 10000, accuracy: 1)
        XCTAssertEqual(Double(out[1]), 0.299 * 5900, accuracy: 1)
        // red with a fifth as much green, and green with more than a third as much blue
        XCTAssertEqual(Double(out[2]), 0.587 * 2000 + 0.299 * 10000, accuracy: 1)
        XCTAssertEqual(Double(out[3]), 0.114 * 4000 + 0.587 * 10000, accuracy: 1)
    }

    /// Where the channels differ from noise this much, a channel needs more to count as colour.
    func testANoisyFrameNeedsAStrongerColour() throws {
        let out = try subtraction([[0, 0, 10000], [0, 0, 14000]], noise: [2000, 0, 0])
        XCTAssertEqual(Double(out[0]), 0.299 * 10000, accuracy: 1)
        XCTAssertEqual(out[1], 14000)
    }

    func testGreyImagesPassThrough() throws {
        let out = try XCTUnwrap(PixelatedImageBridge.subtractImage(
            make(channels: 1, pixels: [100, 900]),
            fromImage: make(channels: 1, pixels: [700, 100])))
        XCTAssertEqual(out.channels, 1)
        XCTAssertEqual(read(out), [600, 0])
    }
}
