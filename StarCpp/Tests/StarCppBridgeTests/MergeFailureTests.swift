import XCTest
import Foundation
@testable import StarCppBridge

/// A merge that broke has to throw, so the frame fails and a resume retries it.  Only a merge
/// with nothing to merge may answer nil, which the caller turns into "keep the original".
final class MergeFailureTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MergeFailureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Big enough that three of them pass a 1MB streaming threshold.
    private func frame() -> MatWrapper {
        let width = 640, height = 480
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        data.initialize(repeating: 1000, count: width * height)
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                          bytesPerRow: width * 2,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    private func neighbourFiles() -> [String] {
        (1...2).map { index in
            let path = scratch.appendingPathComponent("n\(index).tiff").path
            frame().write(to: path)
            return path
        }
    }

    /// A scratch directory under a regular file: nothing can be created in it.
    private func unwritableScratchDir() throws -> String {
        let file = scratch.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: file)
        return file.appendingPathComponent("scratch").path
    }

    private var identity: MatWrapper {
        MatWrapper(homographyValues: [1, 0, 0, 0, 1, 0, 0, 0, 1])!
    }

    private func alignedMerge(_ files: [String],
                              homography: [Int: MatWrapper],
                              scratchDir: String? = nil,
                              thresholdBytes: Int64 = 0)
      throws -> (merged: MatWrapper, warpCount: Int)?
    {
        try ImageAligner.alignAndMedianMerge(
          baseImage: frame(),
          baseFrameIndex: 0,
          neighbors: files.enumerated().map {
              AlignmentNeighborInfo(filename: $0.element, maskFilename: nil,
                                    keypoints: nil, frameIndex: Int32($0.offset + 1))
          },
          homography: homography,
          outlierThreshold: 1.2,
          includeAll: false,
          scratchDir: scratchDir,
          streamingThresholdBytes: thresholdBytes,
          useGPU: false)
    }

    func testAnAlignedMergeWithAnUnwritableScratchDirThrows() throws {
        let files = neighbourFiles()
        let dir = try unwritableScratchDir()
        XCTAssertThrowsError(try alignedMerge(files, homography: [1: identity, 2: identity],
                                              scratchDir: dir, thresholdBytes: 1)) {
            XCTAssertTrue($0 is MergeFailure, "\($0)")
        }
    }

    func testAnAlignedMergeWithNoHomographiesHasNothingToMerge() throws {
        XCTAssertNil(try alignedMerge(neighbourFiles(), homography: [:]))
        XCTAssertNil(try alignedMerge([], homography: [:]))
    }

    func testAnAlignedMergeOfMissingNeighboursHasNothingToMerge() throws {
        let missing = [scratch.appendingPathComponent("gone.tiff").path]
        XCTAssertNil(try alignedMerge(missing, homography: [1: identity]))
    }

    func testAnAlignedMergeOfUnreadableNeighboursThrows() throws {
        let path = scratch.appendingPathComponent("broken.tiff").path
        try Data("not an image".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try alignedMerge([path], homography: [1: identity]))
        XCTAssertThrowsError(try ImageAligner.medianMergeImage(
          frame(), withFilenames: [path], outlierThreshold: 1.2, includeAll: false, useGPU: false))
    }

    func testAPlainMergeWithAnUnwritableScratchDirThrows() throws {
        let files = neighbourFiles()
        let dir = try unwritableScratchDir()
        XCTAssertThrowsError(try ImageAligner.medianMergeImage(
          frame(), withFilenames: files, outlierThreshold: 1.2, includeAll: false,
          scratchDir: dir, streamingThresholdBytes: 1, useGPU: false))
    }

    func testAPlainMergeOfMissingSourcesHasNothingToMerge() throws {
        let missing = [scratch.appendingPathComponent("gone.tiff").path]
        for threshold: Int64 in [0, 1] {
            XCTAssertNil(try ImageAligner.medianMergeImage(
              frame(), withFilenames: missing, outlierThreshold: 1.2, includeAll: false,
              scratchDir: scratch.path, streamingThresholdBytes: threshold, useGPU: false))
        }
    }
}
