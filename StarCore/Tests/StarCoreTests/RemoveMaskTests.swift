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

    // MARK: - the row kernels against the per-pixel loops they replaced

    private static func random16(width: Int, height: Int, components: Int, seed: UInt64) -> PixelatedImage {
        let count = width * height * components
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        var state = seed
        for i in 0 ..< count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            data[i] = UInt16(truncatingIfNeeded: state >> 33)
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: Int32(components)),
                             bytesPerRow: width * components * 2,
                             data: UnsafeMutableRawPointer(data), takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private func copy(of image: PixelatedImage) throws -> ImageBuffer<UInt16> {
        guard case .sixteenBit(let pixels) = image.imageData else { throw "not a 16 bit image" }
        return ImageBuffer<UInt16>(pointer: pixels, width: image.width, height: image.height,
                                   components: image.componentsPerPixel)
    }

    /// The mask loop as `computeRemovalMask` had it.
    private func oldMask(_ pixelSets: [Set<SortablePixel>], _ removeMask: RemoveMask,
                         width: Int, height: Int) -> (RemovalAlphaLevels, [UInt8])
    {
        var alphaLevels = RemovalAlphaLevels(mask: removeMask, pixelCount: width*height)
        let maskLevels = removeMask.pixels.map { alphaLevels.level(of: $0) }
        var alphaYAxis = [UInt8](repeating: 0, count: height)
        for pixels in pixelSets {
            for pixel in pixels {
                let maskStartX = pixel.x - removeMask.center
                let maskStartY = pixel.y - removeMask.center
                for maskY in 0..<removeMask.size {
                    let frameY = maskY + maskStartY
                    if frameY < 0 || frameY >= height { continue }
                    for maskX in 0..<removeMask.size {
                        let frameX = maskX + maskStartX
                        if frameX >= 0, frameX < width,
                           alphaLevels.raise(frameY*width+frameX, to: maskLevels[maskY*removeMask.size+maskX])
                        {
                            alphaYAxis[frameY] = 0xFF
                        }
                    }
                }
            }
        }
        return (alphaLevels, alphaYAxis)
    }

    /// The blend loop and `updatePixel` as they were.
    private func oldBlend(_ alphaLevels: RemovalAlphaLevels, _ alphaYAxis: [UInt8], image: PixelatedImage,
                          source: PixelatedImage, components: Int, data: ImageBuffer<UInt16>) throws
    {
        let output = data.pointer
        for y in 0 ..< image.height {
            if alphaYAxis[y] == 0 { continue }
            for x in 0 ..< image.width {
                var alpha = alphaLevels[y*image.width+x]
                if alpha > 0 {
                    if alpha > 1 { alpha = 1 }
                    var over = try source.readPixel(atX: x, andY: y)
                    let op = try image.readPixel(atX: x, andY: y)
                    if alpha < 1 { over = Pixel(merging: over, with: op, atAlpha: alpha) }
                    let offset = (y * image.bytesPerRow/2) + (x * image.bytesPerPixel/2)
                    if components == 1 {
                        output[offset] = over.red
                    } else if components >= 3 {
                        output[offset] = over.red
                        output[offset+1] = over.green
                        output[offset+2] = over.blue
                        if components == 4 { output[offset+3] = 0xFFFF }
                    }
                }
            }
        }
    }

    func testTheRowKernelsMatchThePerPixelLoops() throws {
        let width = 97, height = 61
        var pixelSets: [Set<SortablePixel>] = []
        // every corner and edge, overlapping neighbours, and some outside the frame altogether
        for (x, y) in [(0, 0), (96, 0), (0, 60), (96, 60), (48, 0), (0, 30), (40, 30), (42, 31), (-20, 5), (120, 70)] {
            var set: Set<SortablePixel> = []
            for i in 0 ..< 12 { set.insert(SortablePixel(x: x + i % 4, y: y + i % 3 - 1, value: .sixteenBit(1))) }
            pixelSets.append(set)
        }

        // source components as the image's, and one source narrower than its image
        for (components, sourceComponents) in [(1, 1), (3, 3), (4, 4), (3, 1)] {
            for (wall, radius) in [(2.0, 8.0), (1.5, 4.5), (0.0, 0.0)] {
                let mask = RemoveMask(innerWallSize: wall, radius: radius)
                let label = "\(components) from \(sourceComponents) channels, mask (\(wall), \(radius))"
                let (oldLevels, oldRows) = oldMask(pixelSets, mask, width: width, height: height)
                let (levels, rows) = RemovalKernel.buildMask(pixelSets: pixelSets, mask: mask,
                                                             width: width, height: height)
                XCTAssertEqual(levels.indices, oldLevels.indices, label)
                XCTAssertEqual(levels.table, oldLevels.table, label)
                XCTAssertEqual(rows, oldRows, label)

                let image = Self.random16(width: width, height: height, components: components, seed: 7)
                let source = Self.random16(width: width, height: height, components: sourceComponents, seed: 99)
                let expected = try copy(of: image)
                try oldBlend(oldLevels, oldRows, image: image, source: source,
                             components: components, data: expected)
                let actual = try copy(of: image)
                try RemovalKernel.blend(levels: levels, rows: rows, width: width, height: height,
                                        image: image, source: source, components: components, data: actual)
                let count = width * height * components
                XCTAssertEqual(Array(UnsafeBufferPointer(start: actual.pointer, count: count)),
                               Array(UnsafeBufferPointer(start: expected.pointer, count: count)), label)
                XCTAssertNotEqual(Array(UnsafeBufferPointer(start: actual.pointer, count: count)),
                                  Array(UnsafeBufferPointer(start: try copy(of: image).pointer, count: count)),
                                  "nothing was blended: \(label)")
            }
        }
    }
}
