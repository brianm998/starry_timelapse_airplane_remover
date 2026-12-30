import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// Blob detection's pixel values are given for a frame 6000 pixels on the long side, and scale
/// with the frame: lengths by the factor, pixel counts by its square.
final class FrameScaledDetectionTests: FrameHarnessTestCase {

    private static var presets: [(String, AbstractBlobProcessor)] { [
      ("mild", MildBlobProcessor()),
      ("strong", StrongBlobProcessor()),
      ("stronger", StrongerBlobProcessor()),
      ("excessive", ExcessiveBlobProcessor()),
    ] }

    private func scaled(_ processor: AbstractBlobProcessor,
                        _ width: Double,
                        _ height: Double) -> [BlobProcessingType] {
        processor.steps.map { $0.scaled(by: FrameScale(width: width, height: height)) }
    }

    // MARK: - at the reference size nothing changes

    func testAtTheReferenceSizeEveryPresetRunsItsOwnSteps() {
        for (name, processor) in Self.presets {
            XCTAssertEqual(scaled(processor, 6000, 4000), processor.steps, name)
            XCTAssertEqual(scaled(processor, 4000, 6000), processor.steps, "\(name) portrait")
        }
        let reference = FrameScale(width: 6000, height: 4000)
        XCTAssertEqual(reference.length(50.0), 50.0)
        XCTAssertEqual(reference.length(Blob.lineBand), 4.0)
    }

    func testAtTheReferenceSizeTheSmallGroupFloorIsUnchanged() {
        for y in 0...4000 {
            let centerY = Double(y)/4000
            XCTAssertEqual(FrameOutlierProcessor.smallTrashFloor(30, centerY: centerY,
                                                                 width: 6000, height: 4000),
                           Int(30.0*(1.0 - centerY)), "row \(y)")
        }
    }

    // MARK: - at other sizes

    func testAtASmallerSizeLengthsAndAreasShrink() {
        // factor 0.70667, its square 0.49938
        XCTAssertEqual(scaled(StrongBlobProcessor(), 4240, 2832), [
          .findBlobs(.init(minPixelIntensity: 6000, startContrastSize: 5, endContrastSize: 100,
                           startMinContrast: 70, endMinContrast: 40)),
          .save(.blobs),
          .frameState(.filter1),
          .houghLineMatrixBlobConnector(.init(elementWidth: 424, elementHeight: 283,
                                              overlapPercent: 20, maxHoughLines: 2000,
                                              sideIterationPixels: 4,
                                              maxBlobDistance: 30.0*(4240.0/6000))),
          .frameState(.filter2),
          .linearBlobConnector(.init(scanSize: 7, blobsSmallerThan: 3396, blobsLargerThan: 10,
                                     lineBorder: 11, minLineScore: 35.0*(4240.0/6000),
                                     adjecentPixelsOnIteration: 4, maxBlobsProcessed: 400)),
          .frameState(.filter3),
          .frameState(.filter4),
          .compactBlobIds,
          .frameState(.filter5),
          .blobLineTrim(.init(minBlobSize: 20, minLineLength: 30.0*(4240.0/6000),
                              trimAmount: 9.0*(4240.0/6000))),
          .frameState(.filter6),
          .smallBlobRemover(.init(minBlobSize: 5, intensityFloor: 5000)),
          .frameState(.filter7),
          .compactBlobIds,
          .applyUserSlices,
        ])
        XCTAssertEqual(FrameOutlierProcessor.smallTrashFloor(30, centerY: 0,
                                                             width: 4240, height: 2832), 14)
    }

    func testAtALargerSizeLengthsDoubleAndAreasQuadruple() {
        let steps = scaled(StrongBlobProcessor(), 12000, 8000)
        XCTAssertEqual(steps[0], .findBlobs(.init(minPixelIntensity: 6000,
                                                  startContrastSize: 40, endContrastSize: 800,
                                                  startMinContrast: 70, endMinContrast: 40)))
        XCTAssertEqual(steps[3], .houghLineMatrixBlobConnector(
                         .init(elementWidth: 1200, elementHeight: 800, overlapPercent: 20,
                               maxHoughLines: 2000, sideIterationPixels: 10, maxBlobDistance: 60)))
        XCTAssertEqual(steps[5], .linearBlobConnector(
                         .init(scanSize: 20, blobsSmallerThan: 27200, blobsLargerThan: 80,
                               lineBorder: 30, minLineScore: 70, adjecentPixelsOnIteration: 10,
                               maxBlobsProcessed: 400)))
        XCTAssertEqual(steps[10], .blobLineTrim(.init(minBlobSize: 160, minLineLength: 60,
                                                      trimAmount: 18)))
        XCTAssertEqual(steps[12], .smallBlobRemover(.init(minBlobSize: 40, intensityFloor: 5000)))
        XCTAssertEqual(FrameOutlierProcessor.smallTrashFloor(30, centerY: 0,
                                                             width: 12000, height: 8000), 120)
    }

    func testATinyFrameTurnsNoLimitOff() {
        let tiny = FrameScale(width: 128, height: 96)
        XCTAssertEqual(tiny.length(10), 1)
        XCTAssertEqual(tiny.area(10), 1)
        XCTAssertEqual(tiny.length(600, atLeast: 16), 16)
        XCTAssertEqual(tiny.length(9, atLeast: 16), 9)
        XCTAssertEqual(tiny.length(9.0), 1)
        XCTAssertEqual(tiny.length(0.5), 0.5)
        XCTAssertEqual(tiny.length(0), 0)
        XCTAssertEqual(tiny.area(0), 0)
        XCTAssertEqual(FrameScale(width: 12000, height: 8000).area(Int.max), Int.max)
    }

    // MARK: - the same picture at two sizes

    private struct Rect {
        let x, y, width, height: Int
    }

    /// Two dashed trails, a small mark and specks, in the pixels of the 3000x200 frame.
    private static var picture: [Rect] {
        var ret: [Rect] = []
        for dash in 0..<6 { ret.append(Rect(x: 200 + dash*44, y: 40 + dash*2, width: 40, height: 3)) }
        for dash in 0..<5 { ret.append(Rect(x: 1800 + dash*46, y: 140 - dash*3, width: 42, height: 3)) }
        // nine pixels: over the small blob floor once scaled (3 at 1x), under the unscaled 10
        ret.append(Rect(x: 1000, y: 100, width: 3, height: 3))
        for k in 0..<20 { ret.append(Rect(x: 60 + k*140, y: 180, width: 1, height: 1)) }
        return ret
    }

    private static func subtraction(times k: Int) -> PixelatedImage {
        let width = 3000*k, height = 200*k
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        data.initialize(repeating: 0, count: width * height)
        for rect in picture {
            for y in rect.y*k..<(rect.y + rect.height)*k {
                for x in rect.x*k..<(rect.x + rect.width)*k { data[y * width + x] = 30_000 }
            }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                             bytesPerRow: width * 2,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    private func boxes(times k: Int) async throws -> [BoundingBox] {
        let h = try await FrameHarness.make(frameCount: 1, width: 3000*k, height: 200*k,
                                            named: "scaled\(k)x")
        defer { h.cleanUp() }
        try h.plantImage(Self.subtraction(times: k), ofType: .subtraction)
        let blobs = try await StrongBlobProcessor().process(frame: h.frame)
        var ret: [BoundingBox] = []
        for blob in blobs.values { ret.append(await blob.boundingBox()) }
        return ret.sorted { ($0.min.x, $0.min.y) < ($1.min.x, $1.min.y) }
    }

    func testATrailGivesTheSameBlobsAtTwiceTheSize() async throws {
        let one = try await boxes(times: 1)
        let two = try await boxes(times: 2)
        XCTAssertEqual(one.count, 3, "the two trails and the mark, without the specks: \(one)")
        XCTAssertEqual(one.count, two.count, "1x \(one) 2x \(two)")
        for (a, b) in zip(one, two) {
            for (small, large) in [(a.min.x, b.min.x), (a.min.y, b.min.y),
                                   (a.max.x, b.max.x), (a.max.y, b.max.y)] {
                XCTAssertLessThanOrEqual(abs(small*2 - large), 8, "1x \(a) 2x \(b)")
            }
        }
    }
}
