import XCTest
import StarCore
@testable import decision_tree_generator

final class decision_tree_generatorTests: XCTestCase {
    func testResultsSortByScore() {
        let results = [DecisionTreeResult(score: 0.9, message: "b"),
                       DecisionTreeResult(score: 0.1, message: "a"),
                       DecisionTreeResult(score: 0.5, message: "c")]
        XCTAssertEqual(results.sorted().map { $0.message }, ["a", "c", "b"])
    }

    func testFullyPositiveLeafAlwaysReturnsOne() {
        let node = FullyPositiveTreeNode(indent: 1)
        XCTAssertEqual(node.classification(of: [], and: []), 1)
        XCTAssertTrue(node.swiftCode.0.hasSuffix("return 1"))
        XCTAssertTrue(node.swiftCode.1.isEmpty)
    }

    func testFullyNegativeLeafAlwaysReturnsMinusOne() {
        let node = FullyNegativeTreeNode(indent: 1)
        XCTAssertEqual(node.classification(of: [], and: []), -1)
        XCTAssertTrue(node.swiftCode.0.hasSuffix("return -1"))
        XCTAssertTrue(node.swiftCode.1.isEmpty)
    }
}
