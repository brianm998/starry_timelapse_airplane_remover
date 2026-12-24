import XCTest
@testable import StarCore
import StarCppBridge

/// `borderBrightness(of:)` must stay inside the frame and must return a finite value.
final class BorderBrightnessTests: XCTestCase {

    private let width = 10
    private let height = 8

    /// A 16-bit RGB image whose every component at (x, y) is `level(x, y)`.
    private func image(_ level: (Int, Int) -> UInt16) -> PixelatedImage {
        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<3 { pixels[(y * width + x) * 3 + c] = level(x, y) }
            }
        }
        return pixels.withUnsafeMutableBytes { ptr in
            PixelatedImage(mat: MatWrapper(
              width: width, height: height,
              cvType: 18, // CV_16UC3
              bytesPerRow: width * 6,
              data: ptr.baseAddress!,
              takeOwnership: false
            ).clone()!)!
        }
    }

    private func group(_ points: [(Int, Int)]) -> Set<SortablePixel> {
        Set(points.map { SortablePixel(x: $0.0, y: $0.1, value: .sixteenBit(0)) })
    }

    /// The right edge used to read pixel (0, y + 1) as a neighbour.  Here that pixel is
    /// bright and every real neighbour is dim, so a wrapped read adds a brighter one.
    func testTheRightEdgeDoesNotWrapToTheNextRow() {
        let img = image { x, y in (x == 0 && y == 6) ? 60000 : 1000 }
        let value = img.borderBrightness(of: group([(width - 1, 5)]))
        // every in-image neighbour is dim: nothing brighter, so the ratio is 0
        XCTAssertEqual(value, 0)
    }

    /// Off the bottom edge used to read as 0, i.e. as dimmer neighbours.
    func testTheBottomEdgeIsNotCountedAsDimmer() {
        let img = image { x, y in (x == 4 && y == height - 1) ? 1000 : 30000 }
        let value = img.borderBrightness(of: group([(4, height - 1)]))
        // the only in-image neighbours are brighter, none dimmer
        XCTAssertEqual(value, PixelatedImage.borderBrightnessNoDimmerNeighbour)
    }

    func testNoDimmerNeighbourIsFiniteAndAboveEveryForestThreshold() {
        let img = image { x, y in (x == 4 && y == 4) ? 1000 : 30000 }
        let value = img.borderBrightness(of: group([(4, 4)]))
        XCTAssertEqual(value, PixelatedImage.borderBrightnessNoDimmerNeighbour)
        XCTAssertTrue(value.isFinite)
        XCTAssertGreaterThan(value, 412.26)
    }

    func testAGroupWithNoCountedNeighbourIsNotNaN() {
        // the whole image is the group: nothing outside it is counted
        var all: [(Int, Int)] = []
        for y in 0..<height { for x in 0..<width { all.append((x, y)) } }
        let img = image { _, _ in 1000 }
        let value = img.borderBrightness(of: group(all))
        XCTAssertEqual(value, PixelatedImage.borderBrightnessNoDimmerNeighbour)
    }
}
