import XCTest
import Foundation
@testable import StarCppBridge

/// `pib_subtract_image`, the subtraction outlier detection reads: one channel, holding the
/// largest of the colour channels' original minus reference.
final class MaxChannelSubtractionTests: XCTestCase {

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

    /// A light of the same strength in any one channel, or in all of them, gives that strength.
    func testEveryColourOfLightGivesItsOwnStrength() throws {
        let sky: UInt16 = 2000
        let lit: UInt16 = sky + 10000
        let reference = make(channels: 3, pixels: [UInt16](repeating: sky, count: 12))
        let original = make(channels: 3, pixels: [lit, sky, sky,
                                                  sky, lit, sky,
                                                  sky, sky, lit,
                                                  lit, lit, lit])
        let out = try XCTUnwrap(PixelatedImageBridge.subtractImage(reference, fromImage: original))
        XCTAssertEqual(out.channels, 1)
        XCTAssertEqual(out.bitsPerComponent, 16)
        XCTAssertEqual(read(out), [10000, 10000, 10000, 10000])
    }

    func testADarkerChannelDoesNotCancelABrighterOne() throws {
        let out = try XCTUnwrap(PixelatedImageBridge.subtractImage(
            make(channels: 3, pixels: [5000, 5000, 5000,   5000, 5000, 5000]),
            fromImage: make(channels: 3, pixels: [0, 0, 5300,   0, 100, 200])))
        XCTAssertEqual(read(out), [300, 0])
    }

    func testGreyImagesPassThrough() throws {
        let out = try XCTUnwrap(PixelatedImageBridge.subtractImage(
            make(channels: 1, pixels: [100, 900]),
            fromImage: make(channels: 1, pixels: [700, 100])))
        XCTAssertEqual(out.channels, 1)
        XCTAssertEqual(read(out), [600, 0])
    }
}
