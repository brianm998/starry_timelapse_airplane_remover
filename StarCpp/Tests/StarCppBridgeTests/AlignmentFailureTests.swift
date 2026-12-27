import XCTest
import Foundation
@testable import StarCppBridge

/// A detection or fit that failed has to throw the C++ side's reason, so it reaches the user.
final class AlignmentFailureTests: XCTestCase {

    private func findFeatures(_ image: MatWrapper) throws -> OCVFeatureSet {
        try ImageAligner.findFeatures(baseImage: image, frameIndex: 0,
                                      matchMethod: .knnLowes, mask: nil,
                                      alignmentType: .sky, maxKeypoints: 100,
                                      writeDebugImages: false,
                                      groundHorizonExtension: 100, skyHorizonExtension: 0,
                                      baseImageDilateSize: 20, baseImageThresholdValue: 100)
    }

    private func image(width: Int, height: Int) -> MatWrapper {
        var pixels = [UInt8](repeating: 1, count: width * height)
        return pixels.withUnsafeMutableBytes { raw in
            MatWrapper(width: width, height: height, cvType: 0 /* CV_8UC1 */, bytesPerRow: width,
                       data: raw.baseAddress!, takeOwnership: true)
        }
    }

    private func assertFailure(_ reason: String, _ error: any Error,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual((error as? AlignmentFailure)?.reason, reason, "\(error)",
                       file: file, line: line)
    }

    func testDetectionOnAnEmptyImageThrowsTheCppReason() throws {
        // cropping away every row is how the C side makes a real empty mat
        let empty = try XCTUnwrap(image(width: 4, height: 4).bottomCrop(4))
        XCTAssertThrowsError(try findFeatures(empty)) { assertFailure("empty base image", $0) }
    }

    func testAGroundFitForAZeroSizeFrameThrowsTheCppReason() throws {
        let features = try findFeatures(image(width: 64, height: 64))
        XCTAssertThrowsError(
          try ImageAligner.computeHomography(
            baseKeypoints: features, frameIndex: 0,
            neighbors: [AlignmentNeighborInfo(filename: "neighbor", maskFilename: nil,
                                              keypoints: features, frameIndex: 1)],
            matchMethod: .knnLowes, alignmentType: .earth, maxKeypoints: 100,
            writeDebugImages: false, imageWidth: 0, imageHeight: 0,
            handler: { _, _, _, _ in })
        ) { assertFailure("ground alignment needs the frame size", $0) }
    }

    func testAFitWithNoNeighboursHasNothingToDo() throws {
        let features = try findFeatures(image(width: 64, height: 64))
        XCTAssertNil(try ImageAligner.computeHomography(
          baseKeypoints: features, frameIndex: 0, neighbors: [],
          matchMethod: .knnLowes, alignmentType: .sky, maxKeypoints: 100,
          writeDebugImages: false, imageWidth: 64, imageHeight: 64,
          handler: { _, _, _, _ in }))
    }
}
