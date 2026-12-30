import XCTest
import Foundation
@testable import StarCppBridge

/// Streaming merges in several processes may share a scratch directory, so a merge must not
/// touch a file another one could have made.
final class MergeScratchTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MergeScratchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ImageCache.setLoader { MatWrapper.load(fromFilename: $0) }
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func frame() -> MatWrapper {
        let width = 64, height = 48
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height)
        data.initialize(repeating: 1000, count: width * height)
        return MatWrapper(width: width, height: height,
                          cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 1),
                          bytesPerRow: width * 2,
                          data: UnsafeMutableRawPointer(data),
                          takeOwnership: true)
    }

    func testStreamingMergesLeaveOtherProcessesScratchFilesAlone() throws {
        let neighbours = (1...2).map { index in
            let path = scratch.appendingPathComponent("n\(index).tiff").path
            frame().write(to: path)
            return path
        }
        // The names without a process id, over every batch number this process could have reached.
        let sentinel = Data("another process".utf8)
        let sentinels = (0..<1000).flatMap { batch in
            (0..<2).map { "star_merge_\(batch)_\($0).raw" }
        }
        for name in sentinels {
            try sentinel.write(to: scratch.appendingPathComponent(name))
        }

        XCTAssertNotNil(try ImageAligner.medianMergeImage(
          frame(), withFilenames: neighbours, outlierThreshold: 1.2, includeAll: false,
          scratchDir: scratch.path, streamingThresholdBytes: 1, useGPU: false))

        let identity = MatWrapper(homographyValues: [1, 0, 0, 0, 1, 0, 0, 0, 1])!
        XCTAssertNotNil(try ImageAligner.alignAndMedianMerge(
          baseImage: frame(),
          baseFrameIndex: 0,
          neighbors: neighbours.enumerated().map {
              AlignmentNeighborInfo(filename: $0.element, maskFilename: nil,
                                    keypoints: nil, frameIndex: Int32($0.offset + 1))
          },
          homography: [1: identity, 2: identity],
          outlierThreshold: 1.2,
          includeAll: false,
          scratchDir: scratch.path,
          streamingThresholdBytes: 1,
          useGPU: false))

        let changed = sentinels.filter {
            (try? Data(contentsOf: scratch.appendingPathComponent($0))) != sentinel
        }
        XCTAssertEqual(changed.count, 0, "overwritten or removed: \(changed.prefix(8))")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: scratch.path)),
                       Set(sentinels + ["n1.tiff", "n2.tiff"]))
    }
}
