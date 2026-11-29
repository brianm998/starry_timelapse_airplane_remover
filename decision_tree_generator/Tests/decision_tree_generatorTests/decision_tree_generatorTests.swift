import XCTest
import StarCore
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
}
