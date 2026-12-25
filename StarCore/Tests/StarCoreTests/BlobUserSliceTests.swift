import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// The razor step of blob detection, and the state a shared processor must not keep between frames.
final class BlobUserSliceTests: FrameHarnessTestCase {

    private static let width = 128
    private static let height = 96

    private static var findAndSlice: [BlobProcessingType] { [
      .findBlobs(.init(minPixelIntensity: 1000, startContrastSize: 1, endContrastSize: 2,
                       startMinContrast: 40, endMinContrast: 40)),
      .applyUserSlices
    ] }

    /// A black 16 bit subtraction image with a three row bright bar for each rectangle.
    private static func subtraction(bars: [BoundingBox]) -> PixelatedImage {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        data.initialize(repeating: 0, count: width * height)
        for bar in bars {
            for y in bar.min.y...bar.max.y {
                for x in bar.min.x...bar.max.x { data[y * width + x] = 30_000 }
            }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                             bytesPerRow: width * 2,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private static func box(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> BoundingBox {
        BoundingBox(min: Coord(x: x0, y: y0), max: Coord(x: x1, y: y1))
    }

    /// The boxes of `blobs`, ordered left to right then top to bottom.
    private static func boxes(of blobs: [Int32:Blob]) async -> [BoundingBox] {
        var ret: [BoundingBox] = []
        for blob in blobs.values { ret.append(await blob.boundingBox()) }
        return ret.sorted { ($0.min.x, $0.min.y) < ($1.min.x, $1.min.y) }
    }

    func testConcurrentFramesOnTheSharedCustomProcessorUseTheirOwnSlices() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "sharedSlices")
        harness = h
        let bar = Self.box(10, 20, 100, 22)
        // frame 0 is cut near the left end, frame 1 near the right
        let slices = [Self.box(0, 10, 30, 40), Self.box(80, 10, 127, 40)]
        for index in 0..<2 {
            try h.plantImage(Self.subtraction(bars: [bar]), ofType: .subtraction, frameIndex: index)
            await h.frames[index].outlierProcessor.setUserSlices([slices[index]])
        }

        let oldSteps = customBlobProcessor.steps
        defer { customBlobProcessor.steps = oldSteps }
        customBlobProcessor.steps = Self.findAndSlice

        let (firstFrame, secondFrame) = (h.frames[0], h.frames[1])
        async let first = customBlobProcessor.process(frame: firstFrame)
        async let second = customBlobProcessor.process(frame: secondFrame)
        let results = try await [first, second]

        let expected = [[Self.box(10, 20, 30, 22), Self.box(31, 20, 100, 22)],
                        [Self.box(10, 20, 79, 22), Self.box(80, 20, 100, 22)]]
        for index in 0..<2 {
            let found = await Self.boxes(of: results[index])
            XCTAssertEqual(found, expected[index], "frame \(index)")
            for blob in results[index].values {
                let frameIndex = await blob.frameIndex
                XCTAssertEqual(frameIndex, index)
            }
        }
    }

    func testASliceOverTwoBlobsCutsEachOnItsOwn() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "twoBlobs")
        harness = h
        try h.plantImage(Self.subtraction(bars: [Self.box(10, 20, 60, 22), Self.box(10, 50, 60, 52)]),
                         ofType: .subtraction)
        await h.frame.outlierProcessor.setUserSlices([Self.box(0, 10, 30, 60)])

        let processor = MildBlobProcessor()
        processor.steps = Self.findAndSlice
        let blobs = try await processor.process(frame: h.frame)

        let found = await Self.boxes(of: blobs)
        XCTAssertEqual(found, [Self.box(10, 20, 30, 22), Self.box(10, 50, 30, 52),
                               Self.box(31, 20, 60, 22), Self.box(31, 50, 60, 52)])
    }

    func testASliceCoveringABlobLeavesNoEmptyOne() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "wholeBlob")
        harness = h
        try h.plantImage(Self.subtraction(bars: [Self.box(10, 20, 60, 22)]), ofType: .subtraction)
        await h.frame.outlierProcessor.setUserSlices([Self.box(0, 10, 100, 40)])

        let processor = MildBlobProcessor()
        processor.steps = Self.findAndSlice
        let blobs = try await processor.process(frame: h.frame)

        XCTAssertEqual(blobs.count, 1)
        for (id, blob) in blobs {
            XCTAssertEqual(id, blob.id)
            let size = await blob.size()
            XCTAssertEqual(size, 51 * 3)
        }
    }

    func testRemovingAndAbsorbingPixelsForgetsTheCachedBoundingBox() async {
        let left = SortablePixel(x: 1, y: 1, value: .sixteenBit(10))
        let right = SortablePixel(x: 9, y: 1, value: .sixteenBit(30))
        let blob = Blob([left, right], id: 1, frameIndex: 0)

        func expect(_ x: Int, _ intensity: UInt16, line: UInt = #line) async {
            let box = await blob.boundingBox()
            let brightest = await blob.maxIntensity()
            XCTAssertEqual(box.max.x, x, line: line)
            XCTAssertEqual(brightest, intensity, line: line)
        }

        await expect(9, 30)
        await blob.remove(pixel: right)
        await expect(1, 10)
        await blob.absorb([right])
        await expect(9, 30)
        await blob.remove(pixels: [right])
        await expect(1, 10)
        await blob.absorb(Set([right]))
        await expect(9, 30)
    }
}
