import XCTest
import StarCore
import StarDecisionTrees
@testable import decision_tree_generator

final class decision_tree_generatorTests: XCTestCase {
    func testFullyPositiveLeafAlwaysClassifiesPositive() throws {
        let node = FullyPositiveTreeNode(indent: 0)
        XCTAssertEqual(node.classification(of: [], and: []), 1)
        XCTAssertTrue(node.swiftCode.0.hasSuffix("return 1"))
        XCTAssertTrue(node.swiftCode.1.isEmpty)
    }

    func testFullyNegativeLeafAlwaysClassifiesNegative() throws {
        let node = FullyNegativeTreeNode(indent: 0)
        XCTAssertEqual(node.classification(of: [], and: []), -1)
        XCTAssertTrue(node.swiftCode.0.hasSuffix("return -1"))
        XCTAssertTrue(node.swiftCode.1.isEmpty)
    }

    func testSanitizedReplacesUnsafeCharacters() {
        XCTAssertEqual("a b$c;d'e.tif".sanitized, "a_b_c_d_e.tif")
        XCTAssertEqual("/dir-1/IMG_0001.jpg".sanitized, "/dir-1/IMG_0001.jpg")
    }

    func testNextKeyIsTheSmallestKey() async {
        let methods = MethodList<Int>(list: [7: { 7 }, 2: { 2 }, 5: { 5 }])
        let first = await methods.nextKey
        XCTAssertEqual(first, 2)
        await methods.removeValue(forKey: 2)
        let second = await methods.nextKey
        XCTAssertEqual(second, 5)
    }

    // proves the pre-compiled StarDecisionTrees module imports and its archive links
    func testDecisionTreesAreLinked() {
        XCTAssertFalse(decisionTrees.isEmpty)
    }
}
