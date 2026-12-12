import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// `RemoveMask` always removes at least the outlier pixel itself (its centre is 1), and negative or
/// non-finite paint-border settings are treated as 0 instead of trapping or giving an all-zero mask.
final class RemoveMaskTests: FrameHarnessTestCase {

    func testZeroBorderStillRemovesTheCentrePixel() {
        let mask = RemoveMask(innerWallSize: 0, radius: 0)
        XCTAssertEqual(mask.center, 1)
        XCTAssertEqual(mask.size, 3)
        for (i, v) in mask.pixels.enumerated() {
            XCTAssertEqual(v, i == mask.center * mask.size + mask.center ? 1 : 0, "pixel \(i)")
        }
    }

    /// The loop as it was before the centre was forced to 1.
    private func oldPixels(innerWallSize: Double, radius: Double) -> [Double] {
        let center = Int(radius + 1)
        let size = 1 + 2 * center
        var out = [Double](repeating: 0, count: size * size)
        let fadeSize = radius - innerWallSize
        for x in 0..<size {
            for y in 0..<size {
                let xd = Double(x - center), yd = Double(y - center)
                let d = sqrt(xd * xd + yd * yd)
                var v = 0.0
                if d < innerWallSize { v = 1 }
                else if d < radius { v = (fadeSize - (d - innerWallSize)) / fadeSize }
                out[y * size + x] = v
            }
        }
        return out
    }

    func testDefaultsAreUnchanged() {
        for (w, r) in [(2.0, 8.0), (0.0, 3.0), (1.5, 9.0)] {
            let mask = RemoveMask(innerWallSize: w, radius: r)
            XCTAssertEqual(mask.pixels, oldPixels(innerWallSize: w, radius: r), "(\(w), \(r))")
            XCTAssertEqual(mask.center, Int(r + 1))
        }
    }

    func testAZeroBorderRemovalPaintsTheGroupPixels() async throws {
        let width = 128, height = 96
        let h = try await FrameHarness.make(frameCount: 1, width: width, height: height,
                                            named: "removemask-zero-border")
        harness = h
        await h.updateConfig {
            $0.outlierGroupPaintBorderPixels = 0
            $0.outlierGroupPaintBorderInnerWallPixels = 0
        }
        let frame = h.frame
        let outlier = await frame.outlierProcessor
        await outlier.initializeEmptyOutlierGroups()
        let maybeGroups = await outlier.getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)

        let x = 40, y = 30, size = 4
        let bounds = BoundingBox(min: Coord(x: x, y: y), max: Coord(x: x + size - 1, y: y + size - 1))
        var pixelSet: Set<SortablePixel> = []
        for ly in 0..<size { for lx in 0..<size {
            pixelSet.insert(SortablePixel(x: x + lx, y: y + ly, value: .sixteenBit(1000)))
        } }
        let g = OutlierGroup(id: 1, size: UInt(size * size), brightness: 1000, bounds: bounds,
                             frameIndex: 0, imageWidth: Double(width), imageHeight: Double(height),
                             pixels: [UInt16](repeating: 1000, count: size * size), pixelSet: pixelSet)
        await groups.add(g)
        _ = await g.shouldRemove(.userSelected(true))

        let (shouldRemove, alpha, _) = try await frame.computeRemovalMask()
        XCTAssertTrue(shouldRemove)
        for p in pixelSet {
            XCTAssertEqual(alpha[p.y * width + p.x], 1, "pixel \(p.x),\(p.y)")
        }
        XCTAssertEqual(alpha[(y - 3) * width + x], 0)
    }

    // Last: before the fix a negative radius trapped.
    func testNegativeAndNaNSettingsActLikeZero() {
        let zero = RemoveMask(innerWallSize: 0, radius: 0)
        for (w, r) in [(-1.0, -5.0), (Double.nan, Double.nan)] {
            let m = RemoveMask(innerWallSize: w, radius: r)
            XCTAssertEqual(m.pixels, zero.pixels)
            XCTAssertEqual(m.size, zero.size)
            XCTAssertEqual(m.center, zero.center)
        }
        let two = RemoveMask(innerWallSize: 2, radius: 0)
        let m = RemoveMask(innerWallSize: 2, radius: -3)
        XCTAssertEqual(m.pixels, two.pixels)
        XCTAssertEqual(m.size, two.size)
        XCTAssertEqual(m.center, two.center)
    }
}
