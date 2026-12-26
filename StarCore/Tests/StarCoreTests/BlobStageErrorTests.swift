import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// An unsupported image depth in the blob stage must fail the frame, not end the process: these
/// sites used to `fatalError` inside functions that already throw.
final class BlobStageErrorTests: FrameHarnessTestCase {

    private static func thirtyTwoBitImage(width: Int, height: Int) -> PixelatedImage {
        // the bridge only builds a single channel 32 bit (float) mat
        let components = 1
        let data = UnsafeMutablePointer<Float>.allocate(capacity: width * height * components)
        data.initialize(repeating: 1000, count: width * height * components)
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 32,
                                                       componentsPerPixel: Int32(components)),
                             bytesPerRow: width * components * 4,
                             data: UnsafeMutableRawPointer(data),
                             takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    func testThirtyTwoBitSubtractionImageThrows() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "blob32")
        harness = h
        try h.plantImage(Self.thirtyTwoBitImage(width: 128, height: 96), ofType: .subtraction)

        let processor = MildBlobProcessor()
        processor.frame = h.frame

        do {
            _ = try await processor.setup()
            XCTFail("a 32 bit subtraction image must throw, not be rescaled and used")
        } catch {
            let message = "\(error)"
            XCTAssertTrue(message.contains("frame 0"), message)
            XCTAssertTrue(message.contains("32 bit"), message)
        }
    }

    /// A custom intensity outside 16 bits is refused by both processors that take one, not converted and trapped on.
    func testAnIntensityOutOfRangeIsRefused() {
        let finder = BlobFinder.Args(minPixelIntensity: 100, startContrastSize: 1, endContrastSize: 2,
                                     startMinContrast: 1, endMinContrast: 2)
        let remover = SmallBlobRemover.Args()
        for value in [70_000, -1] {
            XCTAssertNil(finder.intUpdate(for: .minPixelIntensity, value: value), "\(value)")
            XCTAssertNil(remover.intUpdate(for: .intensityFloor, value: value), "\(value)")
        }
        for value in [0, 65_535] {
            XCTAssertEqual(finder.intUpdate(for: .minPixelIntensity, value: value)?.value(for: .minPixelIntensity), Double(value))
            XCTAssertEqual(remover.intUpdate(for: .intensityFloor, value: value)?.value(for: .intensityFloor), Double(value))
        }
    }

    func testMissingFrameThrows() async throws {
        let processor = MildBlobProcessor()
        do {
            _ = try await processor.setup()
            XCTFail("setup without a frame must throw")
        } catch {
            XCTAssertTrue("\(error)".contains("frame"), "\(error)")
        }
    }
}
