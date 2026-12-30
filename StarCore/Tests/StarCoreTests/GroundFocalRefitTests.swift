import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// The ground focal length kept with the earth homographies, and the refit validation makes of
/// the frames that could not calibrate one (see `GroundFocalConsensus`).
final class GroundFocalRefitTests: FrameHarnessTestCase {

    private let width = 480
    private let height = 320
    private let horizon = 200

    /// The same ground in every frame, textured on a 4px lattice, so that every pair of frames
    /// has an identity homography between them.
    private func stillFrame(_ index: Int) -> PixelatedImage {
        let components = 3
        var state: UInt64 = 20261229
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % 24000) + 4000
        }
        let levels = (0..<((width / 4 + 1) * (height / 4 + 1))).map { _ in next() }
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: width * height * components)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt16(y < horizon ? 30000 : levels[y / 4 * (width / 4 + 1) + x / 4])
                for c in 0..<components { data[(y * width + x) * components + c] = value }
            }
        }
        let mat = MatWrapper(width: width, height: height,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                       componentsPerPixel: Int32(components)),
                             bytesPerRow: width * components * 2,
                             data: UnsafeMutableRawPointer(data), takeOwnership: true)
        return PixelatedImage(mat: mat)!
    }

    /// A stored set that says the ground moved `shift` pixels per frame.
    private func row(for frame: FrameAirplaneRemover, shift: Double,
                     focal: GroundFocal?) async -> HomographyResultsCodable {
        let index = frame.frameIndex
        let warps = await frame.getAlignmentFrameIndices().map { neighbor in
            let h: [Double] = [1, 0, shift * Double(neighbor - index), 0, 1, 0, 0, 0, 1]
            return AlignmentWarpInfoCodable(homography: h,
                                            deviation: homographyDeviation(h),
                                            alignmentState: .homographySuccess,
                                            frameIndex: neighbor)
        }
        return HomographyResultsCodable(for: index, with: warps, groundFocal: focal)
    }

    private func validate(_ h: FrameHarness) async throws {
        for frame in h.frames {
            await frame.alignmentProcessor.clearHomographyCache()
            _ = try await frame.loadOrCreateHomography(of: .earthAligned)
        }
        let op = AlignmentValidationOp(frames: h.frames,
                                       configManager: h.configManager,
                                       errorClosure: { XCTFail($0) })
        await op.validateMovingEarthAlignment()
    }

    private func readRow(_ h: FrameHarness, _ index: Int) async throws -> HomographyResultsCodable {
        let db = HomographyDatabase(tempOutputPath: h.config.tempOutputPath)
        let row = try await db.read(frameIndex: index, type: .earth)
        await db.close()
        return try XCTUnwrap(row)
    }

    private func makeHarness() async throws -> FrameHarness {
        try await FrameHarness.make(frameCount: 7, width: width, height: height,
                                    frameWriter: { self.stillFrame($0) },
                                    named: "groundfocal") { config, _ in
            config.useGPUForMerge = false
        }
    }

    func testAFrameThatCouldNotCalibrateIsRefittedAtTheSequencesFocalLength() async throws {
        let h = try await makeHarness()
        harness = h
        for frame in h.frames {
            let index = frame.frameIndex
            _ = try h.plantImage(FrameHarness.flatMask(width: width, height: height, at: horizon),
                                 ofType: .horizon, frameIndex: index)
            _ = try await frame.loadOrCreateEarthFeatures()
            // frame 3's stored set is 30px a frame out, as nothing in the images is
            try await h.configManager.homographyDatabase.write(
              frameIndex: index, type: .earth,
              results: await row(for: frame, shift: index == 3 ? 30 : 0,
                                 focal: GroundFocal(calibrated: index == 3 ? nil : 500)))
        }

        try await validate(h)

        let refitted = try await readRow(h, 3)
        XCTAssertEqual(refitted.groundFocal, GroundFocal(refit: 500))
        for warp in refitted.neighborHomography {
            XCTAssertEqual(try XCTUnwrap(warp.homography)[2], 0, accuracy: 0.5,
                           "the warp to \(warp.frameIndex) was measured from the images")
        }
        let calibrated = try await readRow(h, 2)
        XCTAssertEqual(calibrated.groundFocal, GroundFocal(calibrated: 500))

        // a resumed run reads the record back and has nothing left to refit
        try await validate(h)
        let again = try await readRow(h, 3)
        XCTAssertEqual(again.groundFocal, GroundFocal(refit: 500))
    }

    /// A substitute validation makes keeps what the fit knew about the lens, beside the
    /// measurement and after it.
    func testAValidationRewriteKeepsTheFocalRecord() async throws {
        let h = try await makeHarness()
        harness = h
        for frame in h.frames {
            // no frame fell back, so nothing is refitted; frame 3 jumped and is substituted
            try await h.configManager.homographyDatabase.write(
              frameIndex: frame.frameIndex, type: .earth,
              results: await row(for: frame, shift: frame.frameIndex == 3 ? 90 : 0,
                                 focal: GroundFocal(calibrated: 500)))
        }

        try await validate(h)

        let substituted = try await readRow(h, 3)
        XCTAssertNotNil(substituted.measuredNeighborHomography, "precondition: substituted")
        XCTAssertEqual(substituted.groundFocal, GroundFocal(calibrated: 500))
        XCTAssertEqual(substituted.measured?.groundFocal, GroundFocal(calibrated: 500))
    }

    func testARowWithoutAFocalRecordStillDecodes() throws {
        let json = #"{"frameIndex":3,"neighborHomography":[]}"#
        let row = try JSONDecoder().decode(HomographyResultsCodable.self, from: Data(json.utf8))
        XCTAssertNil(row.groundFocal)

        let kept = HomographyResultsCodable(for: 3, with: [],
                                            groundFocal: GroundFocal(calibrated: 3278))
        let back = try JSONDecoder().decode(HomographyResultsCodable.self,
                                            from: JSONEncoder().encode(kept))
        XCTAssertEqual(back.groundFocal, GroundFocal(calibrated: 3278))
    }
}
