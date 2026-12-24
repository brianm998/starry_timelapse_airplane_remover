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
}
