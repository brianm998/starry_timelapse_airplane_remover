import XCTest
import Foundation
@testable import StarCore

final class ImageAccessorInputGuardTests: FrameHarnessTestCase {

    func testDeleteImageRefusesAnInputFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "guard-input",
                                            configure: { config, dir in config.finalOutputDir = dir })
        harness = h
        let path = await h.imageSequence.filenames[0]
        XCTAssertThrowsError(try h.imageAccessor.deleteImage(frameIndex: 0, ofType: .final, atSize: .original))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testDeleteImageStillDeletesAFinalInASeparateFolder() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "guard-separate")
        harness = h
        let image = try await h.imageSequence.getImage(withName: await h.imageSequence.filenames[0]).image()
        try await h.imageAccessor.save(image, frameIndex: 0, as: .final, atSize: .original, overwrite: true)
        XCTAssertTrue(h.imageAccessor.imageExists(frameIndex: 0, ofType: .final, atSize: .original))
        try h.imageAccessor.deleteImage(frameIndex: 0, ofType: .final, atSize: .original)
        XCTAssertFalse(h.imageAccessor.imageExists(frameIndex: 0, ofType: .final, atSize: .original))
        let path = await h.imageSequence.filenames[0]
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }
}
