import XCTest
@testable import Star

/// Every choice of the two multi-frame sheets shows words: a key missing from the catalogue comes back as the key.
final class MultiSheetNamesTests: XCTestCase {

    func testEveryChoiceHasWordsNotItsKey() {
        let names = MultiSelectionType.allCases.map(\.localizedName)
          + MultiSelectionRemovalType.allCases.map(\.localizedName)
          + MultiChoicePaintType.allCases.map(\.localizedName)

        for name in names {
            XCTAssertFalse(name.hasPrefix("multi_"), "shows a catalogue key: \(name)")
        }
    }
}
