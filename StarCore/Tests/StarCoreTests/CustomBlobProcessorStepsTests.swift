import XCTest
@testable import StarCore

/// A custom processor's steps are saved to disk, so a file from an older version has to keep loading.
final class CustomBlobProcessorStepsTests: XCTestCase {

    func testSavedStepsNamingTheRemovedExtenderStillLoad() throws {
        let saved = """
          [{"applyUserSlices":{}},
           {"linearBlobExtender":{"_0":{"minBlobSize":30}}},
           {"compactBlobIds":{}}]
          """
        XCTAssertEqual(try CustomBlobProcessor.decodeSteps(from: Data(saved.utf8)),
                       [.applyUserSlices, .compactBlobIds])
    }

    func testAnUnknownStepIsStillAnError() {
        XCTAssertThrowsError(try CustomBlobProcessor.decodeSteps(from: Data(#"[{"noSuchStep":{}}]"#.utf8)))
    }

    func testCopyingStepsClearsTheDisabledFlags() {
        // never saved: these changes stay out of the user's own steps file
        let processor = CustomBlobProcessor()
        processor.copySteps(from: MildBlobProcessor())
        processor.setDisabled(true, atIndex: 1)
        XCTAssertTrue(processor.isDisabled(atIndex: 1))

        processor.copySteps(from: StrongBlobProcessor())
        XCTAssertFalse(processor.isDisabled(atIndex: 1))
        XCTAssertEqual(processor.stepsToRun(), StrongBlobProcessor().steps)
    }

    func testAStepPastTheEndOfACopiedListCanStillBeDisabled() {
        let processor = CustomBlobProcessor()
        processor.steps = [.compactBlobIds]
        processor.setDisabled(true, atIndex: 0)

        processor.copySteps(from: MildBlobProcessor())
        let last = processor.steps.count - 1
        processor.setDisabled(true, atIndex: last)
        XCTAssertTrue(processor.isDisabled(atIndex: last))
        XCTAssertEqual(processor.stepsToRun(), Array(processor.steps.dropLast()))
    }
}
